//! Where the token lives, and how the tab remembers who is signed in.
//!
//! `sessionStorage`, NOT `localStorage` (docs/protocol.md, "A browser is a
//! client too"): the token is the whole credential, and one that outlives
//! the tab is one left behind on a shared machine. Closing the tab is a
//! sign-out. Device state in `localStorage` includes the board's seen
//! marks, the last family shown, sticker and reaction recents, played
//! video and voice message marks, and voice playback speed. Sign-out clears
//! sticker and reaction recents and the played marks.
//!
//! Every accessor is total. Storage can be absent or throw — a private
//! window, a browser configured to block site data — and a chat client that
//! panicked there would be a white page rather than a login form.

use serde::{Deserialize, Serialize};
use web_sys::window;

use crate::store::Outgoing;

const TOKEN_KEY: &str = "fc.token";

/// What this tab has written and the server has not confirmed — kept where
/// the token is, so a reload goes on sending it instead of losing it, and
/// closing the tab forgets it with the session (docs/protocol.md, "Sending
/// on an unreliable network": a message the sender believes they sent is
/// the worst failure there is).
const OUTBOX_KEY: &str = "fc.outbox";

/// The outbox as stored: whose it is, so its bubbles draw as theirs before
/// `/me` has answered, and the rows.
#[derive(Debug, Serialize, Deserialize)]
struct SavedOutbox {
    user_id: i64,
    rows: Vec<Outgoing>,
}

fn storage() -> Option<web_sys::Storage> {
    window()?.session_storage().ok()?
}

/// The two seen marks for each account and family's board persist in
/// `localStorage` (docs/protocol.md, "A browser is a client too"). They record
/// how far the browser has shown this account the board. Keeping the marks
/// across sign-ins keeps the badge from counting the whole board as new.
const BOARD_MARKS_KEY: &str = "fc.board.seen.";

fn lasting() -> Option<web_sys::Storage> {
    window()?.local_storage().ok()?
}

#[derive(Debug, Serialize, Deserialize)]
struct SavedMarks {
    note_id: i64,
    content_seq: i64,
}

/// Where `user_id`'s marks for one family's board are kept — also what a
/// `storage` event from another tab names when it moves them. A board is a
/// family's, so its marks are too (docs/protocol.md, "Several families").
pub fn board_marks_key(user_id: i64, family_id: i64) -> String {
    format!("{BOARD_MARKS_KEY}{user_id}.{family_id}")
}

/// Where they were kept before several families: one board per account.
fn legacy_board_marks_key(user_id: i64) -> String {
    format!("{BOARD_MARKS_KEY}{user_id}")
}

fn read_marks(key: &str) -> Option<fc_text::board::Marks> {
    lasting()
        .and_then(|storage| storage.get_item(key).ok()?)
        .and_then(|json| serde_json::from_str::<SavedMarks>(&json).ok())
        .map(|saved| fc_text::board::Marks {
            note_id: saved.note_id,
            content_seq: saved.content_seq,
        })
}

/// The marks this browser keeps for `user_id` on `family_id`'s board — none
/// at all (zero) for a board it has never shown that account, which then
/// counts the whole wall, as an app does on its first launch. The HOME
/// family's falls back to the marks kept before several families, which
/// were that family's: an update is not a reason to cry wolf.
pub fn board_marks(user_id: i64, family_id: i64, home: bool) -> fc_text::board::Marks {
    read_marks(&board_marks_key(user_id, family_id))
        .or_else(|| {
            home.then(|| read_marks(&legacy_board_marks_key(user_id)))
                .flatten()
        })
        .unwrap_or_default()
}

/// Keep `marks` for `user_id` on `family_id`'s board — never below what is
/// already kept: two tabs of one account both write, and neither may walk
/// the other's back.
pub fn save_board_marks(user_id: i64, family_id: i64, marks: fc_text::board::Marks) {
    if user_id == 0 || family_id == 0 {
        return;
    }
    let Some(storage) = lasting() else { return };
    let held = read_marks(&board_marks_key(user_id, family_id)).unwrap_or_default();
    let kept = fc_text::board::later(held, marks);
    let saved = SavedMarks {
        note_id: kept.note_id,
        content_seq: kept.content_seq,
    };
    if let Ok(json) = serde_json::to_string(&saved) {
        let _ = storage.set_item(&board_marks_key(user_id, family_id), &json);
    }
}

/// The family this device showed `user_id` last — the one a reload opens
/// in, while the account is still in it (docs/protocol.md, "Several
/// families": a current family, kept per account on the device). Kept in
/// `localStorage` beside the board's marks: a number, and nothing anybody
/// wrote.
const SHOWN_FAMILY_KEY: &str = "fc.family.shown.";

pub fn shown_family(user_id: i64) -> Option<i64> {
    lasting()?
        .get_item(&format!("{SHOWN_FAMILY_KEY}{user_id}"))
        .ok()??
        .parse()
        .ok()
}

pub fn set_shown_family(user_id: i64, family_id: Option<i64>) {
    let Some(storage) = lasting() else { return };
    if user_id == 0 {
        return;
    }
    let key = format!("{SHOWN_FAMILY_KEY}{user_id}");
    match family_id {
        Some(family_id) => {
            let _ = storage.set_item(&key, &family_id.to_string());
        }
        None => {
            let _ = storage.remove_item(&key);
        }
    }
}

