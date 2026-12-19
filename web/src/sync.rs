//! Everything a signed-in session does on its own: the first load, the
//! socket and its reconnects, the resync every connection owes, the frames
//! that arrive, and the small timers. The app starts it and a sign-out
//! stops it; nothing a person clicks lives here.

use fc_text::i18n::t;
use std::cell::RefCell;
use std::rc::Rc;

use futures::channel::mpsc;
use futures::{FutureExt, SinkExt, StreamExt};
use gloo_net::websocket::{futures::WebSocket, Message as WsMessage, State};
use wasm_bindgen_futures::spawn_local;
use yew::Callback;

use crate::api::{self, ApiError};
use crate::live::{AppState, Live};
use crate::outbox::{self, Wake};
use crate::socket::{self, ClientFrame, ServerFrame};
use crate::store::{self, Feed, Via};

/// How many messages a page asks for. The protocol's default is 50 and its
/// ceiling 200; 50 is a screenful and a bit on any window.
pub const PAGE: u32 = 50;

/// How many rows a catch-up page of reactions, edits or polls asks for.
const FEED_PAGE: u32 = 100;

/// The heartbeat. A ping every beat — and a socket that has said nothing
/// at all since the last one, not even its pong, is DEAD, however open the
/// browser thinks it is. A laptop that slept leaves exactly that behind,
/// and a browser has no other way to find out.
const PING_MS: u32 = 30_000;

/// How often a stale "is typing" line is swept away.
const TYPING_SWEEP_MS: u32 = 2_000;

/// Milliseconds since the page loaded. The clock everything time-based
/// here reads — monotonic, unlike the wall clock, so a machine waking from
/// sleep with a corrected clock cannot make a typing indicator immortal.
pub fn now_ms() -> f64 {
    web_sys::window()
        .and_then(|window| window.performance())
        .map(|performance| performance.now())
        .unwrap_or_default()
}

/// Wall-clock milliseconds — for comparing against a message's timestamp,
/// which the monotonic clock above cannot do.
pub fn wall_ms() -> f64 {
    js_sys::Date::now()
}

/// Whether anybody can see the page. A message landing in the open chat of
/// a tab nobody is looking at has not been read.
pub fn page_visible() -> bool {
    web_sys::window()
        .and_then(|window| window.document())
        .map(|document| !document.hidden())
        .unwrap_or(true)
}

/// Whether this window is the one in front — a page visible on a second
/// screen while its reader types somewhere else is not being read.
fn page_focused() -> bool {
    web_sys::window()
        .and_then(|window| window.document())
        .and_then(|document| document.has_focus().ok())
        .unwrap_or(true)
}

/// The chat being READ: the open one, while its window is in front and
/// visible, AND its reader is at the newest message — somebody three
/// screens up in the history has not read what just landed below the fold,
/// and a read marker, once sent, is wrong on every device for good (ios
/// ChatPresence; MacConversationView reads only with the newest on screen).
pub fn reading(state: &AppState) -> Option<i64> {
    state
        .open_chat
        .filter(|_| state.at_newest && page_visible() && page_focused())
}

/// Whether the board is in front of somebody: the pane showing it, in a
/// window that is visible and in front. Only then has anybody been SHOWN
/// what is on it — a board left open in a background tab has shown nobody
/// the note that just landed (MacBoardView marks only as the key window).
pub fn board_on_screen(state: &AppState) -> bool {
    state.board_open && page_visible() && page_focused()
}

/// The board has been on screen: its marks rise to it, and are kept — for
/// the family whose board it is.
pub fn mark_board_shown(live: &Live, session: u64) {
    let kept = live.update(session, |state| {
        let family_id = state.store.current_family_id()?;
        (board_on_screen(state) && state.store.board.shown()).then_some((
            state.store.my_user_id,
            family_id,
            state.store.board.marks,
        ))
    });
    if let Some(Some((user_id, family_id, marks))) = kept {
        crate::session::save_board_marks(user_id, family_id, marks);
    }
}

/// What this browser keeps of every family's board and pack — the board's
/// seen-marks, the stickers reached for last — taken on by the boards and
/// packs this store holds. Each family's own (session.rs).
pub fn take_kept_marks(store: &mut crate::store::Store) {
    let me = store.my_user_id;
    let home = store.home_family_id();
    let ids: Vec<i64> = store.families.iter().map(|family| family.id).collect();
    for family_id in ids {
        let is_home = home == Some(family_id);
        let marks = crate::session::board_marks(me, family_id, is_home);
        if let Some(board) = store.board_mut(family_id) {
            board.take_marks(me, marks);
        }
        let recents = crate::session::pack_recents(me, family_id, is_home);
        if let Some(pack) = store.pack_mut(family_id) {
            pack.take_recents(me, recents);
        }
    }
}

/// Show another family (docs/protocol.md, "Several families"): the chat
/// list, the board, the stickers, the roster and the owner's screens become
/// that family's, whatever pane was open goes, and this device remembers it
/// for the next reload. Answers whether it changed.
pub fn show_family(live: &Live, session: u64, family_id: i64) -> bool {
    let switched = live.update(session, |state| {
        if !state.store.switch_family(family_id) {
            return None;
        }
        state.store.preferred_family = Some(family_id);
        take_kept_marks(&mut state.store);
        put_away_panes(state);
        Some(state.store.my_user_id)
    });
    match switched.flatten() {
        Some(user_id) => {
            crate::session::set_shown_family(user_id, Some(family_id));
            true
        }
        None => false,
    }
}

/// A family this account is no longer in — `member_left` naming it, a
/// leave of its own, or `family_not_found` from a family it thought it held:
/// that family's chats, board, pack and roster go, and the family on screen
/// falls back to the first left, or to the gate.
pub fn drop_family(state: &mut AppState, family_id: i64) {
    if state.store.leave_family(family_id) {
        put_away_panes(state);
    }
}

/// How the app reaches the session's long-lived tasks. Closed when the
/// session ends, which stops every one of them at once rather than at its
/// next tick.
pub struct Channels {
    /// Frames for the socket.
    pub frames: mpsc::UnboundedSender<ClientFrame>,
    /// "Look at the outbox again."
    pub wake: mpsc::UnboundedSender<Wake>,
    /// "Dial now": the network is back, stop waiting out the backoff.
    pub redial: mpsc::UnboundedSender<()>,
}

impl Channels {
    pub fn close(&self) {
        self.frames.close_channel();
        self.wake.close_channel();
        self.redial.close_channel();
    }
}

pub type Shared<T> = Rc<RefCell<T>>;

pub fn wake(channels: &Shared<Option<Channels>>, why: Wake) {
    if let Some(open) = channels.borrow().as_ref() {
        let _ = open.wake.unbounded_send(why);
    }
}

/// The network may be back: send what is stuck, and dial NOW if the socket
/// is down rather than at the end of its backoff (docs/protocol.md, "A
/// returning network is a trigger").
pub fn network_back(live: &Live, channels: &Shared<Option<Channels>>) {
    let connected = live.read(|state| state.connected);
    if let Some(open) = channels.borrow().as_ref() {
        let _ = open.wake.unbounded_send(Wake::Network);
        if !connected {
            let _ = open.redial.unbounded_send(());
        }
    }
}

/// What a 401 does. The session is gone, so sign out — but only if it is
/// still THIS session: a 401 for a token somebody already signed out of
/// must not sign out whoever signed in after them.
pub fn expiry(live: &Live, session: u64, sign_out: &Callback<bool>) -> Rc<dyn Fn()> {
    let live = live.clone();
    let sign_out = sign_out.clone();
    Rc::new(move || {
        if live.is_live(session) {
            sign_out.emit(false);
        }
    })
}

/// Start everything a signed-in session runs: the first load, the socket,
/// the outbox and the typing sweep. Each stops when the session ends.
pub fn start_session(
    live: &Live,
    token: String,
    channels: &Shared<Option<Channels>>,
    sign_out: &Callback<bool>,
    calls: &crate::calls::Calls,
) {
    let session = live.session();
    let (frames, frames_out) = mpsc::unbounded();
    let (wake, wake_in) = mpsc::unbounded();
    let (redial, redial_in) = mpsc::unbounded();
    *channels.borrow_mut() = Some(Channels {
        frames,
        wake: wake.clone(),
        redial,
    });
    let expired = expiry(live, session, sign_out);

    {
        let live = live.clone();
        let token = token.clone();
        let expired = expired.clone();
        // No connection yet: this one fills the screen, and leaves saying
        // "caught up" to the resync the socket's opening runs.
        spawn_local(async move { resync(&live, session, &token, &expired, None).await });
    }
    spawn_local(keep_socket(
        Wiring {
            live: live.clone(),
            session,
            token: token.clone(),
            wake,
            expired: expired.clone(),
            calls: calls.clone(),
        },
        frames_out,
        redial_in,
    ));
    let upload_token = token.clone();
    spawn_local(outbox::drain(
        live.clone(),
        session,
        wake_in,
        move |row| {
            let token = token.clone();
            async move { api::send_message(&token, &row).await }
        },
        {
            let live = live.clone();
            move |job: outbox::Upload| {
                let token = upload_token.clone();
                let live = live.clone();
                async move { upload(&live, session, &token, job).await }
            }
        },
        |attempts, floor| {
            let ceiling = outbox::backoff_ceiling_ms(attempts);
            let jittered = outbox::jittered_ms(ceiling, js_sys::Math::random());
            gloo_timers::future::TimeoutFuture::new(jittered.max(floor as u32))
        },
        move || expired(),
    ));
    spawn_local(sweep_typing(live.clone(), session));
}

