//! Family Connect in a browser.
//!
//! A web client of the protocol in docs/protocol.md — see "A browser is a
//! client too" for what a browser does differently: it is served from the
//! same origin as the API, registers no device and takes no push, keeps its
//! session token in `sessionStorage` so closing the tab is a sign-out, and
//! SENDS over REST while only listening on the socket.
//!
//! It is being brought to the macOS app's feature set phase by phase: the
//! conversation itself (formatting, links and large emoji, replies with
//! their quotes, threads, reactions, mentions, the assistant with its
//! streamed answers and pictures, polls, edits, seen ticks, the unread
//! divider, reports and blocks, over an outbox that survives a bad
//! network); attachments; stickers and the family's pack of them; the
//! family board; and the account — signing up, the family gate for an
//! account in none, settings, the owner's family pane and everybody's
//! profile pictures. What is not built yet is not stubbed either, because
//! a stub is a claim that something works.

mod actions;
mod api;
mod awake;
mod board;
mod calls;
mod encode;
mod live;
mod location;
mod media;
mod model;
mod notify;
mod now_playing;
mod outbox;
mod pack;
mod prep;
mod recorder;
mod round_video;
mod saving;
mod session;
mod socket;
mod staged;
mod store;
mod sync;
mod time;
mod timeline;
mod views;
mod webcodecs;

#[cfg(test)]
mod fake_server;
#[cfg(test)]
mod layout_tests;
#[cfg(test)]
mod recording_tests;
#[cfg(test)]
mod round_record_tests;
#[cfg(test)]
mod round_tests;
#[cfg(test)]
mod voice_design_tests;
#[cfg(test)]
mod voice_tests;

use fc_text::i18n::{t, t1, tn};
use std::collections::HashMap;
use std::rc::Rc;

use wasm_bindgen::closure::Closure;
use wasm_bindgen::JsCast;
use wasm_bindgen_futures::spawn_local;
use yew::prelude::*;

use actions::{Action, Actions};
use calls::Calls;
use live::{AppState, Live, Panel};
use media::MediaLoader;
use store::ThreadView;
use sync::{network_back, page_visible, report_read, start_session, Channels, Shared};
use views::board::BoardPane;
use views::call::CallPanel;
use views::chat_list::ChatList;
use views::chat_list::{Families, FamilyRow};
use views::conversation::Conversation;
use views::dialog::Confirm;
use views::family::FamilyPane;
use views::gate::{AnotherFamilyPane, FamilyGate, PendingApproval};
use views::login::Login;
use views::open_polls::OpenPollsPanel;
use views::quiet::{LiveRegion, QuietRoot};
use views::settings::SettingsPane;
use views::stickers::StickerView;
use views::thread_panel::ThreadPanel;
use views::viewer::Viewer;