/// Which stickers this person used last on this DEVICE — the pack items'
/// ids, newest first, and nothing else (docs/protocol.md, "Sticker pack":
/// which stickers somebody used most recently is that device's own
/// business, and is never on the wire).
///
/// Kept in `localStorage`, beside the board's marks and NOT beside the
/// token: the rule every client keeps is that the recents are the
/// device's, survive a restart, and go at sign-out. `sessionStorage` is the
/// tab's — a browser closed and opened again would forget them, and a
/// second tab would never have had them. What stops them being left behind
/// on a shared machine is [`clear`], which takes them with the token; they
/// are one account's besides, and another account reads none of them.
///
/// Every access is guarded like every other here: `localStorage` can be
/// absent, and can THROW — on the accessor, on a read, on a write (a
/// private window, site data blocked, a quota of nought) — and each of
/// those is "nothing kept", never a panic.
const PACK_RECENTS_KEY: &str = "fc.pack.recent";

/// The recents as stored: whose they are, and the ids.
#[derive(Debug, Serialize, Deserialize)]
struct SavedRecents {
    user_id: i64,
    ids: Vec<i64>,
}

/// Where one family's recents are kept: a pack is a family's, and so are
/// the stickers somebody reached for in it.
fn pack_recents_key(family_id: i64) -> String {
    format!("{PACK_RECENTS_KEY}.{family_id}")
}

fn read_recents(key: &str, user_id: i64) -> Option<Vec<i64>> {
    lasting()
        .and_then(|storage| storage.get_item(key).ok()?)
        .and_then(|json| serde_json::from_str::<SavedRecents>(&json).ok())
        .filter(|saved| saved.user_id == user_id && user_id != 0)
        .map(|mut saved| {
            saved.ids.truncate(fc_text::pack::RECENTS_MAX);
            saved.ids
        })
}

/// The recents this device keeps for `user_id` in `family_id`'s pack — none
/// when it has sent no sticker there as that account, and none where
/// storage is absent, blocked or holds something that cannot be read. The
/// HOME family's falls back to the list kept before several families.
pub fn pack_recents(user_id: i64, family_id: i64, home: bool) -> Vec<i64> {
    read_recents(&pack_recents_key(family_id), user_id)
        .or_else(|| {
            home.then(|| read_recents(PACK_RECENTS_KEY, user_id))
                .flatten()
        })
        .unwrap_or_default()
}

/// `id` was just sent from `family_id`'s pack: it goes first. Answers the
/// list as it now stands, which is what the panel draws — whether or not
/// storage took it.
pub fn use_pack_item(user_id: i64, family_id: i64, home: bool, id: i64) -> Vec<i64> {
    let ids = fc_text::pack::used(&pack_recents(user_id, family_id, home), id);
    if user_id != 0 {
        let saved = SavedRecents {
            user_id,
            ids: ids.clone(),
        };
        if let (Some(storage), Ok(json)) = (lasting(), serde_json::to_string(&saved)) {
            let _ = storage.set_item(&pack_recents_key(family_id), &json);
        }
    }
    ids
}

/// Which video messages this DEVICE has played, as that account — the
/// unplayed dot's memory (the plan for #79, S5.2, Decision 22: no played or
/// watched receipt is ever sent; the dot is the device's own knowledge).
/// The attachments' ids, newest first, the newest [`ROUND_PLAYED_MAX`] and
/// no more; kept in `localStorage` like the sticker recents, one account's,
/// and taken at sign-out ([`clear`]).
///
/// Kept in this tab's memory as well, so a storage that is absent or throws
/// still remembers for as long as the tab is open — a dot that came back on
/// every redraw would be a dot that lies.
const ROUND_PLAYED_KEY: &str = "fc.round.played";

/// How many played video messages are remembered (S5.2).
pub const ROUND_PLAYED_MAX: usize = 5_000;

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
struct SavedPlayed {
    user_id: i64,
    ids: Vec<i64>,
}

/// Which voice messages this DEVICE has played, as that account — the voice
/// bubble's unplayed dot, kept exactly as the video messages' is (the
/// approved design for #79: "the dot means you haven't played it yet";
/// never a receipt, never sent).
const VOICE_PLAYED_KEY: &str = "fc.voice.played";

thread_local! {
    static PLAYED_HERE: std::cell::RefCell<SavedPlayed> =
        std::cell::RefCell::new(SavedPlayed::default());
    static VOICE_PLAYED_HERE: std::cell::RefCell<SavedPlayed> =
        std::cell::RefCell::new(SavedPlayed::default());
}

/// Which played list: a video message's or a voice message's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Played {
    Round,
    Voice,
}

impl Played {
    fn key(self) -> &'static str {
        match self {
            Played::Round => ROUND_PLAYED_KEY,
            Played::Voice => VOICE_PLAYED_KEY,
        }
    }

    fn here(self) -> &'static std::thread::LocalKey<std::cell::RefCell<SavedPlayed>> {
        match self {
            Played::Round => &PLAYED_HERE,
            Played::Voice => &VOICE_PLAYED_HERE,
        }
    }
}