/// One attachment up, and its preview after it.
///
/// The preview is best effort — a message may go without it — but not
/// best effort ONCE: a video's poster is the one picture with no second
/// source, and a poster that failed once is a grey tile for every
/// recipient for good (docs/protocol.md, "A preview may be uploaded again,
/// later"). So a failed one is tried twice more, beside the send rather
/// than in front of it, from the bytes this tab still holds.
///
/// A STICKER is the exception to everything above but the upload itself:
/// its bytes go up exactly as the pack holds them — nothing here, or
/// anywhere on the way here, scales, re-encodes or strips them — and it has
/// no preview (docs/protocol.md, "A sticker is NOT prepared before upload").
/// It is also the one attachment whose bytes a reload does not lose for
/// good: they are fetched again from the pack picture they are a copy of.
async fn upload(
    live: &Live,
    session: u64,
    token: &str,
    mut job: outbox::Upload,
) -> Result<crate::model::Attachment, ApiError> {
    if let (None, Some(source)) = (&job.bytes.file, job.item.source_attachment_id) {
        // The ORIGINAL, never the preview, whatever `has_preview` says. A
        // pack item removed since answers `attachment_not_found`, which
        // fails the row at once: there is nothing left to be a copy of.
        // Under this client's own code, because the server's word for it
        // reads "attach it again" — and a sticker that has left the pack is
        // the one attachment nobody can attach again.
        let bytes = match api::attachment_bytes(token, source, false).await {
            Ok(bytes) => bytes,
            Err(error) if error.code() == Some("attachment_not_found") => {
                return Err(ApiError::Server {
                    code: outbox::STICKER_GONE.to_string(),
                    message: t("That sticker has already been removed.").to_string(),
                });
            }
            Err(error) => return Err(error),
        };
        let provisional = job.item.provisional_id;
        // Back beside the row, so its bubble draws again and the retry
        // after a lost answer does not fetch twice.
        live.update(session, |state| {
            let queued = state.store.outbox.iter().any(|row| {
                row.items
                    .iter()
                    .any(|item| item.provisional_id == provisional)
            });
            if queued {
                state.store.bytes.entry(provisional).or_default().file = Some(bytes.clone());
            }
        });
        job.bytes.file = Some(bytes);
    }
    // A picked file is the person's own, and they may have moved, changed or
    // deleted it since. The browser then fails the upload like a dropped
    // network — and it would be retried as one, and end as "check your
    // connection". Asked first, it fails as what it is.
    if let Some(file) = &job.bytes.file {
        if !crate::prep::readable(file).await {
            return Err(ApiError::Server {
                code: outbox::LOCAL_FILE_GONE.to_string(),
                message: t("The file changed or is gone.").to_string(),
            });
        }
    }
    // For the family the message's chat is listed in — the one on screen
    // when it is listed there (docs/protocol.md, "Uploads name their
    // family").
    let family = live
        .read(|state| {
            state
                .store
                .outbox
                .iter()
                .find(|row| row.client_msg_id == job.client_msg_id)
                .map(|row| state.store.family_of_chat(row.chat_id))
        })
        .flatten();
    let attachment =
        api::upload_attachment(token, &job.item, job.bytes.file.as_ref(), family).await?;
    if let Some(preview) = job.bytes.preview {
        if api::upload_preview(token, attachment.id, &preview)
            .await
            .is_err()
        {
            let token = token.to_string();
            let id = attachment.id;
            spawn_local(async move {
                for wait in [2_000, 8_000] {
                    gloo_timers::future::TimeoutFuture::new(wait).await;
                    if api::upload_preview(&token, id, &preview).await.is_ok() {
                        break;
                    }
                }
            });
        }
    }
    Ok(attachment)
}

/// What every connection owes, in the protocol's order (docs/protocol.md,
/// "Semantics", resync): who this is and the block list, the roster, the
/// chat list with its authoritative counts, and then — per chat this client
/// holds messages of — what it missed: messages after the newest held, and
/// the reactions, edits and polls that changed past each cursor. The board
/// catches up beside the chats, on its own cursor — and so does the
/// family's sticker pack, on its own, where the server has one.
///
/// `link` is the connection this runs for, and None before any has opened:
/// only a resync for the connection that is up NOW may let its frames move
/// the cursors it caught up (see `AppState::link`).
pub async fn resync(
    live: &Live,
    session: u64,
    token: &str,
    expired: &Rc<dyn Fn()>,
    link: Option<u64>,
) {
    match api::me(token).await {
        Ok(me) => apply_account(live, session, &me),
        Err(ApiError::Unauthorized) => {
            expired();
            return;
        }
        Err(error) => {
            live.update(session, |state| state.failure = Some(error.detail()));
        }
    }
    // Every family this account is in: its roster, and its board and pack
    // each on a cursor of its own (resync step 1, amended 2026-10-22). An
    // account in no family has no roster — and no board; that is a real
    // state rather than a failure worth showing.
    let families: Vec<i64> = live.read(|state| {
        state
            .store
            .families
            .iter()
            .map(|family| family.id)
            .collect()
    });
    for family_id in families {
        read_family(live, session, token, family_id, link).await;
    }
    if !refresh_chats(live, session, token, expired).await {
        return;
    }
    catch_up(live, session, token, link).await;
    report_read(live, session, token).await;
}

/// One family's roster, then its board and its pack beside each other, each
/// on its own cursor. A family the server says this account is not in
/// (`family_not_found`) is one it left from somewhere else: it goes.
async fn read_family(live: &Live, session: u64, token: &str, family_id: i64, link: Option<u64>) {
    let writes = live.read(|state| state.store.family_writes);
    let roster = match api::family(token, Some(family_id)).await {
        Ok(roster) => roster,
        Err(error) => {
            if error.code() == Some("family_not_found") {
                live.update(session, |state| drop_family(state, family_id));
            }
            return;
        }
    };
    let server_max = roster.max_board_seq;
    // The pack's mark rides on the same read — and so does whether this
    // server has packs at all: no limits, nothing to sync.
    let pack_max = roster.max_pack_items.map(|_| roster.max_pack_seq);
    live.update(session, |state| {
        state
            .store
            .with_family(family_id, |store| take_roster(store, roster, writes));
    });
    {
        let live = live.clone();
        let token = token.to_string();
        spawn_local(async move {
            sync_board(&live, session, &token, family_id, server_max, link).await
        });
    }
    if let Some(pack_max) = pack_max {
        let live = live.clone();
        let token = token.to_string();
        spawn_local(
            async move { sync_pack(&live, session, &token, family_id, pack_max, link).await },
        );
    }
}

/// What `/me` said, taken in: the account, the families it is in (and,
/// for one it is no longer in, everything that one held put away), which
/// of them is on screen, each board's marks, and whether a join request is
/// still waiting — kept past a reload, since a refusal is only ever told by
/// the request vanishing.
pub fn apply_account(live: &Live, session: u64, me: &crate::model::Me) {
    let waited = crate::session::awaiting_join() == Some(me.user.id);
    let shown_last = crate::session::shown_family(me.user.id);
    let kept = live.update(session, |state| {
        state.store.awaiting_join |= waited;
        if state.store.preferred_family.is_none() {
            state.store.preferred_family = shown_last;
        }
        if state.store.apply_me(me) {
            put_away_panes(state);
        }
        take_kept_marks(&mut state.store);
        (state.store.awaiting_join, state.store.current_family_id())
    });
    if let Some((waiting, shown)) = kept {
        crate::session::set_awaiting_join(waiting.then_some(me.user.id));
        if shown.is_some() {
            crate::session::set_shown_family(me.user.id, shown);
        }
    }
}

/// A roster read, taken in — without the family settings it carries when an
/// answer to the owner's own change landed after it was ASKED for: that
/// answer is the newer copy, and the read would put the old one back.
pub fn take_roster(store: &mut crate::store::Store, mut roster: crate::model::Roster, writes: u64) {
    if store.family_writes != writes {
        roster.family = None;
    }
    store.apply_roster(&roster);
}

/// What the family pane shows its owner: the family as it stands now (the
/// invite code may have been rotated elsewhere), the requests waiting and
/// the reports open. A member reads the roster alone.
///
/// The family on screen's — and its answers go to THAT family, wherever it is
/// by the time they land. Its owner also reads the invitations still
/// pending (docs/protocol.md, "Several families").
pub async fn read_family_admin(live: &Live, session: u64, token: &str) {
    let Some(family_id) = live.read(|state| state.store.current_family_id()) else {
        return;
    };
    let writes = live.read(|state| state.store.family_writes);
    match api::family(token, Some(family_id)).await {
        Ok(roster) => {
            live.update(session, |state| {
                state
                    .store
                    .with_family(family_id, |store| take_roster(store, roster, writes));
            });
        }
        Err(error) if error.code() == Some("family_not_found") => {
            live.update(session, |state| drop_family(state, family_id));
            return;
        }
        Err(_) => {}
    }
    let owner = live.read(|state| {
        state
            .store
            .family_list()
            .iter()
            .any(|family| family.id == family_id && family.is_owner())
    });
    if !owner {
        return;
    }
    let family = Some(family_id);
    let requests = api::join_requests(token, family).await;
    let reports = api::reports(token, family).await;
    let invitations = api::family_invitations(token, family).await;
    live.update(session, |state| {
        state.store.with_family(family_id, |store| {
            if let Ok(requests) = requests {
                store.join_requests = requests;
            }
            if let Ok(reports) = reports {
                store.reports = reports;
            }
            if let Ok(invitations) = invitations {
                store.sent_invitations = invitations;
            }
        });
    });
}

/// The account is in another family now, or in none: whatever pane was open
/// was the old family's.
pub fn put_away_panes(state: &mut AppState) {
    state.open_chat = None;
    state.opening = None;
    state.at_newest = false;
    state.board_open = false;
    state.viewing = None;
    state.sticker_open = None;
    state.panel = None;
}

/// A group gone from this member — left, removed from, deleted, on this
/// device or another (docs/protocol.md, "Groups"): everything held for it
/// goes, and the pane showing it closes.
pub fn drop_chat(state: &mut AppState, chat_id: i64) {
    state.store.remove_chat(chat_id);
    close_if_open(state, chat_id);
}

/// The chat in front of the reader is gone: back to the list, as Close
/// would, with nothing of it left to read.
fn close_if_open(state: &mut AppState, chat_id: i64) {
    if state.open_chat == Some(chat_id) {
        state.open_chat = None;
        state.at_newest = false;
        state.opening = None;
    }
}

/// Whether the tab is in front of somebody: what decides whether a message
/// is news to be notified about, or something they are watching arrive.
fn in_front() -> bool {
    page_visible() && page_focused()
}