#[function_component(App)]
fn app() -> Html {
    let redraw = use_force_update();
    let live = (*use_memo((), move |_| {
        let mut state = AppState {
            token: session::token(),
            ..AppState::default()
        };
        // A reload in the middle of sending: the rows go back in the outbox,
        // bubbles and all, and the sender takes them from there.
        if state.token.is_some() {
            if let Some((user_id, rows)) = session::outbox() {
                state.store.my_user_id = user_id;
                state.store.restore_outbox(rows);
            }
        }
        Live::new(state, Rc::new(move || redraw.force_update()))
    }))
    .clone();
    let channels: Shared<Option<Channels>> = use_mut_ref(|| None);
    // Signing out from the bar or Settings asks first (ios MacSettingsView
    // "Log Out?"): one stray click would otherwise end the session, and
    // with it anything this tab had not sent yet.
    let confirming_sign_out = use_state(|| false);
    let last_typing = use_mut_ref(HashMap::<i64, f64>::new);
    let media = {
        let live = live.clone();
        (*use_memo((), move |_| MediaLoader::new(live))).clone()
    };
    // The call this tab could be on: one peer connection, the ringing, and
    // the four frames that carry it (calls.rs). Held for the app's life,
    // empty between calls.
    let calls = {
        let live = live.clone();
        (*use_memo((), move |_| Calls::new(live, calls::Wire::new()))).clone()
    };

    // Signing out, from anywhere: a 401 and the button do the same thing.
    // Made once: everything it holds is held for the app's life.
    let sign_out = {
        let live = live.clone();
        let media = media.clone();
        let calls = calls.clone();
        use_callback((), move |revoke: bool, _| {
            // A call does not outlive the session it was placed in, and the
            // other side is owed the reason rather than a silence.
            calls.end();
            calls.teardown();
            if revoke {
                if let Some(held) = live.read(|state| state.token.clone()) {
                    spawn_local(async move { api::logout(&held).await });
                }
            }
            session::clear();
            media.clear();
            live.end_session();
        })
    };

    let on_signed_in = {
        let live = live.clone();
        Callback::from(move |fresh: String| {
            session::set_token(&fresh);
            live.now(|state| state.token = Some(fresh));
        })
    };

    // Everything a session runs for as long as it is the session. Re-run
    // when the token changes, which is exactly sign-in and sign-out; the
    // teardown closes the channels, which stops every task at once.
    let token = live.read(|state| state.token.clone());
    {
        let live = live.clone();
        let channels = channels.clone();
        let sign_out = sign_out.clone();
        let confirming = confirming_sign_out.clone();
        let calls = calls.clone();
        use_effect_with(token.clone(), move |held| {
            // A question asked of the last session is not this one's.
            confirming.set(false);
            if let Some(held) = held.clone() {
                start_session(&live, held, &channels, &sign_out, &calls);
            }
            move || {
                if let Some(open) = channels.borrow_mut().take() {
                    open.close();
                }
            }
        });
    }

    // The outbox, kept for a reload whenever it changes.
    {
        let (user_id, outbox) =
            live.read(|state| (state.store.my_user_id, state.store.outbox.clone()));
        let signed_in = token_is_set(&live);
        use_effect_with((user_id, outbox), move |(user_id, outbox)| {
            if signed_in {
                session::save_outbox(*user_id, outbox);
            }
        });
    }

    // Closing the tab with something still unsent loses it — the session,
    // and its outbox, go with the tab — so the browser asks first. A reload
    // asks too (a page cannot tell the two apart): it keeps the outbox's
    // rows and nothing else — not what is staged, not a voice message that
    // was not sent, not one being recorded (the plan for #79, S2.8). A
    // phone's browser may close a tab without asking at all, and loses them
    // then.
    {
        let live = live.clone();
        use_effect_with((), move |_| ask_before_leaving(live));
    }

    // The call goes with the tab — but only once the tab is really going.
    // `pagehide` is that moment; `beforeunload` is a QUESTION, and a person
    // who answers it with "stay" would otherwise be left holding a call the
    // far side has been told is over.
    {
        let calls = calls.clone();
        use_effect_with((), move |_| {
            let leaving = Closure::<dyn Fn()>::new(move || calls.hang_up_on_unload());
            let window = web_sys::window().expect("a window");
            let _ = window
                .add_event_listener_with_callback("pagehide", leaving.as_ref().unchecked_ref());
            move || {
                let _ = window.remove_event_listener_with_callback(
                    "pagehide",
                    leaving.as_ref().unchecked_ref(),
                );
            }
        });
    }

    // A network that comes back and a tab that comes back are both the
    // moment to send what is stuck and to dial now. A tab that comes back —
    // or a window brought to the front — is also somebody looking at the
    // open chat again, which reads it.
    {
        let live = live.clone();
        let channels = channels.clone();
        use_effect_with((), move |_| {
            let back = {
                let live = live.clone();
                let channels = channels.clone();
                Closure::<dyn Fn()>::new(move || network_back(&live, &channels))
            };
            let shown = Closure::<dyn Fn()>::new(move || {
                if !page_visible() {
                    return;
                }
                network_back(&live, &channels);
                let (session, token) = live.read(|state| (state.session, state.token.clone()));
                // A board left open is shown again, to whoever came back.
                if token.is_some() {
                    sync::mark_board_shown(&live, session);
                }
                if let Some(token) = token {
                    let live = live.clone();
                    spawn_local(async move { report_read(&live, session, &token).await });
                }
            });
            let window = web_sys::window().expect("a window");
            let document = window.document().expect("a document");
            let _ =
                window.add_event_listener_with_callback("online", back.as_ref().unchecked_ref());
            let _ = document.add_event_listener_with_callback(
                "visibilitychange",
                shown.as_ref().unchecked_ref(),
            );
            let _ =
                window.add_event_listener_with_callback("focus", shown.as_ref().unchecked_ref());
            move || {
                let _ = window
                    .remove_event_listener_with_callback("online", back.as_ref().unchecked_ref());
                let _ = document.remove_event_listener_with_callback(
                    "visibilitychange",
                    shown.as_ref().unchecked_ref(),
                );
                let _ = window
                    .remove_event_listener_with_callback("focus", shown.as_ref().unchecked_ref());
            }
        });
    }

    // Another tab of this browser showed the board: its marks are this
    // tab's too, so the badge here comes down without waiting to reconnect.
    {
        let live = live.clone();
        use_effect_with((), move |_| {
            let heard = Closure::<dyn Fn(web_sys::StorageEvent)>::new(
                move |event: web_sys::StorageEvent| {
                    let (me, family) = live
                        .read(|state| (state.store.my_user_id, state.store.current_family_id()));
                    let Some(family_id) = family.filter(|_| me != 0) else {
                        return;
                    };
                    if event.key() == Some(session::board_marks_key(me, family_id)) {
                        let kept = session::board_marks(me, family_id, false);
                        live.now(|state| {
                            if let Some(board) = state.store.board_mut(family_id) {
                                board.take_marks(me, kept);
                            }
                        });
                    }
                },
            );
            let window = web_sys::window().expect("a window");
            let _ =
                window.add_event_listener_with_callback("storage", heard.as_ref().unchecked_ref());
            move || {
                let _ = window
                    .remove_event_listener_with_callback("storage", heard.as_ref().unchecked_ref());
            }
        });
    }

    // THE PAGE'S TITLE, from one place. A tab is what a browser has
    // instead of an icon to badge: it carries the unread count — derived
    // from the store, as a running app derives its badge — and gives way to
    // a call that is ringing, which is the one thing more urgent than a
    // number (docs/protocol.md, "A browser is a client too").
    {
        let unread = live.read(|state| state.store.unread_total());
        let ringing = live.read(|state| {
            state
                .call
                .as_ref()
                .filter(|call| call.stage == calls::Stage::Incoming)
                .map(|call| {
                    state
                        .store
                        .names
                        .get(&call.peer_user_id)
                        .cloned()
                        .unwrap_or_else(|| t("Someone").to_string())
                })
        });
        use_effect_with((unread, ringing), move |(unread, ringing)| {
            let Some(document) = web_sys::window().and_then(|window| window.document()) else {
                return;
            };
            document.set_title(&match ringing {
                // The apps' own words, with the glyph a tab strip needs to
                // say it at four characters wide.
                Some(name) => format!("☎ {}", t1("%@ is calling", name)),
                None => fc_text::notify::page_title(BRAND, *unread),
            });
        });
    }

    // ONE callback for the app's life — everything `Actions` holds is held
    // for it. Made afresh on every draw, it was a new prop for every pane
    // and every bubble on every draw of the app, which is after every
    // change to the state: nothing below could ever be left as it was.
    let on_action = {
        let live = live.clone();
        let channels = channels.clone();
        let sign_out = sign_out.clone();
        let media = media.clone();
        let calls = calls.clone();
        (*use_memo((), move |_| {
            Actions {
                live,
                channels,
                sign_out,
                last_typing,
                media,
                calls,
            }
            .callback()
        }))
        .clone()
    };

    // The board, while it is the pane in front: shown whenever what it
    // shows changes — a note arriving, a note rewritten; never a drag, which
    // changes neither mark — and as it opens (MacBoardView marks what the
    // window shows, not only where it was opened).
    {
        let board_open = live.read(|state| state.board_open);
        let marks = live.read(|state| state.store.board.marks_if_shown());
        let on_action = on_action.clone();
        use_effect_with((board_open, marks), move |(open, _)| {
            if *open {
                on_action.emit(Action::BoardShown);
            }
        });
    }

    if token.is_none() {
        return html! { <Login on_signed_in={on_signed_in} /> };
    }

    let now = sync::wall_ms();
    // To the minute, for what reads the clock by the day (the day pills):
    // a day starts on a minute, and a prop that changes on every draw is a
    // pane drawn again on every draw.
    let now_minute = (now / 60_000.0).floor() as i64;
    // The state is LOOKED AT for this draw, not copied: everything below
    // only reads it, and nothing here changes it — a change goes through
    // `Live`, from a callback or a task, never from a draw. A copy took
    // every chat's every message, the board, the outbox… on every draw.
    let state = live.borrow();
    let store = &state.store;
    let sign_out_click = {
        let confirming = confirming_sign_out.clone();
        Callback::from(move |_: MouseEvent| confirming.set(true))
    };

    // An account in no family: the gate — or, with a request waiting on an
    // owner, the waiting room. Until `/me` has answered nobody knows which,
    // and the shell below says it is connecting.
    if let Some(account) = store
        .account
        .clone()
        .filter(|account| account.family.is_none())
    {
        let on_sign_out = {
            let sign_out = sign_out.clone();
            Callback::from(move |_: ()| sign_out.emit(true))
        };
        return if account.pending_join_request.is_some() {
            html! { <PendingApproval on_action={on_action.clone()} {on_sign_out} /> }
        } else {
            html! {
                <FamilyGate
                    {account}
                    declined={store.join_declined}
                    answering={store.answering.clone()}
                    notice={state.notice.clone()}
                    failure={state.failure.clone()}
                    on_action={on_action.clone()}
                    {on_sign_out}
                />
            }
        };
    }
    let dismiss = on_action.reform(|_: MouseEvent| Action::DismissNotice);
    let open_item = state
        .open_chat
        .and_then(|chat_id| store.item(chat_id).cloned());
    let assistant_user_id = store.assistant.as_ref().map(|assistant| assistant.user_id);

    let side_panel = if let Some(view) = &store.thread_view {
        let ThreadView {
            chat_id, root_id, ..
        } = *view;
        let item = store.item(chat_id);
        html! {
            <ThreadPanel
                {chat_id}
                {root_id}
                messages={view.thread.messages.clone()}
                draft={store.thread_drafts.get(&(chat_id, root_id)).cloned().unwrap_or_default()}
                my_user_id={store.my_user_id}
                chat_kind={item.map(|item| AttrValue::from(item.chat.kind.clone())).unwrap_or_default()}
                names={store.names.clone()}
                members={store.members.clone()}
                chat_members={item.map(|item| item.chat.members_of(&store.members)).unwrap_or_default()}
                assistant={store.assistant.clone()}
                blocked={store.blocked.clone()}
                revealed={store.revealed.clone()}
                revealed_quotes={store.revealed_quotes.clone()}
                failed={store.failed_sends(chat_id)}
                ai_failed={store.ai_failed.clone()}
                family={store.family.clone()}
                stickers={(store.pack.is_offered() && store.family.is_some()).then(|| store.pack.panel())}
                agreed_to_assistant={store.assistant_consent_at().is_some()}
                transcripts={store.transcripts.clone()}
                on_action={on_action.clone()}
            />
        }
    } else if let Some(open) = &store.open_polls {
        // A group's polls count the group (docs/protocol.md, "Groups").
        let counted = store
            .item(open.chat_id)
            .map(|item| item.chat.members_of(&store.members))
            .unwrap_or_else(|| store.members.clone());
        html! {
            <OpenPollsPanel
                messages={open.messages.clone()}
                my_user_id={store.my_user_id}
                names={store.names.clone()}
                blocked={store.blocked.clone()}
                revealed={store.revealed.clone()}
                chat_kind={store.item(open.chat_id).map(|item| AttrValue::from(item.chat.kind.clone())).unwrap_or_default()}
                member_count={counted.len()}
                member_ids={counted.iter().map(|member| member.id).collect::<std::collections::HashSet<i64>>()}
                {assistant_user_id}
                on_action={on_action.clone()}
            />
        }
    } else {
        Html::default()
    };

    // Board media is outside this chat-message copy action; its viewer keeps Save/Share only.
    let viewer = state.viewing.clone().map(|viewing| {
        html! {
            <Viewer
                items={viewing.items}
                index={viewing.index}
                sent_at={viewing.sent_at}
                copy_images={!state.board_open}
                on_step={on_action.reform(Action::StepViewer)}
                on_notice={on_action.reform(Action::Fail)}
                on_close={on_action.reform(|_: ()| Action::CloseViewer)}
            />
        }
    });

    // The way onto the board, with what is new on it since this browser
    // last showed it (docs/protocol.md, "Board") — for a member of a family,
    // which is the only kind of account that has one.
    let board_button = store.family.is_some().then(|| {
        let unread = store.board.unread();
        let open = on_action.reform(|_: MouseEvent| Action::OpenBoard);
        let label = match unread {
            0 => t("Board").to_string(),
            count => tn("Board, %lld new notes", count as i64),
        };
        html! {
            <button
                class={classes!("board-button", state.board_open.then_some("is-active"))}
                aria-pressed={if state.board_open { "true" } else { "false" }}
                aria-label={label}
                onclick={open}
            >
                { t("Board") }
                if unread > 0 {
                    <span class="badge" aria-hidden="true">{ unread }</span>
                }
            </button>
        }
    });

    // The family and the settings, for an account in one — each a pane in
    // the chat's place, as the board is.
    let panel_button = |panel: Panel, label: &'static str| {
        let open = state.panel == Some(panel);
        let toggle = on_action.reform(move |_: MouseEvent| {
            if open {
                Action::ClosePanel
            } else {
                Action::OpenPanel(panel)
            }
        });
        html! {
            <button
                class={classes!("board-button", open.then_some("is-active"))}
                aria-pressed={if open { "true" } else { "false" }}
                onclick={toggle}
            >{ label }</button>
        }
    };
    let family_button = store
        .family
        .is_some()
        .then(|| panel_button(Panel::Family, t("Family")));
    let settings_button = store
        .account
        .is_some()
        .then(|| panel_button(Panel::Settings, t("Settings")));
    let close_panel = on_action.reform(|_: ()| Action::ClosePanel);
    let families = families_of(store);
    let panel = match (state.panel, store.account.clone(), store.family.clone()) {
        (Some(Panel::Settings), Some(account), family) => Some(html! {
            <SettingsPane
                {account}
                {family}
                several={store.families.len() > 1}
                new_family={families.new_family}
                join_another={families.join_another}
                assistant={store.assistant.clone()}
                roster_changes={store.roster_changes}
                on_action={on_action.clone()}
                on_close={close_panel.clone()}
                on_sign_out={{
                    let confirming = confirming_sign_out.clone();
                    Callback::from(move |_: ()| confirming.set(true))
                }}
            />
        }),
        (Some(Panel::Family), Some(account), Some(family)) => Some(html! {
            <FamilyPane
                {account}
                {family}
                members={store.members.clone()}
                assistant={store.assistant.clone()}
                blocked={store.blocked.clone()}
                join_requests={store.join_requests.clone()}
                reports={store.reports.clone()}
                support_contact={store.support_contact.clone()}
                pack={store.pack.limits.map(|limits| (store.pack.listed(), limits))}
                pack_adding={store.pack.adding}
                invitable={store.invitable()}
                other_families={store.families.len() > 1}
                sent_invitations={store.sent_invitations.clone()}
                names={store.names.clone()}
                agreed_to_assistant={store.assistant_consent_at().is_some()}
                on_action={on_action.clone()}
                on_close={close_panel.clone()}
            />
        }),
        (Some(panel @ (Panel::NewFamily | Panel::JoinFamily)), Some(account), _) => Some(html! {
            <AnotherFamilyPane
                join={panel == Panel::JoinFamily}
                max_families={actions::max_families(store)}
                may_start={account.may_start_family()}
                on_action={on_action.clone()}
                on_close={close_panel.clone()}
            />
        }),
        _ => None,
    };
    // A sticker from a chat, shown larger — with the way to keep it, where
    // there is a pack to keep it in.
    let sticker_view = state.sticker_open.clone().map(|attachment| {
        html! {
            <StickerView
                candidates={store.pack.candidates(&attachment)}
                offered={store.pack.is_offered() && store.family.is_some()}
                adding={store.pack.adding}
                {attachment}
                on_action={on_action.clone()}
            />
        }
    });

    // What the pane beside the list is: a pane or the board in front, a
    // conversation, or nothing yet.
    let in_front = panel.is_some() || (state.board_open && store.family.is_some());
    let reading = !in_front && open_item.is_some();
    let listing = !in_front && open_item.is_none();

    html! {
        <ContextProvider<Calls> context={calls.clone()}>
        <ContextProvider<MediaLoader> context={media}>
        // Quiet while a voice message is being recorded: nothing of the
        // app's is spoken into a note (the plan for #79, S6).
        <QuietRoot>
        <div class="app">
            <header class="bar">
                <span class="brand">{ BRAND }</span>
                // Live updates are paused, and the bar says so. Sending is
                // not: that goes over REST whether the socket is up or not.
                if !state.connected {
                    <LiveRegion tag="span" class="status" role="status">{ t("Connecting…") }</LiveRegion>
                }
                <span class="bar-actions">
                    { board_button.unwrap_or_default() }
                    { family_button.unwrap_or_default() }
                    { settings_button.unwrap_or_default() }
                    <button class="signout" onclick={sign_out_click}>{ t("Log Out") }</button>
                </span>
            </header>
            // A call is a BAND under the bar rather than a panel over the
            // page: a call is not a reason to cover the Send button, or the
            // call buttons, or anything else somebody may want while they
            // talk.
            if let Some(call) = state.call.clone() {
                <CallPanel
                    name={store.names.get(&call.peer_user_id).cloned().unwrap_or_else(|| t("Someone").to_string())}
                    avatar_version={store.members.iter().find(|member| member.id == call.peer_user_id).map_or(0, |member| member.avatar_version)}
                    {call}
                    on_action={on_action.clone()}
                />
            }
            if let Some(message) = state.failure.clone() {
                <LiveRegion class="error" role="alert">
                    { message }
                    <button class="link" onclick={dismiss.clone()} aria-label={t("Dismiss")}>{ "✕" }</button>
                </LiveRegion>
            } else if let Some(message) = state.notice.clone() {
                <LiveRegion class="notice" role="status">
                    { message }
                    <button class="link" onclick={dismiss} aria-label={t("Dismiss")}>{ "✕" }</button>
                </LiveRegion>
            }
            // Below the two panes ONE surface at a time (#106, section 3):
            // the list, or the conversation it opened — which has the way
            // back in its header — never the list as a band above the chat.
            // The board and the panes keep the list above them: the list is
            // their way out.
            <div class={classes!(
                "split",
                (store.thread_view.is_some() || store.open_polls.is_some()).then_some("with-panel"),
                reading.then_some("is-reading"),
                listing.then_some("is-listing"),
            )}>
                <ChatList
                    chats={store.sorted_chats()}
                    names={store.names.clone()}
                    avatars={store.members.iter().map(|member| (member.id, member.avatar_version)).collect::<HashMap<i64, i64>>()}
                    blocked={store.blocked.clone()}
                    my_user_id={store.my_user_id}
                    selected={state.open_chat}
                    on_select={on_action.reform(Action::SelectChat)}
                    now_ms={now}
                    members={store.family.is_some().then(|| store.members.clone())}
                    on_action={on_action.clone()}
                    {families}
                    unpaid={store.family.as_ref().and_then(|family| views::chat_list::unpaid_banner(family, &store.members, now))}
                />
                if let Some(panel) = panel {
                    { panel }
                } else if state.board_open && store.family.is_some() {
                    <BoardPane
                        notes={store.board.drawn()}
                        loaded={store.board.loaded}
                        failed={store.board.failed}
                        my_user_id={store.my_user_id}
                        // Whether this SERVER can make a picture at all,
                        // and says who makes it — what the backdrop action
                        // hangs on (docs/protocol.md, "Board"), and what
                        // the consent question it asks first must name.
                        can_draw={fc_text::assistant_pictures::server_draws(
                            store.assistant.as_ref().is_some_and(|assistant| assistant.images),
                            store.assistant.as_ref().and_then(|assistant| assistant.processor.as_deref()),
                        )}
                        processor={store.assistant.as_ref().and_then(|assistant| assistant.processor.clone())}
                        agreed_to_assistant={store.assistant_consent_at().is_some()}
                        family_history={store.family.as_ref().is_some_and(|family| family.ai_history)}
                        family_vision={store.family.as_ref().is_some_and(|family| family.ai_vision)}
                        transcribe={store.assistant.as_ref().is_some_and(|assistant| assistant.transcribe)}
                        facts={store.assistant.as_ref().is_some_and(|assistant| assistant.facts)}
                        lookups={store.assistant.as_ref().map(|assistant| assistant.lookups.clone()).unwrap_or_default()}
                        names={store.names.clone()}
                        members={store.members.clone()}
                        blocked={store.blocked.clone()}
                        revealed={store.board.revealed.clone()}
                        pinning={store.board.pinning}
                        {now_minute}
                        on_action={on_action.clone()}
                    />
                } else if let Some(item) = open_item {
                    // Keyed by chat, so switching chats is a fresh pane: its
                    // scroll position, its "pinned to the newest" state and
                    // its unread anchor belong to the chat they were for.
                    <Conversation
                        key={item.chat.id.to_string()}
                        messages={store.threads.get(&item.chat.id).map(|thread| thread.messages.clone()).unwrap_or_default()}
                        can_load_more={store.threads.get(&item.chat.id).is_some_and(|thread| thread.more_above)}
                        first_page={state.paging.first_of(item.chat.id)}
                        older_page={state.paging.older_of(item.chat.id)}
                        my_user_id={store.my_user_id}
                        names={store.names.clone()}
                        members={store.members.clone()}
                        assistant={store.assistant.clone()}
                        calls_enabled={store.account.as_ref().is_some_and(|account| account.calls_enabled)}
                        video_calls_enabled={store.account.as_ref().is_some_and(|account| account.video_calls_enabled)}
                        on_call={state.call.as_ref().is_some_and(|call| call.stage != calls::Stage::Ended)}
                        blocked={store.blocked.clone()}
                        revealed={store.revealed.clone()}
                        revealed_quotes={store.revealed_quotes.clone()}
                        opening={state.opening.filter(|opening| opening.chat_id == item.chat.id)}
                        failed={store.failed_sends(item.chat.id)}
                        ai_failed={store.ai_failed.clone()}
                        peer_read={store.peer_read.get(&item.chat.id).copied().unwrap_or(0)}
                        typing={store.typing_names(item.chat.id, sync::now_ms())}
                        unanswered_polls={store.unanswered_polls(item.chat.id)}
                        draft={store.drafts.get(&item.chat.id).cloned().unwrap_or_default()}
                        staged={store.staged.get(&item.chat.id).cloned().unwrap_or_default()}
                        not_sent={store.not_sent.get(&item.chat.id).cloned().unwrap_or_default()}
                        session={state.session}
                        family={store.family.clone()}
                        support_contact={store.support_contact.clone()}
                        stickers={(store.pack.is_offered() && store.family.is_some()).then(|| store.pack.panel())}
                        agreed_to_assistant={store.assistant_consent_at().is_some()}
                        may_add_fact={fc_text::facts::may_add(
                            store.assistant.as_ref().is_some_and(|assistant| assistant.facts),
                            store.account.as_ref().is_some_and(|account| account.is_owner()),
                            store.family.as_ref().map_or(fc_text::facts::OWNER_ONLY, |family| family.ai_facts_editors.as_str()),
                        )}
                        transcripts={store.transcripts.clone()}
                        on_action={on_action.clone()}
                        now_ms={now_minute as f64 * 60_000.0}
                        round={store.round}
                        item={item.clone()}
                    />
                } else {
                    <section class="conversation empty">
                        <p>{ t("Pick a chat from the sidebar.") }</p>
                    </section>
                }
                { side_panel }
            </div>
            { viewer.unwrap_or_default() }
            { sticker_view.unwrap_or_default() }
            if *confirming_sign_out {
                <Confirm
                    title={t("Log Out?")}
                    message={sign_out_message(leaving_loses_something(&state))}
                    confirm={t("Log Out")}
                    on_confirm={{
                        let confirming = confirming_sign_out.clone();
                        let sign_out = sign_out.clone();
                        Callback::from(move |_: ()| {
                            confirming.set(false);
                            sign_out.emit(true);
                        })
                    }}
                    on_cancel={{
                        let confirming = confirming_sign_out.clone();
                        Callback::from(move |_: ()| confirming.set(false))
                    }}
                />
            }
        </div>
        </QuietRoot>
        </ContextProvider<MediaLoader>>
        </ContextProvider<Calls>>
    }
}