/// `played` with `id` in it: newest (largest id) first, once each, and the
/// newest [`ROUND_PLAYED_MAX`] only. Attachment ids only ever grow, so the
/// largest are the newest videos.
fn played_with(played: &[i64], id: i64) -> Vec<i64> {
    let mut ids: Vec<i64> = played.iter().copied().filter(|held| *held > 0).collect();
    if id > 0 && !ids.contains(&id) {
        ids.push(id);
    }
    ids.sort_unstable_by(|a, b| b.cmp(a));
    ids.dedup();
    ids.truncate(ROUND_PLAYED_MAX);
    ids
}

/// Whether `id` counts as played by `played`: in it — or OLDER than all of
/// a list that is full, which is a video so old it has been forgotten, and
/// must not grow its dot back.
fn played_in(played: &[i64], id: i64) -> bool {
    played.contains(&id)
        || (played.len() >= ROUND_PLAYED_MAX
            && played.iter().min().is_some_and(|oldest| id < *oldest))
}

fn played_list(kind: Played, user_id: i64) -> Vec<i64> {
    let stored = lasting()
        .and_then(|storage| storage.get_item(kind.key()).ok()?)
        .and_then(|json| serde_json::from_str::<SavedPlayed>(&json).ok())
        .filter(|saved| saved.user_id == user_id)
        .map(|saved| saved.ids)
        .unwrap_or_default();
    let here = kind.here().with(|here| {
        let here = here.borrow();
        if here.user_id == user_id {
            here.ids.clone()
        } else {
            Vec::new()
        }
    });
    here.iter()
        .fold(played_with(&stored, 0), |ids, id| played_with(&ids, *id))
}

fn is_played(kind: Played, user_id: i64, id: i64) -> bool {
    user_id != 0 && id > 0 && played_in(&played_list(kind, user_id), id)
}

fn mark_played(kind: Played, user_id: i64, id: i64) {
    if user_id == 0 || id <= 0 {
        return;
    }
    let saved = SavedPlayed {
        user_id,
        ids: played_with(&played_list(kind, user_id), id),
    };
    if let (Some(storage), Ok(json)) = (lasting(), serde_json::to_string(&saved)) {
        let _ = storage.set_item(kind.key(), &json);
    }
    kind.here().with(|here| *here.borrow_mut() = saved);
}

/// Whether this device has played video message `id` as `user_id`. Nobody
/// signed in, and a provisional id, have played nothing.
pub fn round_played(user_id: i64, id: i64) -> bool {
    is_played(Played::Round, user_id, id)
}

/// Video message `id` was played to its end on this device, as `user_id`:
/// its dot goes, here and in every tab of this browser that draws it next.
pub fn mark_round_played(user_id: i64, id: i64) {
    mark_played(Played::Round, user_id, id);
}

/// Whether this device has played voice message `id` as `user_id` — the
/// voice bubble's dot, by the video message's rules.
pub fn voice_played(user_id: i64, id: i64) -> bool {
    is_played(Played::Voice, user_id, id)
}

/// Voice message `id` started playing on this device, as `user_id`: its dot
/// goes.
pub fn mark_voice_played(user_id: i64, id: i64) {
    mark_played(Played::Voice, user_id, id);
}

/// The speed voice messages play at on this device — 1×, 1.5× or 2×, the
/// bubble's speed chip — kept in `localStorage` like the marks above, and
/// not a sign-out's to take: it is the DEVICE's preference, not anybody's
/// words. Anything unreadable is 1×.
const VOICE_SPEED_KEY: &str = "fc.voice.speed";

thread_local! {
    static VOICE_SPEED_HERE: std::cell::Cell<Option<f64>> = const { std::cell::Cell::new(None) };
}

/// The speeds the chip goes through, in order.
pub const VOICE_SPEEDS: [f64; 3] = [1.0, 1.5, 2.0];

/// What `stored` says the speed is: one of [`VOICE_SPEEDS`], or 1×.
pub fn voice_speed_of(stored: Option<&str>) -> f64 {
    stored
        .and_then(|text| text.trim().parse::<f64>().ok())
        .filter(|speed| VOICE_SPEEDS.contains(speed))
        .unwrap_or(1.0)
}

/// The speed after `speed`: 1× → 1.5× → 2× → 1×.
pub fn next_voice_speed(speed: f64) -> f64 {
    let at = VOICE_SPEEDS
        .iter()
        .position(|known| *known == speed)
        .unwrap_or(VOICE_SPEEDS.len() - 1);
    VOICE_SPEEDS[(at + 1) % VOICE_SPEEDS.len()]
}

pub fn voice_speed() -> f64 {
    if let Some(speed) = VOICE_SPEED_HERE.get() {
        return speed;
    }
    let stored = lasting().and_then(|storage| storage.get_item(VOICE_SPEED_KEY).ok()?);
    voice_speed_of(stored.as_deref())
}

pub fn set_voice_speed(speed: f64) {
    let speed = voice_speed_of(Some(&speed.to_string()));
    if let Some(storage) = lasting() {
        let _ = storage.set_item(VOICE_SPEED_KEY, &speed.to_string());
    }
    VOICE_SPEED_HERE.set(Some(speed));
}