/// The notification a message that arrived while the tab was elsewhere is
/// worth — when the reader asked for them, and under the gating the push
/// rules use (docs/protocol.md, "A browser is a client too").
///
/// The BLOCK is the first of that gating, and it reaches one step further
/// than the sender: the assistant's answer to a blocked member's question
/// would otherwise light up a tab for a thread its reader cannot read.
fn notify_message(live: &Live, session: u64, message: &crate::model::Message) {
    if in_front() || !crate::notify::wanted() {
        return;
    }
    let told = live.read(|state| {
        let store = &state.store;
        if message.sender_id == store.my_user_id || store.blocked.contains(&message.sender_id) {
            return None;
        }
        let from_the_assistant = store
            .assistant
            .as_ref()
            .is_some_and(|assistant| assistant.user_id == message.sender_id);
        let answering_a_blocked_member = message
            .reply_to
            .as_ref()
            .is_some_and(|quote| store.blocked.contains(&quote.sender_id));
        if from_the_assistant && answering_a_blocked_member {
            return None;
        }
        let item = store.item(message.chat_id)?;
        // Where it was said, before who said it: the family's name for the
        // family chat — THAT chat's family, which need not be the one on
        // screen — the group's for a group (docs/protocol.md, "Push
        // notifications" — titles, amended 2026-10-22), nothing for a
        // direct chat.
        let family = if item.chat.is_group() {
            Some(item.chat.display_title(None))
        } else {
            item.chat
                .is_family()
                .then(|| {
                    store
                        .chat_families(&item.chat)
                        .first()
                        .and_then(|family_id| store.family_name(*family_id))
                })
                .flatten()
        };
        let sender = store
            .names
            .get(&message.sender_id)
            .cloned()
            .unwrap_or_else(|| t("Someone").to_string());
        let mentioned = message
            .mentions()
            .iter()
            .any(|mention| mention.user_id == store.my_user_id);
        Some((
            fc_text::notify::title(family.as_deref(), &sender, mentioned),
            message.chat_id,
        ))
    });
    let Some((title, chat_id)) = told else {
        return;
    };
    let live = live.clone();
    crate::notify::tell(
        &title,
        fc_text::notify::new_message(),
        &format!("chat-{chat_id}"),
        move || {
            // Clicking it is asking to read that chat, on the tab it has
            // just brought to the front — in its family, shown first when
            // the chat is not listed in the one on screen.
            let family = live.read(|state| {
                let item = state.store.item(chat_id)?;
                (!state.store.listed_here(&item.chat))
                    .then(|| state.store.family_of_chat(chat_id))
                    .flatten()
            });
            if let Some(family_id) = family {
                show_family(&live, session, family_id);
            }
            live.update(session, |state| {
                state.open_chat = Some(chat_id);
                state.at_newest = false;
                state.opening = None;
                state.board_open = false;
                state.panel = None;
            });
        },
    );
}

/// Whether a catch-up for `link` is a catch-up for the connection up now.
fn on_this_link(state: &AppState, link: Option<u64>) -> bool {
    state.connected && link == Some(state.link)
}

/// The board, brought up to date (docs/protocol.md, "Board"): the whole wall
/// the first time this session reads it — which REPLACES what is held — and
/// after that only what changed past the cursor, and nothing at all when the
/// family's mark says nothing has. A failure is quiet: the wall and its
/// badge wait for the next connection, which is when a reader would expect
/// news anyway.
///
/// One family's board, on that family's own cursor, wherever the family is
/// held — on screen or away (docs/protocol.md, "Several families").
fn set_board_failed(live: &Live, session: u64, family_id: i64, failed: bool) {
    live.update(session, |state| {
        if let Some(board) = state.store.board_mut(family_id) {
            board.failed = failed && !board.loaded;
        }
    });
}

pub async fn sync_board(
    live: &Live,
    session: u64,
    token: &str,
    family_id: i64,
    server_max: i64,
    link: Option<u64>,
) {
    let Some((loaded, cursor)) = live.read(|state| {
        state
            .store
            .board_of(family_id)
            .map(|board| (board.loaded, board.cursor))
    }) else {
        return;
    };
    let family = Some(family_id);
    if !loaded {
        // Loading again, whatever the last read did; and if this one fails
        // too, the board says so rather than "Loading" for good (#217).
        set_board_failed(live, session, family_id, false);
        let Ok(read) = api::board(token, family).await else {
            set_board_failed(live, session, family_id, true);
            return;
        };
        if live
            .update(session, |state| {
                if let Some(board) = state.store.board_mut(family_id) {
                    board.apply_full(read.notes, read.max_board_seq);
                }
            })
            .is_none()
        {
            return;
        }
    } else if server_max > cursor {
        // The cursor belongs to the LOOP, like the messages' after_id: read
        // once, then moved by what each page returned.
        let mut after = cursor;
        loop {
            let Ok(page) = api::board_changes(token, family, after, FEED_PAGE).await else {
                return;
            };
            let short = (page.len() as u32) < FEED_PAGE;
            after = page.iter().map(|note| note.board_seq).fold(after, i64::max);
            if live
                .update(session, |state| {
                    if let Some(board) = state.store.board_mut(family_id) {
                        board.apply_page(page);
                    }
                })
                .is_none()
            {
                return;
            }
            if short {
                break;
            }
        }
    }
    live.update(session, |state| {
        if on_this_link(state, link) {
            if let Some(board) = state.store.board_mut(family_id) {
                board.caught_up = true;
            }
        }
    });
}

/// The sticker pack, brought up to date (docs/protocol.md, "Sticker pack")
/// — the board's machinery unchanged: the whole pack the first time this
/// session reads it, which REPLACES what is held, and after that only what
/// changed past the cursor, tombstones included, and nothing at all when
/// the family's mark says nothing has. Quiet on failure, like the board:
/// the panel shows what it holds, and the next connection tries again.
pub async fn sync_pack(
    live: &Live,
    session: u64,
    token: &str,
    family_id: i64,
    server_max: i64,
    link: Option<u64>,
) {
    let Some((loaded, cursor)) = live.read(|state| {
        state
            .store
            .pack_of(family_id)
            .map(|pack| (pack.loaded, pack.cursor))
    }) else {
        return;
    };
    let family = Some(family_id);
    if !loaded {
        let Ok(read) = api::pack(token, family).await else {
            return;
        };
        if live
            .update(session, |state| {
                if let Some(pack) = state.store.pack_mut(family_id) {
                    pack.apply_full(read.items, read.max_pack_seq);
                }
            })
            .is_none()
        {
            return;
        }
    } else if server_max > cursor {
        // The cursor belongs to the LOOP: read once, then moved by what
        // each page returned.
        let mut after = cursor;
        loop {
            let Ok(page) = api::pack_changes(token, family, after, FEED_PAGE).await else {
                return;
            };
            let short = (page.len() as u32) < FEED_PAGE;
            after = page.iter().map(|item| item.pack_seq).fold(after, i64::max);
            if live
                .update(session, |state| {
                    if let Some(pack) = state.store.pack_mut(family_id) {
                        pack.apply_page(page);
                    }
                })
                .is_none()
            {
                return;
            }
            if short {
                break;
            }
        }
    }
    live.update(session, |state| {
        if on_this_link(state, link) {
            if let Some(pack) = state.store.pack_mut(family_id) {
                pack.caught_up = true;
            }
        }
    });
}

/// The chat list, as the server has it now — MERGED into what is held
/// (`Store::merge_chats_from`), then the chat being read reported read, because
/// the list may say it has unread messages this reader is looking at.
/// Answers whether it was read.
pub async fn refresh_chats(live: &Live, session: u64, token: &str, expired: &Rc<dyn Fn()>) -> bool {
    // Taken as the request starts: what changes the list after this is
    // newer than its answer (`Store::merge_chats_from`).
    let began = live.read(|state| state.store.chat_changes);
    match api::chats(token).await {
        Ok(chats) => {
            live.update(session, |state| {
                for chat_id in state.store.merge_chats_from(chats, began) {
                    close_if_open(state, chat_id);
                }
                state.failure = None;
            });
            report_read(live, session, token).await;
            true
        }
        Err(ApiError::Unauthorized) => {
            expired();
            false
        }
        Err(error) => {
            live.update(session, |state| state.failure = Some(error.detail()));
            false
        }
    }
}

/// What arrived while this client was not listening, for every chat it
/// holds messages of.
///
/// Messages: `after_id` from the newest held, the cursor belonging to the
/// LOOP — read once, then advanced by what each page returned, so a live
/// message landing mid-loop cannot jump it past the rest. Then each of the
/// three feeds, but only where the chat list says the server is ahead of
/// the cursor held. A chat never opened holds nothing to have a hole in.
async fn catch_up(live: &Live, session: u64, token: &str, link: Option<u64>) {
    let held: Vec<(i64, i64, i64, [Option<i64>; 3])> = live.read(|state| {
        state
            .store
            .threads
            .iter()
            .filter_map(|(chat_id, thread)| {
                let newest = thread.newest_server_id()?;
                let item = state.store.item(*chat_id)?;
                Some((
                    *chat_id,
                    newest,
                    state.store.counted_up_to(*chat_id),
                    [item.max_reaction_seq, item.max_edit_seq, item.max_poll_seq],
                ))
            })
            .collect()
    });
    for (chat_id, newest, counted, highs) in held {
        if !catch_up_messages(live, session, token, chat_id, newest, counted).await {
            return;
        }
        for (feed, high) in [Feed::Reactions, Feed::Edits, Feed::Polls]
            .into_iter()
            .zip(highs)
        {
            let cursor = live.read(|state| {
                let cursors = state
                    .store
                    .cursors
                    .get(&chat_id)
                    .copied()
                    .unwrap_or_default();
                match feed {
                    Feed::Reactions => cursors.reaction,
                    Feed::Edits => cursors.edit,
                    Feed::Polls => cursors.poll,
                }
            });
            if high.is_some_and(|high| high > cursor)
                && !catch_up_feed(live, session, token, chat_id, feed, cursor).await
            {
                return;
            }
        }
        live.update(session, |state| {
            if on_this_link(state, link) {
                state.store.cursors.entry(chat_id).or_default().caught_up = true;
            }
        });
    }
    // A chat with nothing held has nothing to catch up: its cursors start
    // wherever the first frames take them.
    live.update(session, |state| {
        if !on_this_link(state, link) {
            return;
        }
        let ids: Vec<i64> = state.store.chats.iter().map(|item| item.chat.id).collect();
        for chat_id in ids {
            if !state.store.threads.contains_key(&chat_id) {
                state.store.cursors.entry(chat_id).or_default().caught_up = true;
            }
        }
    });
}