/// What the switcher draws (docs/protocol.md, "Several families"): every
/// family with the unread of the chats listed in it, the join requests and
/// invitations waiting, and which ways to another family are open.
fn families_of(store: &store::Store) -> Families {
    let account = store.account.as_ref();
    let count = store.families.len();
    let max = account.and_then(|account| account.max_families_per_account);
    Families {
        rows: store
            .family_list()
            .into_iter()
            .map(|family| FamilyRow {
                id: family.id,
                unread: store.unread_in(family.id),
                name: family.name,
            })
            .collect(),
        current: store.current_family_id(),
        invitations: store.invitations.clone(),
        answering: store.answering.clone(),
        pending: account
            .map(|account| account.pending_join_requests.clone())
            .unwrap_or_default(),
        new_family: fc_text::families::offers_new_family(
            account.is_some_and(|account| account.member_families_enabled),
            store.owns_a_family(),
            count,
            max,
        ),
        join_another: fc_text::families::offers_join_another(count, max),
    }
}

/// Whether this tab's end — closed, reloaded, signed out — would lose
/// something only it holds: a message not sent yet, something staged, a
/// voice message that was not sent, or one being recorded or finished — or
/// a video message being recorded, or waiting in review (the plan for #79,
/// S4, S8.7).
fn leaving_loses_something(state: &AppState) -> bool {
    state.store.holds_unsent() || recorder::in_progress() || round_video::in_progress()
}