pub fn token() -> Option<String> {
    storage()?
        .get_item(TOKEN_KEY)
        .ok()?
        .filter(|t| !t.is_empty())
}

pub fn set_token(token: &str) {
    if let Some(storage) = storage() {
        let _ = storage.set_item(TOKEN_KEY, token);
    }
}

const REACTION_RECENTS_KEY: &str = "fc.reaction.recents.";

/// Per-account, per-origin choices. Malformed or unavailable storage is empty.
pub fn reaction_recents(user_id: i64) -> Vec<String> {
    if user_id <= 0 {
        return Vec::new();
    }
    let saved = lasting()
        .and_then(|storage| {
            storage
                .get_item(&format!("{REACTION_RECENTS_KEY}{user_id}"))
                .ok()?
        })
        .and_then(|text| serde_json::from_str::<Vec<String>>(&text).ok())
        .unwrap_or_default();
    fc_text::emoji_search::recent_with(&saved, "")
}

/// A deliberate picker choice, including an optimistic choice before the API
/// answers. Opening/searching the picker and other members' reactions do not count.
pub fn remember_reaction(user_id: i64, emoji: &str) {
    if user_id <= 0 {
        return;
    }
    let recent = fc_text::emoji_search::recent_with(&reaction_recents(user_id), emoji);
    if let (Some(storage), Ok(json)) = (lasting(), serde_json::to_string(&recent)) {
        let _ = storage.set_item(&format!("{REACTION_RECENTS_KEY}{user_id}"), &json);
    }
}

const REACTION_USAGE_KEY: &str = "fc.reaction.usage.";

/// How often this account set each emoji, most recent first (#135, #152):
/// what the quick row adds to its six. Kept beside the recents and like
/// them; malformed or unavailable storage is empty.
fn reaction_usage(user_id: i64) -> Vec<fc_text::emoji_search::Usage> {
    if user_id <= 0 {
        return Vec::new();
    }
    let saved = lasting()
        .and_then(|storage| {
            storage
                .get_item(&format!("{REACTION_USAGE_KEY}{user_id}"))
                .ok()?
        })
        .and_then(|text| serde_json::from_str::<Vec<(String, u32)>>(&text).ok())
        .unwrap_or_default();
    fc_text::emoji_search::usage_with(&saved, "")
}

/// What the quick row adds for this account: the emoji used last, then the
/// three used most.
pub fn reaction_extras(user_id: i64) -> Vec<String> {
    fc_text::emoji_search::quick_extras(&reaction_usage(user_id))
}

/// One more reaction SET from the quick row or the full picker. Taking one
/// off, a chip and other members' reactions do not count; nor does one of
/// the six, which the rule drops, and then nothing is written.
pub fn count_reaction(user_id: i64, emoji: &str) {
    if user_id <= 0 {
        return;
    }
    let before = reaction_usage(user_id);
    let after = fc_text::emoji_search::usage_with(&before, emoji);
    if after == before {
        return;
    }
    if let (Some(storage), Ok(json)) = (lasting(), serde_json::to_string(&after)) {
        let _ = storage.set_item(&format!("{REACTION_USAGE_KEY}{user_id}"), &json);
    }
}

pub fn clear() {
    if let Some(storage) = storage() {
        let _ = storage.remove_item(TOKEN_KEY);
        let _ = storage.remove_item(OUTBOX_KEY);
        let _ = storage.remove_item(AWAITING_KEY);
    }
    // Sign-out takes personal sticker/reaction choices and played marks.
    // The board's seen-marks stay, as before.
    if let Some(storage) = lasting() {
        // Every family's, and the one list kept before several families.
        let keys: Vec<String> = (0..storage.length().unwrap_or(0))
            .filter_map(|index| storage.key(index).ok().flatten())
            .filter(|key| {
                key.starts_with(PACK_RECENTS_KEY)
                    || key.starts_with(REACTION_RECENTS_KEY)
                    || key.starts_with(REACTION_USAGE_KEY)
            })
            .collect();
        for key in keys {
            let _ = storage.remove_item(&key);
        }
        // And which video and voice messages this person has played (S5.2).
        let _ = storage.remove_item(ROUND_PLAYED_KEY);
        let _ = storage.remove_item(VOICE_PLAYED_KEY);
    }
    PLAYED_HERE.with(|here| *here.borrow_mut() = SavedPlayed::default());
    VOICE_PLAYED_HERE.with(|here| *here.borrow_mut() = SavedPlayed::default());
}

/// The account whose join request this tab was waiting on. A refusal is
/// never said by the server — the request just vanishes from `/me`
/// (docs/protocol.md, `GET /me`) — so only a client that REMEMBERS waiting
/// can tell "declined" from "never asked", and a reload must not forget it.
const AWAITING_KEY: &str = "fc.join.awaiting";

pub fn awaiting_join() -> Option<i64> {
    storage()?.get_item(AWAITING_KEY).ok()??.parse().ok()
}

pub fn set_awaiting_join(user_id: Option<i64>) {
    let Some(storage) = storage() else { return };
    match user_id {
        Some(user_id) => {
            let _ = storage.set_item(AWAITING_KEY, &user_id.to_string());
        }
        None => {
            let _ = storage.remove_item(AWAITING_KEY);
        }
    }
}