/// Answers whether the loop finished — a stale session or a failed page
/// ends the whole catch-up. `counted` is what the chat list already counted
/// as unread (see `Via::CatchUp`).
pub async fn catch_up_messages(
    live: &Live,
    session: u64,
    token: &str,
    chat_id: i64,
    newest: i64,
    counted: i64,
) -> bool {
    let mut after = newest;
    loop {
        let Ok(page) = api::messages_after(token, chat_id, after, PAGE).await else {
            return false;
        };
        if page.is_empty() {
            return true;
        }
        let short = (page.len() as u32) < PAGE;
        after = page.iter().map(|message| message.id).fold(after, i64::max);
        let applied = live.update(session, |state| {
            let reading = reading(state);
            for message in page {
                state.store.apply_message(
                    message,
                    reading,
                    Via::CatchUp {
                        counted_up_to: counted,
                        // `newest`, not `after`: the cursor this pass
                        // OPENED with, which is what says whether a thread
                        // root came with the page or was already held.
                        held_through: newest,
                    },
                );
            }
        });
        if applied.is_none() {
            return false;
        }
        if short {
            return true;
        }
    }
}

/// One feed, looped until a short page. The cursor advances with every page
/// EVEN for messages this client does not hold — their states are dropped,
/// and history paging re-delivers them embedded on the messages.
async fn catch_up_feed(
    live: &Live,
    session: u64,
    token: &str,
    chat_id: i64,
    feed: Feed,
    mut cursor: i64,
) -> bool {
    loop {
        let (count, high) = match feed {
            Feed::Reactions => {
                let Ok(page) = api::reactions(token, chat_id, cursor, FEED_PAGE).await else {
                    return false;
                };
                let high = page.iter().map(|row| row.reaction_seq).max();
                let count = page.len();
                live.update(session, |state| {
                    for row in page {
                        state.store.apply_reactions(
                            chat_id,
                            row.message_id,
                            row.reaction_seq,
                            row.reactions,
                        );
                    }
                });
                (count, high)
            }
            Feed::Edits => {
                let Ok(page) = api::edits(token, chat_id, cursor, FEED_PAGE).await else {
                    return false;
                };
                let high = page.iter().filter_map(|message| message.edit_seq).max();
                let count = page.len();
                live.update(session, |state| {
                    for message in page {
                        state.store.apply_edit(message);
                    }
                });
                (count, high)
            }
            Feed::Polls => {
                let Ok(page) = api::polls(token, chat_id, cursor, FEED_PAGE).await else {
                    return false;
                };
                let high = page.iter().map(|row| row.poll.poll_seq).max();
                let count = page.len();
                live.update(session, |state| {
                    for row in page {
                        state.store.apply_poll(chat_id, row.message_id, row.poll);
                    }
                });
                (count, high)
            }
        };
        if let Some(high) = high {
            cursor = cursor.max(high);
            if live
                .update(session, |state| {
                    state.store.advance_cursor(chat_id, feed, high, false)
                })
                .is_none()
            {
                return false;
            }
        }
        if (count as u32) < FEED_PAGE {
            return true;
        }
    }
}

/// The chat being read is read up to its newest message: the badge goes,
/// and the server hears it over REST — the one path that works whether or
/// not the socket is up. Only while somebody can see it, and only when
/// there is something new to say.
pub async fn report_read(live: &Live, session: u64, token: &str) {
    let Some((chat_id, newest)) = live.read(|state| {
        let chat_id = reading(state)?;
        let newest = state.store.threads.get(&chat_id)?.newest_server_id()?;
        let item = state.store.item(chat_id)?;
        (item.unread_count > 0 || item.last_read_message_id < newest).then_some((chat_id, newest))
    }) else {
        return;
    };
    if live
        .update(session, |state| state.store.mark_read(chat_id, newest))
        .is_none()
    {
        return;
    }
    let _ = api::post_read(token, chat_id, newest).await;
}

/// What a socket needs for as long as it runs, and what every frame it
/// reads is applied through. One value rather than seven parameters.
struct Wiring {
    live: Live,
    session: u64,
    token: String,
    wake: mpsc::UnboundedSender<Wake>,
    expired: Rc<dyn Fn()>,
    calls: crate::calls::Calls,
}

/// The socket, for as long as `session` is the session: dial, run, and
/// dial again. A browser tab lives for days, and a socket that dropped once
/// and stayed dropped is a chat that silently stops arriving.
async fn keep_socket(
    wiring: Wiring,
    mut frames: mpsc::UnboundedReceiver<ClientFrame>,
    mut redial: mpsc::UnboundedReceiver<()>,
) {
    let (live, token, calls) = (
        wiring.live.clone(),
        wiring.token.clone(),
        wiring.calls.clone(),
    );
    let session = wiring.session;
    // Waits in a row. A socket that opened and later dropped starts the
    // count again, so the first dial after a drop is quick and only a
    // server that keeps refusing is left longer and longer alone.
    let mut failures = 0u32;
    while live.is_live(session) {
        let url = socket::url_for(&crate::session::origin());
        let protocols = socket::protocols_for(&token);
        // Built here rather than by gloo, so the raw socket can be kept
        // beside it: a closing tab's `call_end` has to go synchronously,
        // and nothing polls a task after the page is gone (calls.rs).
        let opened = match dial(&url, &protocols) {
            Some((ws, raw)) => {
                calls.wire().hold(Some(raw));
                let ran = run_socket(ws, &wiring, &mut frames).await;
                calls.wire().hold(None);
                // A CALL IS NOT ENDED HERE. Its audio is peer to peer and
                // outlives any number of reconnects, and the server
                // deliberately does not end one over a dropped socket — "a
                // momentary network change would otherwise hang up a
                // perfectly good conversation" (docs/protocol.md, "The
                // sequence"). The redial below is seconds away, the frames
                // that matter are retried, and a call whose media really
                // has died is ended by the peer connection saying so.
                ran
            }
            None => false,
        };
        failures = if opened {
            1
        } else {
            failures.saturating_add(1)
        };
        let wait =
            outbox::jittered_ms(outbox::backoff_ceiling_ms(failures), js_sys::Math::random());
        let mut nap = Box::pin(gloo_timers::future::TimeoutFuture::new(wait).fuse());
        futures::select! {
            () = nap => {}
            again = redial.next() => if again.is_none() {
                return;
            },
        }
    }
}

fn encode(frame: &ClientFrame) -> WsMessage {
    WsMessage::Text(serde_json::to_string(frame).expect("a client frame always encodes"))
}

/// One connection, until it closes. Returns whether it ever OPENED, so the
/// caller can tell a socket refused at the door, which grows the backoff,
/// from one that worked and then dropped.
///
/// ONE loop over both directions rather than a reader task and a writer
/// task: two tasks would have to share the socket halves through a
/// `RefCell` held across an await, which is a borrow panic waiting for the
/// first time anything re-enters. `select!` needs neither.
/// One socket, and the raw one beside it. `gloo` wraps a `web_sys` socket
/// and hands back no way to reach it, so this client makes both.
fn dial(url: &str, protocols: &[String; 2]) -> Option<(WebSocket, web_sys::WebSocket)> {
    let list = js_sys::Array::new();
    for protocol in protocols {
        list.push(&wasm_bindgen::JsValue::from_str(protocol));
    }
    let raw = web_sys::WebSocket::new_with_str_sequence(url, &list).ok()?;
    let wrapped = WebSocket::try_from(raw.clone()).ok()?;
    Some((wrapped, raw))
}

async fn run_socket(
    mut ws: WebSocket,
    wiring: &Wiring,
    frames: &mut mpsc::UnboundedReceiver<ClientFrame>,
) -> bool {
    let Wiring {
        live,
        session,
        token,
        wake,
        expired,
        ..
    } = wiring;
    let session = *session;
    let token = token.as_str();
    // The handshake. gloo's sink is ready once the socket has left
    // CONNECTING, which it leaves either open or refused — and the server
    // refuses a bad token BEFORE the upgrade, so OPEN means authenticated
    // too. Nothing is said until then: a frame written to a refused socket
    // is thrown away, with a complaint in the console on every redial.
    let handshake = futures::future::poll_fn(|cx| ws.poll_ready_unpin(cx)).await;
    if handshake.is_err() || !matches!(ws.state(), State::Open) {
        return false;
    }
    // Anything said while the socket was down is stale now — a `typing`
    // from a minute ago is a lie — and is dropped rather than delivered late
    // (docs/protocol.md, "A browser is a client too").
    while frames.try_recv().is_ok() {}
    // The resync runs BESIDE the socket, not before it: frames are applied
    // the moment they arrive, and the chat-list merge and the catch-up's
    // `counted_up_to` are what keep the two from counting a message twice
    // or not at all. Holding every frame behind four round trips was a badge
    // that drifted and a typing line that arrived late.
    {
        let live = live.clone();
        let token = token.to_string();
        let wake = wake.clone();
        let expired = expired.clone();
        spawn_local(async move { opened(&live, session, &token, &wake, &expired).await });
    }

    let (mut write, read) = ws.split();
    let mut read = read.fuse();
    let mut beat = gloo_timers::future::IntervalStream::new(PING_MS).fuse();
    let mut pinged_at = now_ms();
    let mut heard_at = pinged_at;
    loop {
        futures::select! {
            incoming = read.next() => {
                let text = match incoming {
                    Some(Ok(WsMessage::Text(text))) => text,
                    // Nothing on this wire is binary: stepped over.
                    Some(Ok(WsMessage::Bytes(_))) => continue,
                    // Closed, or failed.
                    Some(Err(_)) | None => break,
                };
                heard_at = now_ms();
                let Some(frame) = socket::decode(&text) else { continue };
                if let Some(answer) = apply_frame(wiring, frame) {
                    if write.send(encode(&answer)).await.is_err() {
                        break;
                    }
                }
            }
            outgoing = frames.next() => {
                // None: the session ended.
                let Some(frame) = outgoing else { break };
                if write.send(encode(&frame)).await.is_err() {
                    break;
                }
            }
            _ = beat.next() => {
                // Not a word since the last ping, not even its pong.
                if heard_at < pinged_at {
                    break;
                }
                pinged_at = now_ms();
                if write.send(encode(&ClientFrame::Ping)).await.is_err() {
                    break;
                }
            }
        }
    }
    live.update(session, |state| {
        state.connected = false;
        // A new connection owes a new catch-up before frames may move a
        // cursor again.
        for cursors in state.store.cursors.values_mut() {
            cursors.caught_up = false;
        }
        for board in state.store.boards_mut() {
            board.caught_up = false;
        }
        for pack in state.store.packs_mut() {
            pack.caught_up = false;
        }
    });
    true
}