/// The browser's own question before the tab closes or reloads, asked
/// whenever leaving would lose something — and what takes it away again.
fn ask_before_leaving(live: Live) -> impl FnOnce() {
    let guard = Closure::<dyn Fn(web_sys::BeforeUnloadEvent)>::new(
        move |event: web_sys::BeforeUnloadEvent| {
            if live.read(leaving_loses_something) {
                event.prevent_default();
                event.set_return_value("unsent");
            }
        },
    );
    let window = web_sys::window().expect("a window");
    let _ = window.add_event_listener_with_callback("beforeunload", guard.as_ref().unchecked_ref());
    move || {
        let _ = window
            .remove_event_listener_with_callback("beforeunload", guard.as_ref().unchecked_ref());
    }
}

/// What signing out means for this tab: the messages are the server's, the
/// session is the tab's — and what the tab has not sent yet goes with it.
fn sign_out_message(unsent: bool) -> String {
    let lead = t("Messages stay on the family server; this tab forgets its session.");
    if unsent {
        // Two sentences, each its own key: the second is only ever added to
        // the first, and a translation must be free to say it its own way.
        format!("{lead} {}", t("What hasn't been sent yet is lost."))
    } else {
        lead.to_string()
    }
}

/// What this client is called, in its own title and on its own screen.
const BRAND: &str = "Family Connect";