/// Keep the outbox for a reload. An empty one is not kept at all.
pub fn save_outbox(user_id: i64, rows: &[Outgoing]) {
    let Some(storage) = storage() else { return };
    if rows.is_empty() || user_id == 0 {
        let _ = storage.remove_item(OUTBOX_KEY);
        return;
    }
    let saved = SavedOutbox {
        user_id,
        rows: rows.to_vec(),
    };
    if let Ok(json) = serde_json::to_string(&saved) {
        let _ = storage.set_item(OUTBOX_KEY, &json);
    }
}

/// The outbox a reload left: whose, and the rows. Nothing when there is
/// none, or when what is there cannot be read — a row this version cannot
/// read is not one it can send.
pub fn outbox() -> Option<(i64, Vec<Outgoing>)> {
    let json = storage()?.get_item(OUTBOX_KEY).ok()??;
    let saved: SavedOutbox = serde_json::from_str(&json).ok()?;
    (saved.user_id != 0 && !saved.rows.is_empty()).then_some((saved.user_id, saved.rows))
}

/// The origin this page was served from — which IS the server
/// (docs/protocol.md, "A browser is a client too").
///
/// Empty when there is no window at all, which is only the case under a
/// test harness; every caller treats that as "relative", which is what a
/// browser does with a path anyway.
pub fn origin() -> String {
    window()
        .and_then(|window| window.location().origin().ok())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use wasm_bindgen_test::*;

    fn row(client_msg_id: &str) -> Outgoing {
        Outgoing {
            chat_id: 42,
            client_msg_id: client_msg_id.into(),
            body: format!("body of {client_msg_id}"),
            reply_to_message_id: Some(7),
            mentions: Vec::new(),
            poll: Some(vec!["Yes".into(), "No".into()]),
            items: Vec::new(),
            sticker: false,
            round: false,
            animation: false,
            attempts: 2,
            failed: None,
        }
    }

    /// THE STICKER RECENTS ARE THE DEVICE'S: the last sixteen, kept where a
    /// restart finds them and gone at sign-out — the same on every client.
    /// They were once in `sessionStorage`, where closing the browser
    /// forgot them and a second tab never had them. So: they are written
    /// to `localStorage` and nothing of them to `sessionStorage`, they are
    /// still there when everything the TAB held is gone (which is what a
    /// restart is), they are one account's, there are never more than
    /// sixteen, and a sign-out takes them.
    #[wasm_bindgen_test]
    fn the_sticker_recents_are_kept_for_the_device_and_go_at_sign_out() {
        let tab = storage().expect("session storage in the test browser");
        let local = lasting().expect("local storage in the test browser");
        let key = pack_recents_key(3);
        let _ = local.remove_item(PACK_RECENTS_KEY);
        let _ = local.remove_item(&pack_recents_key(4));
        let was = local.get_item(&key).expect("reads");
        let _ = local.remove_item(&key);
        // What other tests of this page had in the tab, to put back.
        let (token, outbox, awaiting) = (
            tab.get_item(TOKEN_KEY).expect("reads"),
            tab.get_item(OUTBOX_KEY).expect("reads"),
            tab.get_item(AWAITING_KEY).expect("reads"),
        );
        let tab_keys = || -> Vec<String> {
            (0..tab.length().expect("a length"))
                .filter_map(|index| tab.key(index).expect("a key"))
                .filter(|key| key.starts_with("fc.pack"))
                .collect()
        };

        assert!(pack_recents(9101, 3, false).is_empty());
        assert_eq!(use_pack_item(9101, 3, false, 5), vec![5]);
        assert_eq!(use_pack_item(9101, 3, false, 8), vec![8, 5]);
        assert_eq!(
            use_pack_item(9101, 3, false, 5),
            vec![5, 8],
            "once, and first"
        );
        assert!(
            local.get_item(&key).expect("reads").is_some(),
            "kept by the device"
        );
        assert_eq!(tab_keys(), Vec::<String>::new(), "and not by the tab");

        // A RESTART: everything the tab held is gone — the token with it —
        // and the recents are read back as they were.
        let held: Vec<String> = (0..tab.length().expect("a length"))
            .filter_map(|index| tab.key(index).expect("a key"))
            .filter(|key| key.starts_with("fc."))
            .collect();
        for key in held {
            tab.remove_item(&key).expect("removes");
        }
        assert!(super::token().is_none(), "the tab's session is over");
        assert_eq!(
            pack_recents(9101, 3, false),
            vec![5, 8],
            "a restart keeps them"
        );
        assert!(
            pack_recents(9102, 3, false).is_empty(),
            "another account has none"
        );

        // The last sixteen, and no more — also of a list somebody else
        // wrote longer.
        for id in 100..130 {
            use_pack_item(9101, 3, false, id);
        }
        let kept = pack_recents(9101, 3, false);
        assert_eq!(kept.len(), fc_text::pack::RECENTS_MAX);
        assert_eq!(kept[0], 129, "newest first");
        assert_eq!(kept[15], 114, "the seventeenth went");
        let long: Vec<i64> = (1..=40).collect();
        local
            .set_item(
                &key,
                &serde_json::to_string(&SavedRecents {
                    user_id: 9101,
                    ids: long,
                })
                .expect("writes"),
            )
            .expect("writes");
        assert_eq!(
            pack_recents(9101, 3, false).len(),
            fc_text::pack::RECENTS_MAX
        );

        // Another account on the same device starts its own, and the first
        // one's are not handed to it.
        assert_eq!(use_pack_item(9102, 3, false, 3), vec![3]);
        assert!(pack_recents(9101, 3, false).is_empty());

        local.set_item(&key, "{not a list").expect("writes");
        assert!(pack_recents(9102, 3, false).is_empty());

        // Nobody signed in keeps nothing — but the panel still gets its
        // order for this tab.
        let _ = local.remove_item(&key);
        assert_eq!(use_pack_item(0, 3, false, 3), vec![3]);
        assert!(local.get_item(&key).expect("reads").is_none());

        // A pack is a family's, and so are its recents: another family's
        // list is its own — and the HOME family's falls back to the one
        // list kept before several families, which was that family's.
        assert_eq!(use_pack_item(9101, 3, false, 5), vec![5]);
        assert_eq!(use_pack_item(9101, 4, false, 7), vec![7]);
        assert_eq!(pack_recents(9101, 3, false), vec![5], "untouched");
        local
            .set_item(
                PACK_RECENTS_KEY,
                &serde_json::to_string(&SavedRecents {
                    user_id: 9101,
                    ids: vec![41, 42],
                })
                .expect("writes"),
            )
            .expect("writes");
        assert_eq!(
            pack_recents(9101, 9, true),
            vec![41, 42],
            "the home family's"
        );
        assert!(pack_recents(9101, 9, false).is_empty(), "nobody else's");

        // SIGNING OUT takes them with the token — every family's, and the
        // old list.
        use_pack_item(9101, 3, false, 5);
        clear();
        assert!(pack_recents(9101, 3, false).is_empty(), "gone at sign-out");
        assert!(local.get_item(&key).expect("reads").is_none());
        assert!(local
            .get_item(&pack_recents_key(4))
            .expect("reads")
            .is_none());
        assert!(local.get_item(PACK_RECENTS_KEY).expect("reads").is_none());

        for (key, value) in [
            (TOKEN_KEY, token),
            (OUTBOX_KEY, outbox),
            (AWAITING_KEY, awaiting),
        ] {
            if let Some(value) = value {
                let _ = tab.set_item(key, &value);
            }
        }
        if let Some(value) = was {
            let _ = local.set_item(&key, &value);
        }
    }

    /// THE UNPLAYED DOT IS THE DEVICE'S (the plan for #79, S5.2): played
    /// videos are kept per account in `localStorage`, newest first, for the
    /// newest five thousand — a video older than all of a full list stays
    /// played rather than growing its dot back — and a sign-out takes them.
    /// Nobody signed in and a provisional id have played nothing.
    #[wasm_bindgen_test]
    fn played_video_messages_are_the_devices_and_go_at_sign_out() {
        let local = lasting().expect("local storage in the test browser");
        let was = local.get_item(ROUND_PLAYED_KEY).expect("reads");
        clear_played_for_test(&local);

        assert!(!round_played(9201, 91));
        mark_round_played(9201, 91);
        assert!(round_played(9201, 91), "played");
        assert!(!round_played(9201, 92), "only that one");
        assert!(
            !round_played(9202, 91),
            "another account has played nothing"
        );
        assert!(
            local.get_item(ROUND_PLAYED_KEY).expect("reads").is_some(),
            "kept by the device"
        );
        // A restart: the tab's memory is gone, and storage still has it.
        PLAYED_HERE.with(|here| *here.borrow_mut() = SavedPlayed::default());
        assert!(round_played(9201, 91), "a restart keeps it");

        mark_round_played(0, 93);
        assert!(!round_played(0, 93), "nobody signed in plays nothing");
        mark_round_played(9201, -4);
        assert!(!round_played(9201, -4), "nor does an outbox id");

        // The newest five thousand, and no more.
        let full: Vec<i64> = (1_001..=6_000).rev().collect();
        assert_eq!(played_with(&full, 6_001).len(), ROUND_PLAYED_MAX);
        assert_eq!(played_with(&full, 6_001)[0], 6_001, "newest first");
        assert!(
            !played_with(&full, 6_001).contains(&1_001),
            "the oldest went"
        );
        assert_eq!(played_with(&[5, 9, 5], 7), vec![9, 7, 5], "once each");
        assert!(
            played_in(&full, 900),
            "older than a full list: forgotten, not new"
        );
        assert!(
            !played_in(&full[1..], 900),
            "a list with room forgets nothing"
        );
        assert!(!played_in(&full, 7_000));

        mark_round_played(9201, 94);
        clear();
        assert!(!round_played(9201, 91), "gone at sign-out");
        assert!(!round_played(9201, 94), "from memory too");
        assert!(local.get_item(ROUND_PLAYED_KEY).expect("reads").is_none());

        // A storage that cannot be read still remembers for the tab.
        local
            .set_item(ROUND_PLAYED_KEY, "{not a list")
            .expect("writes");
        assert!(!round_played(9201, 95));
        PLAYED_HERE.with(|here| {
            *here.borrow_mut() = SavedPlayed {
                user_id: 9201,
                ids: vec![95],
            }
        });
        assert!(round_played(9201, 95), "the tab's memory");

        clear_played_for_test(&local);
        if let Some(value) = was {
            let _ = local.set_item(ROUND_PLAYED_KEY, &value);
        }
    }

    fn clear_played_for_test(local: &web_sys::Storage) {
        let _ = local.remove_item(ROUND_PLAYED_KEY);
        PLAYED_HERE.with(|here| *here.borrow_mut() = SavedPlayed::default());
    }

    /// A VOICE MESSAGE'S DOT is kept as a video message's is — the device's,
    /// per account, gone at sign-out — and in a list of its own: playing a
    /// voice message never takes the dot off a video message with the same
    /// id, nor the other way round.
    #[wasm_bindgen_test]
    fn played_voice_messages_are_the_devices_and_apart_from_the_videos() {
        let local = lasting().expect("local storage in the test browser");
        let (was_voice, was_round) = (
            local.get_item(VOICE_PLAYED_KEY).expect("reads"),
            local.get_item(ROUND_PLAYED_KEY).expect("reads"),
        );
        clear();
        assert!(!voice_played(9301, 71));
        mark_voice_played(9301, 71);
        assert!(voice_played(9301, 71), "played");
        assert!(!round_played(9301, 71), "a video's dot is its own");
        assert!(!voice_played(9302, 71), "another account's is its own");
        mark_round_played(9301, 72);
        assert!(!voice_played(9301, 72));
        VOICE_PLAYED_HERE.with(|here| *here.borrow_mut() = SavedPlayed::default());
        assert!(voice_played(9301, 71), "a restart keeps it");
        mark_voice_played(0, 73);
        assert!(!voice_played(0, 73), "nobody signed in plays nothing");
        mark_voice_played(9301, -2);
        assert!(!voice_played(9301, -2), "nor does an outbox id");
        clear();
        assert!(!voice_played(9301, 71), "gone at sign-out");
        assert!(local.get_item(VOICE_PLAYED_KEY).expect("reads").is_none());
        for (key, value) in [(VOICE_PLAYED_KEY, was_voice), (ROUND_PLAYED_KEY, was_round)] {
            if let Some(value) = value {
                let _ = local.set_item(key, &value);
            }
        }
    }

    /// THE SPEED CHIP goes 1× → 1.5× → 2× → 1×, is remembered by the device
    /// across a reload and a sign-out, and anything unreadable is 1×.
    #[wasm_bindgen_test]
    fn the_voice_speed_is_the_devices_and_goes_round_three_steps() {
        assert_eq!(next_voice_speed(1.0), 1.5);
        assert_eq!(next_voice_speed(1.5), 2.0);
        assert_eq!(next_voice_speed(2.0), 1.0);
        assert_eq!(next_voice_speed(3.0), 1.0, "an unknown speed starts again");
        assert_eq!(voice_speed_of(None), 1.0);
        assert_eq!(voice_speed_of(Some("1.5")), 1.5);
        assert_eq!(voice_speed_of(Some("2")), 2.0);
        for wrong in ["", "fast", "0.5", "NaN", "3"] {
            assert_eq!(voice_speed_of(Some(wrong)), 1.0, "{wrong:?}");
        }
        let local = lasting().expect("local storage in the test browser");
        let was = local.get_item(VOICE_SPEED_KEY).expect("reads");
        set_voice_speed(1.5);
        assert_eq!(voice_speed(), 1.5);
        VOICE_SPEED_HERE.set(None);
        assert_eq!(voice_speed(), 1.5, "a reload keeps it");
        clear();
        VOICE_SPEED_HERE.set(None);
        assert_eq!(voice_speed(), 1.5, "a sign-out does not take it");
        set_voice_speed(1.0);
        match was {
            Some(value) => {
                let _ = local.set_item(VOICE_SPEED_KEY, &value);
            }
            None => {
                let _ = local.remove_item(VOICE_SPEED_KEY);
            }
        }
        VOICE_SPEED_HERE.set(None);
    }

    /// STORAGE CAN THROW, and every access to the recents is guarded: a
    /// browser whose `localStorage` refuses to be read, written or removed
    /// from keeps nothing, says nothing, and the panel still gets its order
    /// for as long as the tab is open. Made to throw here the way a blocked
    /// one does — from the methods themselves.
    #[wasm_bindgen_test]
    fn the_sticker_recents_survive_a_storage_that_throws() {
        use js_sys::{Function, Reflect};
        use wasm_bindgen::JsValue;
        let local = lasting().expect("local storage in the test browser");
        let _ = local.remove_item(&pack_recents_key(3));
        assert_eq!(use_pack_item(9103, 3, false, 4), vec![4]);

        let prototype = Reflect::get(
            &Reflect::get(&window().expect("a window"), &JsValue::from_str("Storage"))
                .expect("Storage"),
            &JsValue::from_str("prototype"),
        )
        .expect("its prototype");
        let throws = Function::new_no_args("throw new DOMException('blocked', 'SecurityError')");
        let methods = ["getItem", "setItem", "removeItem"];
        let originals: Vec<JsValue> = methods
            .iter()
            .map(|name| Reflect::get(&prototype, &JsValue::from_str(name)).expect("a method"))
            .collect();
        for name in methods {
            Reflect::set(&prototype, &JsValue::from_str(name), &throws).expect("replaced");
        }
        let (read, used, again) = (
            pack_recents(9103, 3, false),
            use_pack_item(9103, 3, false, 6),
            use_pack_item(9103, 3, false, 7),
        );
        clear();
        for (name, original) in methods.iter().zip(&originals) {
            Reflect::set(&prototype, &JsValue::from_str(name), original).expect("put back");
        }

        assert!(read.is_empty(), "unreadable reads as nothing");
        assert_eq!(used, vec![6], "and the send still gets its order");
        assert_eq!(again, vec![7]);
        assert_eq!(
            pack_recents(9103, 3, false),
            vec![4],
            "nothing was written, and nothing removed, while it threw"
        );
        let _ = local.remove_item(&pack_recents_key(3));
    }

    /// The marks outlive a sign-out (that is what they are for), belong to
    /// one account AND one family's board, only ever rise, and read as zero
    /// where there are none or where what is there cannot be read. The home
    /// family's falls back to the marks kept before several families.
    #[wasm_bindgen_test]
    fn the_board_marks_outlive_the_tab_per_account_and_family_and_only_rise() {
        use fc_text::board::Marks;
        let local = lasting().expect("local storage in the test browser");
        let wipe = || {
            for id in [9001, 9002] {
                let _ = local.remove_item(&legacy_board_marks_key(id));
                for family in [3, 4] {
                    let _ = local.remove_item(&board_marks_key(id, family));
                }
            }
        };
        wipe();
        assert_eq!(board_marks(9001, 3, false), Marks::default());
        let high = Marks {
            note_id: 12,
            content_seq: 90,
        };
        save_board_marks(9001, 3, high);
        assert_eq!(board_marks(9001, 3, false), high);
        save_board_marks(
            9001,
            3,
            Marks {
                note_id: 20,
                content_seq: 40,
            },
        );
        assert_eq!(
            board_marks(9001, 3, false),
            Marks {
                note_id: 20,
                content_seq: 90
            },
            "each only rises"
        );
        assert_eq!(
            board_marks(9002, 3, false),
            Marks::default(),
            "another account has its own"
        );
        assert_eq!(
            board_marks(9001, 4, false),
            Marks::default(),
            "another family's board has its own"
        );
        // Kept before several families, under the account alone: the home
        // family's — and nobody else's.
        let _ = local.set_item(
            &legacy_board_marks_key(9002),
            r#"{"note_id": 5, "content_seq": 50}"#,
        );
        assert_eq!(
            board_marks(9002, 4, true).content_seq,
            50,
            "the home family's"
        );
        assert_eq!(board_marks(9002, 3, false), Marks::default());
        save_board_marks(9002, 4, high);
        assert_eq!(board_marks(9002, 4, true), high, "its own, once it has any");
        clear();
        assert_eq!(
            board_marks(9001, 3, false).content_seq,
            90,
            "a sign-out keeps them"
        );
        let _ = local.set_item(&board_marks_key(9002, 3), "not json");
        assert_eq!(board_marks(9002, 3, false), Marks::default());
        save_board_marks(0, 3, high);
        assert_eq!(
            board_marks(0, 3, false),
            Marks::default(),
            "nobody's marks are not kept"
        );
        wipe();
    }

    /// The family on screen is kept per account on the device — a number
    /// and nothing else — and outlives a sign-out like the marks.
    #[wasm_bindgen_test]
    fn the_family_shown_is_kept_per_account() {
        set_shown_family(9001, None);
        set_shown_family(9002, None);
        assert_eq!(shown_family(9001), None);
        set_shown_family(9001, Some(4));
        assert_eq!(shown_family(9001), Some(4));
        assert_eq!(shown_family(9002), None, "another account's is its own");
        clear();
        assert_eq!(shown_family(9001), Some(4), "a sign-out keeps it");
        set_shown_family(0, Some(3));
        assert_eq!(shown_family(0), None, "nobody's is not kept");
        set_shown_family(9001, None);
        assert_eq!(shown_family(9001), None);
    }

    /// What a reload finds is what was there — whose, and every row whole —
    /// and an empty outbox, or a sign-out, leaves nothing behind.
    #[wasm_bindgen_test]
    fn the_outbox_survives_a_reload_and_not_a_sign_out() {
        clear();
        save_outbox(7, &[row("a"), row("b")]);
        assert_eq!(outbox(), Some((7, vec![row("a"), row("b")])));

        save_outbox(7, &[]);
        assert_eq!(outbox(), None, "an empty outbox is not kept");
        assert_eq!(
            storage().and_then(|storage| storage.get_item(OUTBOX_KEY).ok().flatten()),
            None,
            "not even as an empty list"
        );

        save_outbox(0, &[row("a")]);
        assert_eq!(outbox(), None, "nobody's outbox is not kept");

        set_token("t");
        save_outbox(7, &[row("a")]);
        clear();
        assert_eq!(outbox(), None, "signing out forgets it");
        assert_eq!(token(), None);
    }
}