/// The socket is open. The outbox FIRST — "Step 4 is not a step"
/// (docs/protocol.md): whatever is stuck goes out before any read that
/// might fail on the same network. Then the resync.
async fn opened(
    live: &Live,
    session: u64,
    token: &str,
    wake: &mpsc::UnboundedSender<Wake>,
    expired: &Rc<dyn Fn()>,
) {
    let Some(link) = live.update(session, |state| {
        state.connected = true;
        state.link += 1;
        state.link
    }) else {
        return;
    };
    let _ = wake.unbounded_send(Wake::Network);
    resync(live, session, token, expired, Some(link)).await;
}

/// One frame from the server, into the state. Returns a frame to answer
/// with, if any: a message landing in the chat somebody is reading has been
/// read, and says so.
fn apply_frame(wiring: &Wiring, frame: ServerFrame) -> Option<ClientFrame> {
    let Wiring {
        live,
        session,
        token,
        expired,
        calls,
        ..
    } = wiring;
    let session = *session;
    if !live.is_live(session) {
        return None;
    }
    let token = token.as_str();
    let refresh = || {
        let live = live.clone();
        let token = token.to_string();
        let expired = expired.clone();
        spawn_local(async move {
            refresh_chats(&live, session, &token, &expired).await;
        });
    };
    let resync_now = || {
        let live = live.clone();
        let token = token.to_string();
        let expired = expired.clone();
        let link = live.read(|state| state.connected.then_some(state.link));
        spawn_local(async move { resync(&live, session, &token, &expired, link).await });
    };
    match frame {
        ServerFrame::Message { message } => {
            notify_message(live, session, &message);
            let chat_id = message.chat_id;
            let (answer, unknown_chat) = live.update(session, |state| {
                let reading = reading(state);
                let id = message.id;
                let theirs = message.sender_id != state.store.my_user_id;
                let unknown_chat = state.store.item(chat_id).is_none();
                state.store.apply_message(message, reading, Via::Frame);
                let answer = (reading == Some(chat_id) && theirs).then(|| {
                    state.store.mark_read(chat_id, id);
                    ClientFrame::Read {
                        chat_id,
                        last_read_message_id: id,
                    }
                });
                (answer, unknown_chat)
            })?;
            // A chat the list has never heard of: somebody has just started
            // a direct chat with this person. Fetched, not guessed at.
            if unknown_chat {
                refresh();
            }
            answer
        }
        ServerFrame::MessageEdited { message } => {
            live.update(session, |state| {
                let chat_id = message.chat_id;
                let seq = message.edit_seq;
                state.store.apply_edit(message);
                if let Some(seq) = seq {
                    state.store.advance_cursor(chat_id, Feed::Edits, seq, true);
                }
            });
            None
        }
        ServerFrame::Read {
            chat_id,
            user_id,
            last_read_message_id,
        } => {
            live.update(session, |state| {
                state
                    .store
                    .apply_read_frame(chat_id, user_id, last_read_message_id)
            });
            None
        }
        ServerFrame::Typing { chat_id, user_id } => {
            live.update(session, |state| {
                state.store.set_typing(chat_id, user_id, now_ms())
            });
            None
        }
        ServerFrame::Reaction {
            chat_id,
            message_id,
            reaction_seq,
            reactions,
        } => {
            live.update(session, |state| {
                state
                    .store
                    .apply_reactions(chat_id, message_id, reaction_seq, reactions);
                state
                    .store
                    .advance_cursor(chat_id, Feed::Reactions, reaction_seq, true);
            });
            None
        }
        ServerFrame::Poll {
            chat_id,
            message_id,
            poll,
        } => {
            live.update(session, |state| {
                let seq = poll.poll_seq;
                state.store.apply_poll(chat_id, message_id, poll);
                state.store.advance_cursor(chat_id, Feed::Polls, seq, true);
            });
            None
        }
        ServerFrame::AiDelta {
            chat_id,
            message_id,
            text,
        } => {
            live.update(session, |state| {
                state.store.apply_ai_delta(chat_id, message_id, &text)
            });
            None
        }
        ServerFrame::AiError {
            message_id,
            failure,
            ..
        } => {
            live.update(session, |state| {
                state.store.apply_ai_error(message_id, failure)
            });
            None
        }
        ServerFrame::MemberJoined {
            family_id,
            user,
            password_reset,
        } => {
            let joined_me = live.update(session, |state| {
                let me = state.store.my_user_id;
                let family_id = family_id.or_else(|| state.store.home_family_id());
                let applied = family_id.and_then(|family_id| {
                    state.store.with_family(family_id, |store| {
                        store.member_joined(&user, password_reset)
                    })
                });
                user.id == me && applied.is_none()
            })?;
            // It is ME, in a family this client does not hold — the owner
            // approved a request, an invitation was accepted, a family was
            // made on another device (docs/protocol.md, "Several families"):
            // `/me`, that family and everything after it, now, rather than
            // at the next tick of the waiting screen's poll.
            if joined_me {
                resync_now();
            }
            None
        }
        ServerFrame::MemberLeft { family_id, user_id } => {
            let me_out = live.update(session, |state| {
                let me = state.store.my_user_id;
                let family_id = family_id.or_else(|| state.store.home_family_id());
                if user_id != me {
                    if let Some(family_id) = family_id {
                        state
                            .store
                            .with_family(family_id, |store| store.member_left(user_id));
                    }
                    return false;
                }
                // It is ME who is out of THAT family — the owner removed me,
                // or I left from another device: its chats, board, pack and
                // roster go, and only its.
                if let Some(family_id) = family_id {
                    drop_family(state, family_id);
                }
                true
            })?;
            // `/me` says what I am now, and the family gate takes it from
            // there when no family is left.
            if me_out {
                resync_now();
            }
            None
        }
        ServerFrame::MemberDeleted { family_id, member } => {
            live.update(session, |state| match family_id {
                Some(family_id) => {
                    let applied = state
                        .store
                        .with_family(family_id, |store| store.member_deleted(&member));
                    if applied.is_none() {
                        state
                            .store
                            .names
                            .insert(member.id, member.display_name.clone());
                    }
                }
                // An account that was in no family: keyed on the member.
                None => state.store.member_deleted(&member),
            });
            // Their direct chat goes with them, both halves.
            refresh();
            None
        }
        ServerFrame::FamilyOwner { family_id, user_id } => {
            let mine_on_screen = live.update(session, |state| {
                let family_id = family_id.or_else(|| state.store.home_family_id())?;
                state
                    .store
                    .with_family(family_id, |store| store.family_owner(user_id))?;
                Some(
                    user_id == state.store.my_user_id
                        && state.store.current_family_id() == Some(family_id),
                )
            })?;
            // The family is mine now: what only its owner is shown — the
            // invite code, the requests waiting, the reports — is read now,
            // not the next time the family pane happens to open. A family
            // away is read when it is shown.
            if mine_on_screen == Some(true) {
                let live = live.clone();
                let token = token.to_string();
                spawn_local(async move { read_family_admin(&live, session, &token).await });
            }
            None
        }
        // A paid family's deadline came or went: onto the family it names,
        // and the banner over its list with it (docs/protocol.md, "Paid
        // families").
        ServerFrame::FamilyPlan {
            family_id,
            delete_at,
        } => {
            live.update(session, |state| {
                state.store.apply_plan(family_id, delete_at)
            });
            None
        }
        ServerFrame::MemberBlocked { user_id, blocked } => {
            live.update(session, |state| state.store.set_blocked(user_id, blocked));
            // An unblock brings the direct chat back whole — from the list.
            if !blocked {
                refresh();
            }
            None
        }
        ServerFrame::ChatUpdated { chat } => {
            live.update(session, |state| {
                let chat_id = chat.id;
                state.store.upsert_chat(chat);
                // Gone from this member, or no longer listed in the family on
                // screen — a direct chat whose two people stopped sharing it.
                let shown = state
                    .store
                    .item(chat_id)
                    .is_some_and(|item| state.store.listed_here(&item.chat));
                if !shown {
                    close_if_open(state, chat_id);
                }
            });
            None
        }
        ServerFrame::ChatRemoved { chat_id } => {
            live.update(session, |state| drop_chat(state, chat_id));
            None
        }
        // An invitation to me, or — to the owner of the family it is into —
        // one of that family's (docs/protocol.md, "Several families").
        ServerFrame::Invitation { invitation } => {
            live.update(session, |state| state.store.apply_invitation(invitation));
            None
        }
        ServerFrame::InvitationRemoved { invitation_id } => {
            live.update(session, |state| {
                state.store.remove_invitation(invitation_id)
            });
            None
        }
        ServerFrame::BoardNote { note } => {
            let author = note.author_id;
            let news = live.update(session, |state| {
                // On the board of the family it names — on screen or away.
                let family_id = note.family_id.or_else(|| state.store.home_family_id())?;
                let me = state.store.my_user_id;
                let blocked = author.is_some_and(|author| state.store.blocked.contains(&author));
                let board = state.store.board_mut(family_id)?;
                let before = board.unread();
                board.apply_frame(note);
                let mine = Some(me) == author;
                let said = (!mine && !blocked && board.unread() > before).then(|| {
                    let who = author
                        .and_then(|author| state.store.names.get(&author).cloned())
                        .unwrap_or_else(|| t("Someone").to_string());
                    let family = state.store.family_name(family_id);
                    (
                        fc_text::notify::title(family.as_deref(), &who, false),
                        family_id,
                    )
                });
                said
            });
            // A note is news only when it SAYS something new — a note that
            // was moved raises no badge, and notifies nobody either.
            if let Some(Some((title, family_id))) = news {
                if !in_front() && crate::notify::wanted() {
                    let live = live.clone();
                    crate::notify::tell(&title, fc_text::notify::new_note(), "board", move || {
                        // That family's board.
                        show_family(&live, session, family_id);
                        live.update(session, |state| {
                            state.board_open = true;
                            state.open_chat = None;
                            state.panel = None;
                        });
                    });
                }
            }
            None
        }
        // One sticker of the pack, added or removed. Applied for everybody
        // — a blocked member's items are the family's like anybody's
        // (docs/protocol.md, "A block") — and said to nobody: a pack change
        // never notifies and never counts as unread.
        ServerFrame::PackItem { item } => {
            live.update(session, |state| {
                // Into the pack of the family it names.
                let family_id = item.family_id.or_else(|| state.store.home_family_id());
                if let Some(pack) = family_id.and_then(|id| state.store.pack_mut(id)) {
                    pack.apply_frame(item);
                }
            });
            None
        }
        // A call's signalling. Every one of these is for the call this tab
        // HOLDS and no other (calls.rs), which is what lets one person be
        // signed in on several devices without the server tracking them.
        ServerFrame::CallOffer {
            call_id,
            chat_id,
            from_user_id,
            sdp,
            video,
        } => {
            // A call is only ever offered in a direct chat, and only a
            // member's is worth ringing for: a blocked member's is hidden
            // by the server, which never delivers it.
            calls.offered(call_id, chat_id, from_user_id, sdp, video);
            None
        }
        ServerFrame::CallRinging { call_id } => {
            calls.ringing(&call_id);
            None
        }
        ServerFrame::CallAnswer { call_id, sdp } => {
            calls.answered(call_id, sdp);
            None
        }
        ServerFrame::CallIce { call_id, candidate } => {
            calls.candidate(&call_id, candidate);
            None
        }
        ServerFrame::CallEnd { call_id, reason } => {
            calls.ended(&call_id, &reason);
            None
        }
        // A refusal. Only the ones that answer a call frame belong to
        // anything on screen; the rest are for the log the browser keeps.
        ServerFrame::Error { code, call_id, .. } => {
            if let Some(call_id) = call_id {
                calls.refused(&call_id, &code);
            }
            None
        }
        // Everything this client has not learned yet, `pong` included —
        // stepped over, which is the protocol's compatibility rule.
        ServerFrame::Unknown => None,
    }
}