fn token_is_set(live: &Live) -> bool {
    live.read(|state| state.token.is_some())
}

// These tests run in a BROWSER, not in node: everything under test here
// reaches for `window` — storage, the location, the performance clock —
// and node has none of them.
#[cfg(test)]
wasm_bindgen_test::wasm_bindgen_test_configure!(run_in_browser);

/// The languages this browser asks for, in the reader's own order.
fn browser_languages() -> Vec<String> {
    let Some(window) = web_sys::window() else {
        return Vec::new();
    };
    let listed = window.navigator().languages();
    let mut tags: Vec<String> = listed.iter().filter_map(|tag| tag.as_string()).collect();
    // Safari has answered an empty list here; `language` is the one it
    // always has.
    if tags.is_empty() {
        tags.extend(window.navigator().language());
    }
    tags
}

fn main() {
    wasm_logger::init(wasm_logger::Config::default());
    // The reader's language, before anything is drawn in it. Theirs, not
    // the family's: `Family.language` is what the assistant answers in
    // (docs/protocol.md, "The family's language").
    let lang = fc_text::i18n::Lang::best(&browser_languages());
    fc_text::i18n::use_lang(lang);
    if let Some(document) = web_sys::window().and_then(|window| window.document()) {
        if let Some(root) = document.document_element() {
            // So a browser hyphenates, spell-checks and reads the page in
            // the language it is written in.
            let _ = root.set_attribute("lang", lang.tag());
        }
    }
    yew::Renderer::<App>::new().render();
}