/// "X is typing…" goes when its frame is TYPING_TTL_MS old: a typing frame
/// says "still", never "stopped".
async fn sweep_typing(live: Live, session: u64) {
    while live.is_live(session) {
        gloo_timers::future::TimeoutFuture::new(TYPING_SWEEP_MS).await;
        let now = now_ms();
        // Only when something actually went, or every tick would draw the
        // whole app again for nothing.
        let stale = live.read(|state| {
            state
                .store
                .typing
                .values()
                .flat_map(|typing| typing.values())
                .any(|stamp| now - stamp >= store::TYPING_TTL_MS)
        });
        if stale {
            live.update(session, |state| state.store.prune_typing(now));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wasm_bindgen_test::*;

    /// A group gone from this member closes the pane showing it, and only
    /// that one (docs/protocol.md, "Groups").
    #[wasm_bindgen_test]
    fn a_group_gone_closes_its_pane_and_no_other() {
        let group = crate::model::ChatListItem {
            chat: crate::model::Chat {
                id: 77,
                kind: "group".into(),
                member_ids: Some(vec![7, 9]),
                admin_user_id: Some(9),
                ..Default::default()
            },
            ..Default::default()
        };
        let mut state = AppState {
            open_chat: Some(77),
            at_newest: true,
            ..AppState::default()
        };
        state.store.my_user_id = 7;
        state.store.chats.push(group);
        state.store.drafts.insert(77, "half".into());
        drop_chat(&mut state, 42);
        assert_eq!(state.open_chat, Some(77), "another chat's removal");
        drop_chat(&mut state, 77);
        assert_eq!(state.open_chat, None);
        assert!(!state.at_newest && state.opening.is_none());
        assert!(state.store.item(77).is_none() && state.store.drafts.is_empty());
    }

    /// Only a catch-up for the connection that is up NOW may let its frames
    /// move the cursors it caught up: not the one that ran before any socket
    /// opened, not one for a socket that has since dropped, and not one for
    /// an earlier connection.
    #[wasm_bindgen_test]
    fn only_a_catch_up_on_this_connection_counts_as_caught_up() {
        let mut state = AppState {
            connected: true,
            link: 3,
            ..AppState::default()
        };
        assert!(on_this_link(&state, Some(3)));
        assert!(!on_this_link(&state, None), "before any socket opened");
        assert!(!on_this_link(&state, Some(2)), "an earlier connection's");
        state.connected = false;
        assert!(
            !on_this_link(&state, Some(3)),
            "a connection that has dropped"
        );
    }

    /// Nobody has been shown a board that is not the pane in front of them.
    #[wasm_bindgen_test]
    fn a_board_that_is_not_open_has_shown_nobody_anything() {
        let state = AppState::default();
        assert!(!board_on_screen(&state));
    }

    fn me(pending: bool) -> crate::model::Me {
        crate::model::Me {
            user: crate::model::User {
                id: 7,
                ..Default::default()
            },
            pending_join_request: pending.then(|| crate::model::PendingJoin {
                family_id: 3,
                family_name: "The Smiths".into(),
                created_at: None,
            }),
            ..Default::default()
        }
    }

    /// A reload in the waiting room must not forget that it was waiting:
    /// the refusal is only ever told by the request vanishing, and a tab
    /// that had forgotten would take "declined" for "never asked".
    #[wasm_bindgen_test]
    fn a_reload_remembers_the_request_it_was_waiting_on() {
        let fresh = || {
            Live::new(
                AppState {
                    token: Some("t".into()),
                    ..AppState::default()
                },
                std::rc::Rc::new(|| {}),
            )
        };
        let live = fresh();
        apply_account(&live, live.session(), &me(true));
        assert_eq!(
            crate::session::awaiting_join(),
            Some(7),
            "kept for a reload"
        );

        // The reload: a new page, and a `/me` that no longer has it.
        let live = fresh();
        apply_account(&live, live.session(), &me(false));
        assert!(live.read(|state| state.store.join_declined));
        assert_eq!(
            crate::session::awaiting_join(),
            None,
            "said once, then forgotten"
        );

        // Somebody else signing in on the same tab is not the one who waited.
        crate::session::set_awaiting_join(Some(8));
        let live = fresh();
        apply_account(&live, live.session(), &me(false));
        assert!(!live.read(|state| state.store.join_declined));
        crate::session::set_awaiting_join(None);
    }

    fn family(max_members: Option<i64>) -> crate::model::Family {
        crate::model::Family {
            id: 3,
            name: "The Smiths".into(),
            max_members,
            ..Default::default()
        }
    }

    /// A roster read asked for before the owner's own change answered must
    /// not put the old settings back — but its members still count.
    #[wasm_bindgen_test]
    fn a_roster_read_older_than_a_change_does_not_undo_it() {
        let mut store = crate::store::Store {
            family: Some(family(None)),
            ..Default::default()
        };
        let asked = store.family_writes;
        store.apply_family(family(Some(6)));
        let roster = crate::model::Roster {
            family: Some(family(None)),
            members: vec![crate::model::Member {
                id: 9,
                display_name: "Anna".into(),
                ..Default::default()
            }],
            ..Default::default()
        };
        take_roster(&mut store, roster.clone(), asked);
        assert_eq!(
            store.family.as_ref().unwrap().max_members,
            Some(6),
            "the change stands"
        );
        assert_eq!(store.members.len(), 1, "the members are taken");
        // A read asked for after it is the newer copy, and is taken whole.
        let now = store.family_writes;
        take_roster(&mut store, roster, now);
        assert_eq!(store.family.as_ref().unwrap().max_members, None);
    }

    // --- The sticker pack, over the wire ----------------------------------
    //
    // The halves no pure test reaches: WHICH requests a sync makes, in what
    // order, and what it does with each answer. Run against a stand-in for
    // `fetch` (fake_server.rs), so the path under test is the shipped one —
    // api.rs included — with no server on this machine.

    use crate::fake_server::{Answer, FakeServer};
    use serde_json::json;

    /// The requests these tests are about (`FakeServer::asked`).
    const OURS: &[&str] = &["/families/3/pack", "/attachments"];

    /// Signed in, in family 3 — the family every request below names.
    fn signed_in() -> Live {
        let mut state = AppState {
            token: Some("t".into()),
            ..AppState::default()
        };
        let family = crate::model::Family {
            id: 3,
            name: "The Smiths".into(),
            ..Default::default()
        };
        state.store.my_user_id = 7;
        state.store.families = vec![family.clone()];
        state.store.family = Some(family);
        Live::new(state, std::rc::Rc::new(|| {}))
    }

    /// A live item as the server writes one.
    fn wire_item(id: i64, pack_seq: i64) -> serde_json::Value {
        json!({"id": id, "added_by": 7, "pack_seq": pack_seq,
               "created_at": "2026-09-30T10:00:00Z",
               "attachment": {"id": 700 + id, "kind": "photo", "mime": "image/webp",
                              "size": 11, "has_preview": false}})
    }

    fn held(live: &Live) -> Vec<i64> {
        live.read(|state| {
            state
                .store
                .pack
                .listed()
                .iter()
                .map(|item| item.id)
                .collect()
        })
    }

    /// THE FIRST SYNC OF A SESSION READS THE WHOLE PACK — one request, and
    /// not the change feed — and what it reads replaces what is held, with
    /// the cursor at the mark that came with it. Whether it counts as
    /// caught up is the CONNECTION's to say: only a sync for the link that
    /// is up now lets frames move the cursor.
    #[wasm_bindgen_test]
    async fn the_first_pack_sync_reads_the_whole_pack_once() {
        let server = FakeServer::answering(|asked| match asked.line().as_str() {
            "GET /families/3/pack" => Answer::Json(
                200,
                json!({"items": [wire_item(1, 10), wire_item(2, 12)], "max_pack_seq": 12}),
            ),
            _ => Answer::refusal(404, "not_found"),
        });
        let live = signed_in();
        let session = live.session();

        // Before any socket has opened.
        sync_pack(&live, session, "t", 3, 12, None).await;
        assert_eq!(server.lines(OURS), vec!["GET /families/3/pack"]);
        assert_eq!(
            server.asked(OURS)[0].content_type,
            "",
            "a read sends no body to have a type"
        );
        assert_eq!(held(&live), vec![1, 2]);
        live.read(|state| {
            let pack = &state.store.pack;
            assert!(pack.loaded);
            assert_eq!(pack.cursor, 12);
            assert_eq!(
                pack.items[&2].attachment.as_ref().map(|picture| picture.id),
                Some(702)
            );
            assert!(!pack.caught_up, "no connection to have caught up on");
        });

        // Loaded, and the family's mark says nothing has changed: NOTHING
        // is asked — and on the connection that is up, that is caught up.
        live.now(|state| {
            state.connected = true;
            state.link = 3;
        });
        sync_pack(&live, session, "t", 3, 12, Some(2)).await;
        assert!(
            !live.read(|state| state.store.pack.caught_up),
            "an earlier connection's catch-up is not this one's"
        );
        sync_pack(&live, session, "t", 3, 12, Some(3)).await;
        assert!(live.read(|state| state.store.pack.caught_up));
        assert_eq!(server.lines(OURS).len(), 1, "{:?}", server.lines(OURS));
    }

    /// AFTER THAT, ONLY WHAT CHANGED: the feed from the cursor, looped
    /// until a SHORT page — each page asked for from the highest seq of the
    /// one before, not from the cursor the loop started at — tombstones
    /// applied, and never the whole pack again.
    #[wasm_bindgen_test]
    async fn a_later_pack_sync_loops_the_change_feed_to_a_short_page() {
        let full: Vec<serde_json::Value> = (0..FEED_PAGE as i64)
            .map(|index| wire_item(100 + index, 21 + index))
            .collect();
        let last_of_full = 20 + FEED_PAGE as i64;
        let second =
            format!("GET /families/3/pack/changes?after_seq={last_of_full}&limit={FEED_PAGE}");
        let first = format!("GET /families/3/pack/changes?after_seq=20&limit={FEED_PAGE}");
        let server = {
            let (first, second) = (first.clone(), second.clone());
            FakeServer::answering(move |asked| {
                let line = asked.line();
                if line == first {
                    Answer::Json(200, json!({"items": full}))
                } else if line == second {
                    Answer::Json(
                        200,
                        json!({"items": [{"id": 1, "deleted": true, "pack_seq": 300},
                                         wire_item(3, 301)]}),
                    )
                } else {
                    Answer::refusal(404, "not_found")
                }
            })
        };
        let live = signed_in();
        let session = live.session();
        live.now(|state| {
            state.connected = true;
            state.link = 1;
            let pack = &mut state.store.pack;
            pack.apply_full(
                vec![crate::model::PackItem {
                    id: 1,
                    pack_seq: 10,
                    added_by: Some(7),
                    attachment: Some(crate::model::Attachment {
                        id: 701,
                        kind: "photo".into(),
                        ..Default::default()
                    }),
                    ..Default::default()
                }],
                20,
            );
        });

        sync_pack(&live, session, "t", 3, 301, Some(1)).await;

        assert_eq!(server.lines(OURS), vec![first, second]);
        let ids = held(&live);
        assert_eq!(ids.len(), FEED_PAGE as usize + 1);
        assert!(!ids.contains(&1), "the tombstone took it out");
        assert!(ids.contains(&3) && ids.contains(&100));
        live.read(|state| {
            let pack = &state.store.pack;
            assert!(pack.gone.contains(&1));
            assert_eq!(pack.cursor, 301, "the highest seq of the last page");
            assert!(pack.caught_up);
        });
    }

    /// #217: a whole read of the board that fails is said — the board is
    /// not "Loading" for good — and the next read, landing, takes it back.
    #[wasm_bindgen_test]
    async fn a_board_that_fails_to_load_says_so_until_it_loads() {
        use std::cell::Cell;
        use std::rc::Rc;
        let down = Rc::new(Cell::new(true));
        let _server = {
            let down = down.clone();
            FakeServer::answering(move |asked| {
                if asked.path != "/families/3/board" {
                    Answer::refusal(404, "not_found")
                } else if down.get() {
                    Answer::Nothing
                } else {
                    Answer::Json(200, json!({"notes": [], "max_board_seq": 4}))
                }
            })
        };
        let live = signed_in();
        let session = live.session();
        sync_board(&live, session, "t", 3, 0, None).await;
        live.read(|state| {
            assert!(!state.store.board.loaded);
            assert!(state.store.board.failed, "said, not loading for good");
        });
        down.set(false);
        sync_board(&live, session, "t", 3, 0, None).await;
        live.read(|state| {
            assert!(state.store.board.loaded);
            assert!(!state.store.board.failed);
        });
    }

    /// QUIET ON FAILURE, and honest about it: a read the server did not
    /// answer leaves the pack as it was, moves no cursor, and does NOT
    /// count as caught up — so the next connection tries again, and no
    /// frame moves the cursor past changes this tab never saw.
    #[wasm_bindgen_test]
    async fn a_pack_sync_that_fails_is_not_caught_up() {
        let server = FakeServer::answering(|asked| {
            if asked.path.starts_with("/families/3/pack/changes") {
                Answer::Nothing
            } else {
                Answer::Json(502, json!({}))
            }
        });
        let live = signed_in();
        let session = live.session();
        live.now(|state| {
            state.connected = true;
            state.link = 1;
        });

        sync_pack(&live, session, "t", 3, 12, Some(1)).await;
        live.read(|state| {
            assert!(!state.store.pack.loaded, "a 502 is not an empty pack");
            assert!(!state.store.pack.caught_up);
        });

        live.now(|state| state.store.pack.apply_full(Vec::new(), 5));
        sync_pack(&live, session, "t", 3, 12, Some(1)).await;
        live.read(|state| {
            assert_eq!(state.store.pack.cursor, 5);
            assert!(!state.store.pack.caught_up);
        });
        assert_eq!(server.lines(OURS).len(), 2);

        // A read that lands after the session ended writes nothing.
        let server = FakeServer::answering(|_| {
            Answer::Json(
                200,
                json!({"items": [wire_item(1, 10)], "max_pack_seq": 10}),
            )
        });
        let live = signed_in();
        let stale = live.session();
        live.end_session();
        sync_pack(&live, stale, "t", 3, 10, None).await;
        // A family the session no longer holds is not even asked about.
        assert!(server.lines(OURS).is_empty());
        assert!(
            held(&live).is_empty(),
            "the last person's pack is not this one's"
        );
    }

    fn sticker_job(file: Option<web_sys::Blob>) -> outbox::Upload {
        outbox::Upload {
            client_msg_id: "sticker".into(),
            item: crate::staged::OutgoingItem::new(
                &crate::staged::Prepared {
                    kind: "photo".into(),
                    mime: "image/webp".into(),
                    size: 11,
                    width: Some(512),
                    height: Some(512),
                    source_attachment_id: Some(71),
                    ..Default::default()
                },
                -1,
            ),
            bytes: crate::staged::StagedBytes {
                file,
                preview: None,
            },
        }
    }

    /// A queued sticker row, as a reload leaves it: the row, and no bytes.
    fn reloaded_with_a_queued_sticker() -> Live {
        let live = signed_in();
        live.now(|state| {
            state.store.queue_send(
                42,
                "sticker".into(),
                crate::store::Draft {
                    attachments: vec![crate::staged::Prepared {
                        kind: "photo".into(),
                        mime: "image/webp".into(),
                        size: 11,
                        file: Some(web_sys::Blob::new().expect("a blob")),
                        source_attachment_id: Some(71),
                        ..Default::default()
                    }],
                    sticker: true,
                    ..Default::default()
                },
            );
            state.store.bytes.clear();
        });
        live
    }

    /// A STICKER SURVIVES A RELOAD: its bytes went with the tab, so the
    /// upload fetches the pack picture it is a copy of — the ORIGINAL,
    /// never the preview — and sends exactly those bytes up again, with no
    /// preview after them. They go back beside the row, so its bubble draws
    /// again and a retry does not fetch twice.
    #[wasm_bindgen_test]
    async fn a_sticker_whose_bytes_a_reload_took_is_fetched_again_and_sent() {
        let picture = b"RIFF\x04\x00\x00\x00WEBPVP8L the sticker".to_vec();
        let server = {
            let picture = picture.clone();
            FakeServer::answering(move |asked| {
                if asked.line() == "GET /attachments/71" {
                    Answer::Bytes(200, picture.clone(), "image/webp")
                } else if asked.method == "POST" && asked.path.starts_with("/attachments?") {
                    Answer::Json(
                        201,
                        json!({"attachment": {"id": 90, "kind": "photo", "mime": "image/webp",
                                              "size": asked.body.len()}}),
                    )
                } else {
                    Answer::refusal(404, "not_found")
                }
            })
        };
        let live = reloaded_with_a_queued_sticker();
        let session = live.session();
        let provisional = live.read(|state| state.store.outbox[0].items[0].provisional_id);
        let mut job = sticker_job(None);
        job.item.provisional_id = provisional;

        let landed = upload(&live, session, "t", job.clone())
            .await
            .expect("it went up");

        assert_eq!(landed.id, 90);
        let asked = server.asked(OURS);
        assert_eq!(
            server.lines(OURS),
            vec![
                "GET /attachments/71",
                "POST /attachments?kind=photo&width=512&height=512&family_id=3"
            ],
            "the original, then the upload — and no preview"
        );
        assert_eq!(asked[1].body, picture, "byte for byte what the pack holds");
        assert_eq!(asked[1].content_type, "image/webp");
        let kept = live
            .read(|state| {
                state
                    .store
                    .bytes
                    .get(&provisional)
                    .and_then(|bytes| bytes.file.clone())
            })
            .expect("back beside the row");
        assert_eq!(kept.size() as usize, picture.len());

        // With its bytes in hand nothing is fetched: only the upload.
        job.bytes.file = Some(kept);
        upload(&live, session, "t", job).await.expect("again");
        assert_eq!(server.lines(OURS).len(), 3);
        assert!(server.lines(OURS)[2].starts_with("POST /attachments?"));
    }

    /// …AND IF THE PACK ITEM WENT MEANWHILE, there is nothing left to be a
    /// copy of: the row fails at once, under this client's own code, so the
    /// bubble says the sticker is gone rather than "attach it again" — and
    /// nothing is uploaded.
    #[wasm_bindgen_test]
    async fn a_reloaded_sticker_whose_pack_item_is_gone_fails_as_gone() {
        let server = FakeServer::answering(|_| Answer::refusal(404, "attachment_not_found"));
        let live = reloaded_with_a_queued_sticker();
        let session = live.session();

        let refused = upload(&live, session, "t", sticker_job(None))
            .await
            .expect_err("nothing to send");

        assert_eq!(refused.code(), Some(outbox::STICKER_GONE));
        assert!(outbox::is_terminal(&refused), "not retried");
        assert_eq!(
            outbox::refusal(&refused),
            "Not sent: that sticker is no longer in the family's stickers."
        );
        assert_eq!(server.lines(OURS), vec!["GET /attachments/71"]);

        // A network that dropped is NOT that: it stays retryable.
        drop(server);
        let _server = FakeServer::answering(|_| Answer::Nothing);
        let dropped = upload(&live, session, "t", sticker_job(None))
            .await
            .expect_err("no answer");
        assert!(!outbox::is_terminal(&dropped), "{dropped:?}");
    }

    // --- Several families, over the wire (docs/protocol.md, "Several
    // families") ------------------------------------------------------------

    fn wire_family(id: i64, name: &str, role: &str) -> serde_json::Value {
        json!({"id": id, "name": name, "join_policy": "open", "created_at": "2026-10-22T10:00:00Z",
               "ai_history": true, "ai_vision": false, "ai_history_photos": false,
               "ai_greeting": false, "ai_faces": false, "ai_transcripts": false,
               "ai_lookups": false, "greeting_places": [], "role": role})
    }

    fn wire_roster(id: i64, name: &str, members: &[(i64, &str)]) -> serde_json::Value {
        let members: Vec<serde_json::Value> = members
            .iter()
            .map(|(user, display)| {
                json!({"id": user, "username": display.to_lowercase(), "display_name": display,
                       "role": "member", "avatar_version": 0})
            })
            .collect();
        json!({"family": wire_family(id, name, "member"), "members": members,
               "max_board_seq": 0, "max_pack_seq": 0, "blocked_user_ids": []})
    }

    /// THE RESYNC: `/me`, then EVERY family's roster with its own board —
    /// each by its id — then the chats of every family; and every request
    /// says this client knows about several families.
    #[wasm_bindgen_test]
    async fn the_resync_reads_every_family_and_says_it_knows_several() {
        crate::session::set_shown_family(7, None);
        let server = FakeServer::answering(|asked| match asked.line().as_str() {
            "GET /me" => Answer::Json(
                200,
                json!({"user": {"id": 7, "username": "me", "display_name": "Me"},
                       "family": wire_family(3, "Parents", "member"), "role": "member",
                       "families": [wire_family(3, "Parents", "member"), wire_family(4, "Ours", "owner")],
                       "pending_join_requests": [], "invitations": [],
                       "member_families_enabled": true, "max_families_per_account": 5,
                       "blocked_user_ids": [], "calls_enabled": false, "video_calls_enabled": false}),
            ),
            "GET /families/3" => {
                Answer::Json(200, wire_roster(3, "Parents", &[(7, "Me"), (9, "Anna")]))
            }
            "GET /families/4" => {
                Answer::Json(200, wire_roster(4, "Ours", &[(7, "Me"), (12, "Cleo")]))
            }
            "GET /families/3/board" | "GET /families/4/board" => {
                Answer::Json(200, json!({"notes": [], "max_board_seq": 0}))
            }
            "GET /chats" => Answer::Json(
                200,
                json!({"chats": [
                    {"chat": {"id": 42, "kind": "family", "title": "Parents", "peer_user_id": null,
                              "family_ids": [3]}, "last_message": null, "unread_count": 2,
                     "last_read_message_id": 0},
                    {"chat": {"id": 43, "kind": "family", "title": "Ours", "peer_user_id": null,
                              "family_ids": [4]}, "last_message": null, "unread_count": 0,
                     "last_read_message_id": 0}]}),
            ),
            _ => Answer::refusal(404, "not_found"),
        });
        let live = Live::new(
            AppState {
                token: Some("t".into()),
                ..AppState::default()
            },
            std::rc::Rc::new(|| {}),
        );
        let session = live.session();
        let expired: Rc<dyn Fn()> = Rc::new(|| {});
        resync(&live, session, "t", &expired, None).await;
        gloo_timers::future::TimeoutFuture::new(50).await;
        let under = &["/me", "/families", "/chats"];
        let lines = server.lines(under);
        for wanted in [
            "GET /me",
            "GET /families/3",
            "GET /families/4",
            "GET /families/3/board",
            "GET /families/4/board",
            "GET /chats",
        ] {
            assert!(lines.contains(&wanted.to_string()), "{wanted} in {lines:?}");
        }
        assert!(
            lines.iter().position(|line| line == "GET /families/4")
                < lines.iter().position(|line| line == "GET /chats"),
            "every family before the chats: {lines:?}"
        );
        assert!(
            server
                .asked(under)
                .iter()
                .all(|asked| asked.families == "1"),
            "X-FC-Families: 1 on every request"
        );
        live.read(|state| {
            let store = &state.store;
            assert_eq!(store.current_family_id(), Some(3), "the home family");
            assert_eq!(store.members.len(), 2);
            assert_eq!(
                store.roster_of(4),
                vec![(7, "Me".to_string()), (12, "Cleo".to_string())]
            );
            assert!(store.board.loaded && store.board_of(4).is_some_and(|board| board.loaded));
            assert_eq!(
                store.sorted_chats().len(),
                1,
                "the family on screen's chats"
            );
            assert_eq!(store.unread_in(3), 2);
        });
        assert_eq!(
            crate::session::shown_family(7),
            Some(3),
            "kept for a reload"
        );
        crate::session::set_shown_family(7, None);
    }

    /// Showing another family puts away whatever pane was open on the one
    /// before, and is remembered for the next reload.
    #[wasm_bindgen_test]
    fn showing_another_family_puts_the_panes_away_and_is_remembered() {
        let live = signed_in();
        let session = live.session();
        live.now(|state| {
            state.store.families.push(crate::model::Family {
                id: 4,
                name: "Ours".into(),
                ..Default::default()
            });
            state.open_chat = Some(42);
            state.board_open = true;
        });
        assert!(show_family(&live, session, 4));
        live.read(|state| {
            assert_eq!(state.store.current_family_id(), Some(4));
            assert!(state.open_chat.is_none() && !state.board_open);
            assert_eq!(state.store.preferred_family, Some(4));
        });
        assert_eq!(crate::session::shown_family(7), Some(4));
        assert!(!show_family(&live, session, 4), "already on screen");
        assert!(!show_family(&live, session, 9), "not a family held");
        crate::session::set_shown_family(7, None);
    }

    /// Uploads name their family, groups are made in the family on screen,
    /// and an owner's endpoints name it in the path.
    #[wasm_bindgen_test]
    async fn a_familys_endpoints_name_it() {
        let server = FakeServer::answering(|asked| match asked.line().as_str() {
            "POST /chats/groups" => Answer::Json(
                201,
                json!({"chat": {"id": 77, "kind": "group", "title": "Cousins",
                                "peer_user_id": null, "member_ids": [7, 9], "admin_user_id": 7,
                                "family_ids": [4]}}),
            ),
            "POST /families/4/invitations" => Answer::Json(
                201,
                json!({"invitation": {"id": 5, "family_id": 4, "family_name": "Ours",
                        "invited_by": {"id": 7, "username": "me", "display_name": "Me"},
                        "user": {"id": 9, "username": "anna", "display_name": "Anna"}}}),
            ),
            "POST /invitations/5/decline"
            | "DELETE /families/4/invitations/5"
            | "PUT /families/members/9/block" => Answer::Json(204, serde_json::Value::Null),
            "POST /families/join" => {
                Answer::Json(200, json!({"status": "pending", "family_id": 6}))
            }
            _ => Answer::refusal(404, "not_found"),
        });
        let chat = api::create_group("t", Some(4), "Cousins", &[9])
            .await
            .expect("made");
        assert_eq!(chat.family_ids, Some(vec![4]));
        let made = server.asked(&["/chats/groups"]);
        assert_eq!(made[0].json()["family_id"], json!(4));
        assert_eq!(made[0].families, "1");
        let invitation = api::invite("t", Some(4), 9).await.expect("invited");
        assert_eq!(invitation.user.id, 9);
        assert_eq!(
            server.asked(&["/families/4/invitations"])[0].json(),
            json!({"user_id": 9})
        );
        api::withdraw_invitation("t", Some(4), 5)
            .await
            .expect("withdrawn");
        api::decline_invitation("t", 5).await.expect("declined");
        assert_eq!(
            server.lines(&["/families/4/invitations", "/invitations"]),
            vec![
                "POST /families/4/invitations",
                "DELETE /families/4/invitations/5",
                "POST /invitations/5/decline"
            ]
        );
        assert_eq!(
            api::family_path(None),
            "/families/mine",
            "no family named: the home one"
        );
        // A block names no family: it is anybody this account shares one
        // with, and holds in every family.
        api::set_blocked("t", 9, true).await.expect("blocked");
        assert_eq!(
            server.lines(&["/families/members"]),
            vec!["PUT /families/members/9/block"]
        );
        // A join names the family the code belongs to, joined or waiting.
        let joined = api::join_family("t", "ABCD2345").await.expect("answered");
        assert_eq!(
            (joined.status.as_str(), joined.family_id),
            ("pending", Some(6))
        );
    }
}
