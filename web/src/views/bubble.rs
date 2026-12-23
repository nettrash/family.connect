//! One message, drawn — the same bubble on every surface that draws a
//! message: the chat, the thread, the open-polls list. A second, simpler
//! renderer would be a second place for the rules to drift
//! (docs/protocol.md, "Threads"; ios MacViews/MacMessageRow.swift).

use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use fc_text::i18n::{t, tn};
use wasm_bindgen::JsCast;
use yew::prelude::*;

use crate::actions::Action;
use crate::model::{AiFailure, Assistant, Call, Family, Message};
use crate::time;
use crate::views::attachments::{AttachmentStack, Transcribing};
use crate::views::avatar::Avatar;
use crate::views::body::Body;
use crate::views::poll::PollView;
use crate::views::popup;
use crate::views::quiet::LiveRegion;
use crate::views::reactions::{chips, details, EmojiPicker};
use crate::views::round_tile::RoundVideoTile;
use crate::views::stickers::StickerTile;

/// The page's body text size, in CSS pixels (styles.css `body`).
const BODY_PX: f64 = 15.0;

/// The heart a double-click toggles.
pub const HEART: &str = "\u{2764}\u{FE0F}";

/// A call record's line — never its English placeholder body — worded by
/// outcome, direction and kind the way the apps word it
/// (fc_text::call_record, ported from ios Core/Calls/CallRecordText.swift).
/// `mine` is whether this device's person placed the call.
pub fn call_record_line(call: &Call, mine: bool) -> String {
    fc_text::call_record::label(&call.outcome, call.duration_secs, call.video, mine)
}

/// What a chat knows about turning recordings into text — the same for
/// every bubble in it (docs/protocol.md, "Transcripts on request").
#[derive(Debug, Clone, PartialEq)]
pub struct Transcription {
    /// `assistant.transcribe`.
    pub transcribe: bool,
    /// `assistant.transcribe_max_bytes`.
    pub max_bytes: Option<i64>,
    /// `assistant.processor` — who the sound goes to.
    pub processor: Option<String>,
    /// The family's `ai_transcripts`.
    pub family_allows: bool,
    /// Raise the consent screen — the answer when this member has not
    /// agreed to the assistant.
    pub on_review_consent: Callback<()>,
}

impl Transcription {
    /// Where there is anything to offer: a server that transcribes. None
    /// draws no "Show Text" anywhere, and costs a bubble nothing.
    pub fn of(
        assistant: Option<&Assistant>,
        family: Option<&Family>,
        on_review_consent: Callback<()>,
    ) -> Option<Transcription> {
        let assistant = assistant.filter(|assistant| assistant.transcribe)?;
        Some(Transcription {
            transcribe: true,
            max_bytes: assistant.transcribe_max_bytes,
            processor: assistant.processor.clone(),
            family_allows: family.is_some_and(|family| family.ai_transcripts),
            on_review_consent,
        })
    }

    /// The attachments of `message` that offer "Show Text" to `my_user_id`
    /// in a chat of `chat_kind` (`fc_text::transcript::offers_show_text`).
    pub fn offered(
        &self,
        message: &Message,
        chat_kind: &str,
        my_user_id: i64,
        assistant_user_id: Option<i64>,
    ) -> HashSet<i64> {
        use fc_text::transcript::{offers_show_text, Asking, Recording, Server};
        let server = Server {
            transcribe: self.transcribe,
            max_bytes: self.max_bytes,
            processor: self.processor.as_deref(),
        };
        let asking = Asking {
            chat_kind,
            sender_id: message.sender_id,
            my_user_id,
            assistant_user_id,
            family_allows: self.family_allows,
        };
        message
            .attachments()
            .iter()
            .filter(|attachment| {
                offers_show_text(
                    &server,
                    &asking,
                    &Recording {
                        id: attachment.id,
                        kind: &attachment.kind,
                        mime: attachment.mime.as_deref(),
                        size: attachment.size,
                    },
                )
            })
            .map(|attachment| attachment.id)
            .collect()
    }
}

#[derive(Properties, PartialEq)]
pub struct BubbleProps {
    pub message: Message,
    pub my_user_id: i64,
    /// Shared, like `blocked` and `member_ids`: the same for every bubble in
    /// a chat, so a chat hands every one of them the same `Rc` — nothing
    /// copied per row, and "unchanged" seen by the pointer.
    pub names: Rc<HashMap<i64, String>>,
    pub blocked: Rc<HashSet<i64>>,
    /// Drawn hidden — a blocked sender, not yet revealed.
    pub hidden: bool,
    /// The quote, and the parent under it, peeked at — each level its own
    /// reveal, held by the app rather than the bubble so that it outlives
    /// the bubble being drawn again (ios MacMessageRow: owned by the
    /// conversation).
    #[prop_or_default]
    pub quote_revealed: bool,
    #[prop_or_default]
    pub parent_revealed: bool,
    /// The quoted message is a video message this client holds — its quote
    /// has no words to show, and says "Video message" instead (the plan for
    /// #79, S5.7). The quote itself carries only the server's excerpt.
    #[prop_or_default]
    pub quote_round: bool,
    /// The quoted message is an animation this client holds — its quote,
    /// where it has no caption, says "GIF" (docs/protocol.md, "Animations").
    #[prop_or_default]
    pub quote_animation: bool,
    pub shows_sender: bool,
    /// The sender's `avatar_version`, for the picture beside their name at
    /// the head of a run — 0, and initials, for anybody the roster does not
    /// hold a picture for.
    #[prop_or_default]
    pub sender_avatar_version: i64,
    /// Whether this server carries calls, and video ones: what decides
    /// whether a call record offers a call back (ios taps the record).
    #[prop_or_default]
    pub calls_enabled: bool,
    #[prop_or_default]
    pub video_calls_enabled: bool,
    pub run_end: bool,
    pub seen: bool,
    pub awaited: bool,
    /// Whether the assistant's answer stopped early, and what it says about
    /// it — "ask again", or the provider's refusal (docs/protocol.md, "The
    /// assistant").
    pub ai_failed: Option<AiFailure>,
    /// Why a send of mine failed, if it did.
    pub failed: Option<String>,
    /// The chat's kind as the server sent it — `family`, `direct`, `ai` or
    /// `group` — which decides the seen tick (fc_text::groups::offers) and
    /// whose recordings "Show Text" is offered for (fc_text::transcript).
    pub chat_kind: AttrValue,
    pub assistant_user_id: Option<i64>,
    /// Drawn on the thread surface: no editing, no reporting, no thread chip.
    pub in_thread: bool,
    /// Whether "Reply" means anything here. The open-polls list has no
    /// composer, and a menu item that silently does nothing is worse than
    /// none.
    #[prop_or(true)]
    pub can_reply: bool,
    /// The live roster's size, for a poll's "N of M voted".
    pub member_count: usize,
    /// The live roster — who a mention may open a chat with.
    pub member_ids: Rc<HashSet<i64>>,
    pub on_action: Callback<Action>,
    /// Asked to reply to this message, or to edit it — the composer's
    /// business, so the bubble only says so.
    pub on_reply: Callback<i64>,
    pub on_edit: Callback<i64>,
    pub on_report: Callback<(i64, Option<i64>)>,
    /// One ASSISTANT reply, by server id — its own callback because it goes
    /// to its own endpoint and its own reader (docs/protocol.md, "Reporting
    /// the assistant").
    #[prop_or_default]
    pub on_report_assistant: Callback<i64>,
    /// "Add to Family Facts", heard with the message's words — set only for
    /// a member who may add a fact (fc_text::facts::may_add), and offered
    /// only on their own words (fc_text::facts::offers_from_message). None here, as
    /// in a thread, offers nothing.
    #[prop_or_default]
    pub on_add_fact: Option<Callback<String>>,
    /// Asked to show the quoted message.
    pub on_jump: Callback<i64>,
    /// "Show Text" under a recording — None where nothing is offered.
    #[prop_or_default]
    pub transcription: Option<Transcription>,
    /// What this device holds of this message's recordings' text, by
    /// attachment id (`Transcripts::of`).
    #[prop_or_default]
    pub transcripts: HashMap<i64, fc_text::transcript::State>,
}

fn name_of(names: &HashMap<i64, String>, user: i64) -> String {
    names
        .get(&user)
        .cloned()
        .unwrap_or_else(|| t("Someone").to_string())
}

/// What a message's menu walks with the arrows and focuses first.
const MENU_ITEMS: &str = "[role=menuitem]:not([disabled])";

/// The inline style that puts a menu opened from `anchor` where it fits in
/// the list (popup::place) — nothing, the stylesheet's own, if either is
/// not drawn.
fn placed(anchor: Option<&web_sys::Element>, article: &NodeRef) -> String {
    match (anchor, article.cast::<web_sys::Element>()) {
        (Some(anchor), Some(article)) => popup::place(anchor, &article).style(),
        _ => String::new(),
    }
}

/// The button an event happened in (or on).
fn button_of(target: Option<web_sys::EventTarget>) -> Option<web_sys::Element> {
    target
        .and_then(|target| target.dyn_into::<web_sys::Element>().ok())
        .and_then(|element| element.closest("button").ok().flatten())
}

// The More-reactions menu item is gone when the picker closes. Return to
// the message's durable actions button after the modal's own cleanup.
fn restore_picker_focus(button: NodeRef) {
    wasm_bindgen_futures::spawn_local(async move {
        gloo_timers::future::TimeoutFuture::new(0).await;
        if let Some(button) = button.cast::<web_sys::HtmlElement>() {
            let _ = button.focus();
        }
    });
}

#[function_component(Bubble)]
pub fn bubble(props: &BubbleProps) -> Html {
    let menu_open = use_state(|| false);
    // Only a redraw when the menu's own "Playback Speed" changes it: the
    // value drawn is the device's AS THE MENU DRAWS, read below — a chip on
    // any bubble may have changed it since this one was first drawn.
    let speed_redraw = use_state(|| 0u32);
    let loader = use_context::<crate::media::MediaLoader>();
    let picker_open = use_state(|| false);
    let actions_button = use_node_ref();
    let reactors_open = use_state(|| false);
    // Where the menu and "Who reacted" open, measured as they open (#236):
    // up from ⋯ on a message low in the list, where downward was out of
    // sight. And what opened "Who reacted", for the focus to go back to.
    let menu_style = use_state(String::new);
    let reactors_style = use_state(String::new);
    let menu_ref = use_node_ref();
    let reactors_ref = use_node_ref();
    let article_ref = use_node_ref();
    let reactors_opener = use_mut_ref(|| Option::<web_sys::HtmlElement>::None);
    // A mention's click, made once per `on_action`: a fresh one each draw
    // drew the body again — its markdown parsed, its links found — for a
    // bubble whose words had not changed.
    let open_direct = use_callback(props.on_action.clone(), |user_id: i64, on_action| {
        on_action.emit(Action::OpenDirect { user_id })
    });

    let message = &props.message;
    let me = props.my_user_id;
    let chat_id = message.chat_id;
    let id = message.id;
    let mine = message.sender_id == me;
    let acked = id != 0;
    let is_assistant = Some(message.sender_id) == props.assistant_user_id
        || (&*props.chat_kind == fc_text::groups::AI && !mine);
    let is_other_member = !mine && !is_assistant;
    let emit = |action: Action| {
        let on_action = props.on_action.clone();
        Callback::from(move |_: MouseEvent| on_action.emit(action.clone()))
    };

    let toggle_menu = {
        let menu_open = menu_open.clone();
        let menu_style = menu_style.clone();
        let article_ref = article_ref.clone();
        Callback::from(move |event: MouseEvent| {
            event.stop_propagation();
            if !*menu_open {
                menu_style.set(placed(button_of(event.target()).as_ref(), &article_ref));
            }
            menu_open.set(!*menu_open);
        })
    };
    // A menu item that acts closes the menu first — or it stays open over
    // whatever the action changed (a row hidden by a block, a thread opened
    // beside it) and the next click on "⋯" merely closes it.
    let act = |action: Action| {
        let on_action = props.on_action.clone();
        let menu_open = menu_open.clone();
        Callback::from(move |_: MouseEvent| {
            menu_open.set(false);
            on_action.emit(action.clone());
        })
    };
    let close_menu = {
        let menu_open = menu_open.clone();
        Callback::from(move |_: MouseEvent| menu_open.set(false))
    };
    // A click or a tap anywhere else closes it (#236): on a touch screen
    // there is no mouse to leave it with, and a second message's menu does
    // not open over the first.
    let dismiss_menu = {
        let menu_open = menu_open.clone();
        Callback::from(move |event: MouseEvent| {
            event.stop_propagation();
            menu_open.set(false);
        })
    };
    let menu_keys = {
        let menu_open = menu_open.clone();
        let menu_ref = menu_ref.clone();
        let actions_button = actions_button.clone();
        Callback::from(move |event: KeyboardEvent| {
            if popup::menu_key(&event, &menu_ref, MENU_ITEMS) {
                menu_open.set(false);
                popup::refocus(actions_button.clone());
            }
        })
    };
    // Opened, the menu takes the focus, so the arrows and Escape reach it.
    {
        let menu_ref = menu_ref.clone();
        use_effect_with(*menu_open, move |open| {
            if *open {
                popup::focus_first(&menu_ref, MENU_ITEMS);
            }
        });
    }
    // "Who reacted" the same: opened from a chip of mine or from the menu,
    // it takes the focus; Escape, Close or a click outside closes it.
    {
        let reactors_ref = reactors_ref.clone();
        use_effect_with(*reactors_open, move |open| {
            if *open {
                popup::focus_first(&reactors_ref, "button");
            }
        });
    }
    let open_reactors = {
        let reactors_open = reactors_open.clone();
        let reactors_style = reactors_style.clone();
        let reactors_opener = reactors_opener.clone();
        let article_ref = article_ref.clone();
        Callback::from(move |anchor: Option<web_sys::Element>| {
            reactors_style.set(placed(anchor.as_ref(), &article_ref));
            *reactors_opener.borrow_mut() = anchor.and_then(|anchor| anchor.dyn_into().ok());
            reactors_open.set(true);
        })
    };
    let close_reactors = {
        let reactors_open = reactors_open.clone();
        let reactors_opener = reactors_opener.clone();
        let actions_button = actions_button.clone();
        Callback::from(move |refocus: bool| {
            reactors_open.set(false);
            let opener = reactors_opener.borrow_mut().take();
            if refocus {
                popup::refocus_or(opener, actions_button.clone());
            }
        })
    };
    let report = {
        let on_report = props.on_report.clone();
        let menu_open = menu_open.clone();
        let sender = message.sender_id;
        Callback::from(move |_: MouseEvent| {
            menu_open.set(false);
            on_report.emit((sender, Some(id)));
        })
    };
    let can_report = acked && is_other_member && !props.in_thread;
    // THE ASSISTANT'S OWN ROW (docs/protocol.md, "Reporting the assistant"):
    // a reply may be reported, to the people who run the server rather than
    // to the family owner, and there is nothing to block — the assistant is
    // not a member. Exclusive with `can_report` by construction, since
    // `is_other_member` is `!mine && !is_assistant`.
    let can_report_assistant = acked && is_assistant && !mine && !props.in_thread;
    let report_assistant = {
        let on_report_assistant = props.on_report_assistant.clone();
        let menu_open = menu_open.clone();
        Callback::from(move |_: MouseEvent| {
            menu_open.set(false);
            on_report_assistant.emit(id);
        })
    };

    if props.hidden {
        // The placeholder and the timestamp and NOTHING else: no name, no
        // avatar, no attachment, no chips (docs/protocol.md, "Blocking a
        // member"). One click reveals it, for this row, on this device. Its
        // menu offers Report and Unblock and nothing more — Copy would put
        // the hidden words on the clipboard (ios MacMessageRow).
        return html! {
            <article id={format!("m-{id}")} class="bubble is-hidden" ref={article_ref.clone()}>
                <button class="link" onclick={emit(Action::Reveal { message_id: id })}>
                    { t("Hidden — blocked member") }
                </button>
                <div class="bubble-foot">
                    <span class="meta">{ time::clock(&message.created_at) }</span>
                    if is_other_member {
                        <button ref={actions_button.clone()} class="more" aria-label={t("Message actions")} aria-haspopup="menu" onclick={toggle_menu}>{ "⋯" }</button>
                    }
                </div>
                if *menu_open && is_other_member {
                    <div class="menu-backdrop" onclick={dismiss_menu} aria-hidden="true"></div>
                    <div ref={menu_ref.clone()} class="menu" role="menu" style={(*menu_style).clone()}
                         onmouseleave={close_menu} onkeydown={menu_keys}>
                        <div class="menu-section">{ t("Safety") }</div>
                        if can_report {
                            <button role="menuitem" class="danger" onclick={report}>{ t("Report…") }</button>
                        }
                        <button role="menuitem"
                            onclick={act(Action::Block { user_id: message.sender_id, blocked: false })}>
                            { t("Unblock") }
                        </button>
                    </div>
                }
            </article>
        };
    }

    let my_reaction = message
        .reactions()
        .iter()
        .find(|reaction| reaction.user_id == me)
        .map(|reaction| reaction.emoji.clone());
    // Double-click is the heart — joined, or taken back if it is mine.
    let on_double = {
        let on_action = props.on_action.clone();
        let mine_heart = my_reaction.as_deref() == Some(HEART);
        Callback::from(move |_: MouseEvent| {
            if !acked {
                return;
            }
            on_action.emit(if mine_heart {
                Action::Unreact {
                    chat_id,
                    message_id: id,
                }
            } else {
                Action::React {
                    chat_id,
                    message_id: id,
                    emoji: HEART.to_string(),
                }
            })
        })
    };

    let quote = message.reply_to.as_ref().map(|quote| {
        let hidden_level = |sender: i64, revealed: bool| {
            sender != me && props.blocked.contains(&sender) && !revealed
        };
        let reveal = |level: u8| {
            let on_action = props.on_action.clone();
            Callback::from(move |event: MouseEvent| {
                event.stop_propagation();
                on_action.emit(Action::RevealQuote {
                    message_id: id,
                    level,
                });
            })
        };
        let jump = {
            let on_jump = props.on_jump.clone();
            let target = quote.message_id;
            Callback::from(move |_: MouseEvent| on_jump.emit(target))
        };
        // From the keyboard too (#236): Enter or Space on the quote itself —
        // on its "hidden message" link they are the link's.
        let jump_key = {
            let on_jump = props.on_jump.clone();
            let target = quote.message_id;
            Callback::from(move |event: KeyboardEvent| {
                let on_quote = event
                    .target()
                    .and_then(|target| target.dyn_into::<web_sys::Element>().ok())
                    .is_some_and(|element| element.class_list().contains("quote"));
                if on_quote && matches!(event.key().as_str(), "Enter" | " ") {
                    event.prevent_default();
                    on_jump.emit(target);
                }
            })
        };
        html! {
            <div class="quote" role="button" tabindex="0" onclick={jump} onkeydown={jump_key}>
                if let Some(parent) = &quote.parent {
                    <div class="quote-parent">
                        if hidden_level(parent.sender_id, props.parent_revealed) {
                            <button class="link" onclick={reveal(1)}>{ t("which replied to a hidden message") }</button>
                        } else {
                            <span class="quote-name">{ name_of(&props.names, parent.sender_id) }</span>
                            <span class="quote-text">{ &parent.excerpt }</span>
                        }
                    </div>
                }
                if hidden_level(quote.sender_id, props.quote_revealed) {
                    <button class="link" onclick={reveal(0)}>{ t("Replying to a hidden message") }</button>
                } else {
                    <span class="quote-name">{ name_of(&props.names, quote.sender_id) }</span>
                    <span class="quote-text">
                        if quote.excerpt.is_empty() && props.quote_round {
                            { t("Video message") }
                        } else if quote.excerpt.is_empty() && props.quote_animation {
                            { t("GIF") }
                        } else {
                            { &quote.excerpt }
                        }
                    </span>
                }
            </div>
        }
    });

    let reaction_chips = chips(message.reactions(), me);
    let chip_row = (!reaction_chips.is_empty()).then(|| {
        html! {
            <div class="chips">
                { for reaction_chips.iter().map(|chip| {
                    // A click never takes a reaction away: on a chip I am
                    // not part of it joins; on mine it shows who reacted,
                    // where my own row is the explicit remove (ios
                    // MacMessageRow — undoing what you never meant to do is
                    // worse than one more click).
                    let join = if chip.mine {
                        let open_reactors = open_reactors.clone();
                        Callback::from(move |event: MouseEvent| open_reactors.emit(button_of(event.target())))
                    } else {
                        emit(Action::React {
                            chat_id,
                            message_id: id,
                            emoji: chip.emoji.clone(),
                        })
                    };
                    html! {
                        <button
                            class={classes!("chip", chip.mine.then_some("is-mine"))}
                            onclick={join}
                            disabled={!acked}
                        >
                            { &chip.emoji }
                            if chip.count > 1 { <span class="chip-count">{ chip.count }</span> }
                        </button>
                    }
                }) }
            </div>
        }
    });

    let reactors = (*reactors_open).then(|| {
        let close = close_reactors.reform(|_: MouseEvent| true);
        let dismiss = close_reactors.reform(|event: MouseEvent| {
            event.stop_propagation();
            false
        });
        let keys = {
            let close_reactors = close_reactors.clone();
            Callback::from(move |event: KeyboardEvent| {
                if event.key() == "Escape" {
                    event.prevent_default();
                    event.stop_propagation();
                    close_reactors.emit(true);
                }
            })
        };
        // The chips' own order, "You" first, a blocked reactor counted on
        // the chip and not named here (fc_text::reactions::reaction_details).
        let rows = details(message.reactions(), &props.names, me, &props.blocked);
        html! {
            <>
            <div class="menu-backdrop" onclick={dismiss} aria-hidden="true"></div>
            <div ref={reactors_ref.clone()} class="popover" role="dialog" aria-label={t("Who reacted")}
                 style={(*reactors_style).clone()} onkeydown={keys}>
                { for rows.iter().map(|row| {
                    let own = my_reaction.as_deref() == Some(row.emoji.as_str());
                    html! {
                        <div class="reactor">
                            <span>{ &row.emoji }</span>
                            <span>{ row.names.join(", ") }</span>
                            if own {
                                <button class="link" onclick={emit(Action::Unreact { chat_id, message_id: id })}>
                                    { t("Click to remove") }
                                </button>
                            }
                        </div>
                    }
                }) }
                <button class="link" onclick={close}>{ t("Close") }</button>
            </div>
            </>
        }
    });

    let can_view_thread = acked
        && !props.in_thread
        && (message.thread_root_id.is_some() || message.reply_count.is_some());
    // "Edit" is NEVER offered on a sticker — said here in so many words,
    // and not left to a sticker happening to have no body: the server
    // refuses the edit (`validation`) because words on a message drawn
    // with no bubble have nowhere to go (docs/protocol.md, "And it cannot
    // be edited"), and a sticker that one day arrived WITH a body would
    // otherwise be offered one.
    let can_edit = acked
        && mine
        && !props.in_thread
        && !message.body.is_empty()
        && message.call.is_none()
        && message.sticker().is_none();
    // Nor on a video message (docs/protocol.md, "Video messages"; Decision
    // 20) — by the drawing test itself: a message drawn round has no body,
    // so the body rule above already says no, and one WITH words is not
    // drawn round but as the ordinary video it then is.
    // Choosing the emoji that is already mine takes it off — the menu and
    // the picker TOGGLE, the Mac's `toggleReaction`; only the chips never
    // remove.
    let toggle = |emoji: String| {
        if my_reaction.as_deref() == Some(emoji.as_str()) {
            Action::Unreact {
                chat_id,
                message_id: id,
            }
        } else {
            Action::React {
                chat_id,
                message_id: id,
                emoji,
            }
        }
    };

    // "Show Text" under a recording: offered by the server's rule as far as
    // this client can know it, and whatever this device already holds
    // drawn either way (docs/protocol.md, "Transcripts on request").
    let transcribing = {
        // The kind as sent — a group follows the direct chat's rule — and
        // nothing guessed for one this client does not know.
        let chat_kind = fc_text::groups::known(&props.chat_kind);
        let offered = props
            .transcription
            .as_ref()
            .map(|transcription| {
                transcription.offered(message, chat_kind, me, props.assistant_user_id)
            })
            .unwrap_or_default();
        (!offered.is_empty() || !props.transcripts.is_empty()).then(|| {
            let on_action = props.on_action.clone();
            let ask_consent = props
                .transcription
                .as_ref()
                .map(|transcription| transcription.on_review_consent.clone())
                .unwrap_or_default();
            Transcribing {
                offered,
                held: props.transcripts.clone(),
                on_show: {
                    let attachments = message.attachments().to_vec();
                    Callback::from(move |attachment_id: i64| {
                        let Some(attachment) = attachments
                            .iter()
                            .find(|attachment| attachment.id == attachment_id)
                        else {
                            return;
                        };
                        on_action.emit(Action::ShowTranscript {
                            chat_id,
                            message_id: id,
                            attachment: attachment.clone(),
                            ask_consent: ask_consent.clone(),
                        })
                    })
                },
                on_hide: props
                    .on_action
                    .reform(|attachment_id| Action::HideTranscript { attachment_id }),
            }
        })
    };
    // When it was sent: what a download is named after (#187) — or now, for
    // one with no stamp yet.
    let sent_at = crate::saving::sent_at(&message.created_at);
    // A RECORDING'S MENU (the approved design for #79): a voice message or a
    // video message has no words — no Copy, no Edit — and offers what a
    // recording has instead: its text, its speed (voice), Download, and Open
    // Full Screen (video). Every other message's menu ends with what its
    // attachments offer (#187).
    let recording = message
        .voice_note()
        .map(|attachment| (attachment.clone(), false))
        .or_else(|| {
            message
                .round_video()
                .map(|attachment| (attachment.clone(), true))
        });
    let recording_items = recording
        .as_ref()
        .filter(|_| acked)
        .map(|(attachment, round)| {
            let attachment_id = attachment.id;
            let text = transcribing.as_ref().and_then(|transcribing| {
                let held = transcribing.held.get(&attachment_id);
                let shown = matches!(held, Some(fc_text::transcript::State::Shown(_)));
                let asking = matches!(held, Some(fc_text::transcript::State::Asking));
                (shown || (!asking && transcribing.offered.contains(&attachment_id))).then(|| {
                    let menu_open = menu_open.clone();
                    let on_show = transcribing.on_show.clone();
                    let on_hide = transcribing.on_hide.clone();
                    let act = Callback::from(move |_: MouseEvent| {
                        menu_open.set(false);
                        if shown {
                            on_hide.emit(attachment_id);
                        } else {
                            on_show.emit(attachment_id);
                        }
                    });
                    html! {
                        <button role="menuitem" onclick={act}>
                            { if shown { t("Hide Text") } else { t("Show Text") } }
                        </button>
                    }
                })
            });
            let speed_now = crate::views::attachments::speed_label(crate::session::voice_speed());
            let cycle = {
                let speed_redraw = speed_redraw.clone();
                Callback::from(move |event: MouseEvent| {
                    // The menu stays open on its new value: a speed is chosen by
                    // going round, and seen as it goes.
                    event.stop_propagation();
                    crate::views::attachments::set_voice_speed(crate::session::next_voice_speed(
                        crate::session::voice_speed(),
                    ));
                    speed_redraw.set(speed_redraw.wrapping_add(1));
                })
            };
            let save = {
                let menu_open = menu_open.clone();
                let loader = loader.clone();
                let on_action = props.on_action.clone();
                let attachment = attachment.clone();
                Callback::from(move |_: MouseEvent| {
                    menu_open.set(false);
                    let Some(loader) = loader.clone() else { return };
                    // A recording is its message's one attachment.
                    let name = crate::saving::save_name(
                        &attachment,
                        std::slice::from_ref(&attachment),
                        sent_at,
                    );
                    crate::saving::download_original(
                        &loader,
                        attachment.id,
                        name,
                        on_action.reform(Action::Fail),
                    );
                })
            };
            let full_screen = round.then(|| {
            html! {
                // The viewer, with scrubbing (S5.4).
                <button role="menuitem"
                    onclick={act(Action::OpenViewer { items: vec![attachment.clone()], index: 0, sent_at })}>
                    { t("Open Full Screen") }
                </button>
            }
        });
            html! {
                <>
                    { text.unwrap_or_default() }
                    if !*round {
                        <button role="menuitem" class="menu-value-row" onclick={cycle}
                                aria-label={fc_text::i18n::t1("Playback speed, %@", &speed_now)}>
                            <span>{ t("Playback Speed") }</span>
                            <span class="menu-value" aria-hidden="true">{ speed_now.clone() }</span>
                        </button>
                    }
                    <button role="menuitem" onclick={save}>{ t("Download") }</button>
                    { full_screen.unwrap_or_default() }
                </>
            }
        });
    let menu = (*menu_open).then(|| {
        let reply = {
            let on_reply = props.on_reply.clone();
            let menu_open = menu_open.clone();
            Callback::from(move |_: MouseEvent| {
                menu_open.set(false);
                on_reply.emit(id);
            })
        };
        let edit = {
            let on_edit = props.on_edit.clone();
            let menu_open = menu_open.clone();
            Callback::from(move |_: MouseEvent| {
                menu_open.set(false);
                on_edit.emit(id);
            })
        };
        let more = {
            let picker_open = picker_open.clone();
            let menu_open = menu_open.clone();
            Callback::from(move |_: MouseEvent| {
                menu_open.set(false);
                picker_open.set(true);
            })
        };
        let who = {
            let open_reactors = open_reactors.clone();
            let menu_open = menu_open.clone();
            let actions_button = actions_button.clone();
            Callback::from(move |_: MouseEvent| {
                menu_open.set(false);
                // From ⋯, where the menu was opened: the item is going.
                open_reactors.emit(actions_button.cast::<web_sys::Element>());
            })
        };
        let copy = {
            let body = message.body.clone();
            let menu_open = menu_open.clone();
            let on_action = props.on_action.clone();
            Callback::from(move |_: MouseEvent| {
                menu_open.set(false);
                crate::views::attach::copy_text(&body, on_action.clone());
            })
        };
        let add_fact = props
            .on_add_fact
            .clone()
            .filter(|_| {
                fc_text::facts::offers_from_message(
                    &message.body,
                    mine,
                    recording.is_some(),
                    message.call.is_some(),
                    true,
                )
            })
            .map(|on_add_fact| {
                let body = message.body.clone();
                let menu_open = menu_open.clone();
                Callback::from(move |_: MouseEvent| {
                    menu_open.set(false);
                    on_add_fact.emit(body.clone());
                })
            });
        // The reader's habits join the six (#135, #152): read here, as the
        // menu opens, so the row follows the last reaction counted.
        let extras = crate::session::reaction_extras(me);
        // What the attachments offer (#187), a recording's Download aside:
        // Download for each attachment with a file — a list of them, under
        // the word, for several — and Share… for the first, where the
        // browser can share files and this tab already holds its bytes
        // (share() must run inside the click). A location gets neither.
        let attachment_items = recording.is_none().then(|| {
            let attachments = message.attachments();
            let facts: Vec<_> = attachments.iter().map(crate::saving::facts).collect();
            let offers = fc_text::saving::offers(&facts, true);
            let download = |attachment_id: i64| {
                let menu_open = menu_open.clone();
                let loader = loader.clone();
                let on_action = props.on_action.clone();
                let siblings = attachments.to_vec();
                Callback::from(move |_: MouseEvent| {
                    menu_open.set(false);
                    let (Some(loader), Some(attachment)) = (
                        loader.clone(),
                        siblings.iter().find(|a| a.id == attachment_id),
                    ) else {
                        return;
                    };
                    let name = crate::saving::save_name(attachment, &siblings, sent_at);
                    crate::saving::download_original(
                        &loader,
                        attachment_id,
                        name,
                        on_action.reform(Action::Fail),
                    );
                })
            };
            let share = offers
                .share
                .and_then(|id| attachments.iter().find(|a| a.id == id))
                .filter(|target| {
                    crate::saving::can_share_files(target.mime.as_deref().unwrap_or_default())
                })
                .and_then(|target| {
                    let loader = loader.clone()?;
                    let blob = crate::saving::held_original(&loader, target.id)?;
                    let name = crate::saving::save_name(target, attachments, sent_at);
                    let mime = target.mime.clone().unwrap_or_default();
                    let menu_open = menu_open.clone();
                    let on_action = props.on_action.clone();
                    Some(Callback::from(move |_: MouseEvent| {
                        menu_open.set(false);
                        crate::saving::share(&blob, &name, &mime, on_action.reform(Action::Fail));
                    }))
                });
            html! {
                <>
                    if let Some(share) = share {
                        <button role="menuitem" onclick={share}>{ t("Share…") }</button>
                    }
                    { match offers.download.as_slice() {
                        [] => Html::default(),
                        [only] => html! {
                            <button role="menuitem" onclick={download(only.id)}>{ t("Download") }</button>
                        },
                        several => html! {
                            <>
                                <div class="menu-section">{ t("Download") }</div>
                                { for several.iter().map(|choice| html! {
                                    <button role="menuitem" onclick={download(choice.id)}>
                                        { choice.label.clone() }
                                    </button>
                                }) }
                            </>
                        },
                    } }
                </>
            }
        });
        let blocked_sender = props.blocked.contains(&message.sender_id);
        let failed = props.failed.is_some();
        let client_msg_id = message.client_msg_id.clone().unwrap_or_default();
        html! {
            <>
            <div class="menu-backdrop" onclick={dismiss_menu.clone()} aria-hidden="true"></div>
            <div ref={menu_ref.clone()} class="menu" role="menu" style={(*menu_style).clone()}
                 onmouseleave={close_menu.clone()} onkeydown={menu_keys.clone()}>
                if acked {
                    <div class="menu-reactions">
                        { for fc_text::emoji::capsule_emojis(my_reaction.as_deref(), &extras).into_iter().map(|emoji| {
                            let mine = my_reaction.as_deref() == Some(emoji);
                            let choose = act(toggle(emoji.to_string()));
                            let chosen = emoji.to_string();
                            // Setting it is a use (#152); taking mine off is not.
                            let onclick = Callback::from(move |event: MouseEvent| {
                                if !mine {
                                    crate::session::count_reaction(me, &chosen);
                                }
                                choose.emit(event);
                            });
                            html! {
                                <button role="menuitem"
                                    class={classes!("menu-emoji", mine.then_some("is-mine"))}
                                    {onclick}>
                                    { emoji }
                                </button>
                            }
                        }) }
                        <button role="menuitem" class="link" onclick={more}>{ t("More Reactions…") }</button>
                    </div>
                    if !message.reactions().is_empty() {
                        <button role="menuitem" onclick={who}>{ t("See Who Reacted") }</button>
                    }
                    if props.can_reply {
                        <button role="menuitem" onclick={reply}>{ t("Reply") }</button>
                    }
                    if can_view_thread {
                        <button role="menuitem" onclick={act(Action::OpenThread { chat_id, message_id: id })}>
                            { t("View Thread") }
                        </button>
                    }
                    if can_edit {
                        <button role="menuitem" onclick={edit}>{ t("Edit") }</button>
                    }
                    { recording_items.clone().unwrap_or_default() }
                }
                if !message.body.is_empty() {
                    <button role="menuitem" onclick={copy}>{ t("Copy") }</button>
                }
                if let Some(add_fact) = add_fact {
                    <button role="menuitem" onclick={add_fact}>{ t("Add to Family Facts") }</button>
                }
                if acked {
                    { attachment_items.unwrap_or_default() }
                }
                if failed {
                    <button role="menuitem" onclick={act(Action::Retry(client_msg_id.clone()))}>{ t("Try Again") }</button>
                    <button role="menuitem" class="danger" onclick={act(Action::Discard(client_msg_id))}>{ t("Delete") }</button>
                }
                if can_report_assistant {
                    // One row and no Block: the assistant is not a member,
                    // and the report goes to the people who run the server.
                    <div class="menu-section">{ t("Safety") }</div>
                    <button role="menuitem" onclick={report_assistant.clone()}>
                        { t("Report This Reply…") }
                    </button>
                }
                if is_other_member {
                    <div class="menu-section">{ t("Safety") }</div>
                    if can_report {
                        <button role="menuitem" class="danger" onclick={report.clone()}>{ t("Report…") }</button>
                    }
                    if blocked_sender {
                        <button role="menuitem"
                            onclick={act(Action::Block { user_id: message.sender_id, blocked: false })}>
                            { t("Unblock") }
                        </button>
                    } else {
                        <button role="menuitem" class="danger"
                            onclick={act(Action::Block { user_id: message.sender_id, blocked: true })}>
                            { t("Block") }
                        </button>
                    }
                }
            </div>
            </>
        }
    });

    let picker = (*picker_open).then(|| {
        let on_pick = {
            let on_action = props.on_action.clone();
            let picker_open = picker_open.clone();
            let mine_now = my_reaction.clone();
            let actions_button = actions_button.clone();
            Callback::from(move |emoji: String| {
                picker_open.set(false);
                restore_picker_focus(actions_button.clone());
                on_action.emit(if mine_now.as_deref() == Some(emoji.as_str()) {
                    Action::Unreact {
                        chat_id,
                        message_id: id,
                    }
                } else {
                    crate::session::count_reaction(me, &emoji);
                    Action::React {
                        chat_id,
                        message_id: id,
                        emoji,
                    }
                });
            })
        };
        let on_close = {
            let picker_open = picker_open.clone();
            let actions_button = actions_button.clone();
            Callback::from(move |_: ()| {
                picker_open.set(false);
                restore_picker_focus(actions_button.clone());
            })
        };
        html! { <EmojiPicker my_user_id={me} {on_pick} {on_close} /> }
    });

    let meta = if let Some(reason) = props.failed.clone() {
        let client_msg_id = message.client_msg_id.clone().unwrap_or_default();
        html! {
            // Quiet while a voice message is being recorded (S6).
            <LiveRegion tag="span" class="meta send-failed" role="alert">
                { reason }
                // The menu's words for the same choice (#236).
                <button class="link" onclick={emit(Action::Retry(client_msg_id.clone()))}>{ t("Try Again") }</button>
                <button class="link" onclick={emit(Action::Discard(client_msg_id))}>{ t("Delete") }</button>
            </LiveRegion>
        }
    } else if !acked {
        html! { <span class="meta sending">{ t("Sending…") }</span> }
    } else if props.run_end || message.is_edited() {
        html! {
            <span class="meta">
                { time::clock(&message.created_at) }
                if message.is_edited() { <span class="edited">{ " · " }{ t("edited") }</span> }
                if mine && fc_text::groups::offers(&props.chat_kind).seen {
                    <span class={classes!("tick", props.seen.then_some("is-seen"))}
                          aria-label={if props.seen { t("Seen") } else { t("Sent") }}>
                        { if props.seen { " ✓✓" } else { " ✓" } }
                    </span>
                }
            </span>
        }
    } else {
        Html::default()
    };

    // A STICKER (docs/protocol.md, "How it is drawn" — the chat kind, not a
    // board note): the picture alone, with no balloon, in the one box every
    // sticker is drawn in. Decided from the flag the send put on the
    // attachment; without it this is an ordinary photo and everything below
    // draws it as one, exactly as before there were stickers.
    let sticker = message.sticker().cloned();
    // A VIDEO MESSAGE (docs/protocol.md, "Video messages"; the plan for #79,
    // S5): a circle with no balloon, from the same kind of flag. Without it
    // this is an ordinary video, drawn as a tile below.
    let round = message.round_video().cloned();

    // Nothing but photos and videos, and nothing above them: the pictures
    // ARE the message, and draw without a balloon round them (the Mac's
    // bare media row).
    let media_only = message.body.is_empty()
        && message.reply_to.is_none()
        && message.poll.is_none()
        && !message.attachments().is_empty()
        && message
            .attachments()
            .iter()
            .all(|attachment| fc_text::media::is_media(&attachment.kind));

    // The ladder was drawn against a phone's 17-point body text; scaled to
    // this page's 15px the way the Mac scales it to 13, so the proportion
    // is the phone's.
    let emoji_size = fc_text::emoji::display_font_size_for_body(&message.body, BODY_PX);
    let body = if let Some(call) = &message.call {
        let missed_incoming = call.outcome == "missed" && !mine;
        // Calling back is what a call record is FOR, half the time — and a
        // video call back only where the server still carries video.
        let again = (call.video && props.video_calls_enabled).then_some(true);
        let call_back = (props.calls_enabled && !props.in_thread).then(|| {
            let on_action = props.on_action.clone();
            let video = again.is_some();
            html! {
                <button class="link" onclick={Callback::from(move |_: MouseEvent| {
                    on_action.emit(Action::PlaceCall { chat_id, video })
                })}>{ t("Call back") }</button>
            }
        });
        html! {
            <p class={classes!("call-record", missed_incoming.then_some("is-missed"))}>
                { if call.video { "📹 " } else { "📞 " } }
                { call_record_line(call, mine) }
                { call_back.unwrap_or_default() }
            </p>
        }
    } else if props.awaited {
        if let Some(failure) = &props.ai_failed {
            html! { <p class="body ai-failed">{ failure.sentence() }</p> }
        } else {
            html! { <p class="body awaiting" aria-label={t("The assistant is answering")}>{ "▍" }</p> }
        }
    } else if let Some(size) = emoji_size {
        // One to four emoji: drawn large, bare, and as themselves — no
        // markdown, no links, no balloon (ios MacMessageRow `isEmojiOnly`).
        html! {
            <p class="emoji-only" style={format!("font-size:{size:.1}px")}>{ &message.body }</p>
        }
    } else {
        html! {
            <>
                if !message.body.is_empty() {
                    <Body
                        text={message.body.clone()}
                        mentions={message.mentions().to_vec()}
                        my_user_id={me}
                        member_ids={(*props.member_ids).clone()}
                        on_open_direct={open_direct}
                    />
                }
                if let Some(failure) = &props.ai_failed {
                    <p class="ai-failed">{ failure.sentence() }</p>
                }
            </>
        }
    };

    // A long press opens the menu on a touch screen (#236), where there is
    // no pointer to hover over ⋯ with. Android Chrome reports one as a
    // context menu; iPhone Safari never does, and there ⋯ is the way in.
    // Not on a link, whose own menu (open, copy the address) is the
    // browser's, and never for a mouse's right-click.
    let on_long_press = {
        let menu_open = menu_open.clone();
        let menu_style = menu_style.clone();
        let article_ref = article_ref.clone();
        let actions_button = actions_button.clone();
        Callback::from(move |event: MouseEvent| {
            let on_link = event
                .target()
                .and_then(|target| target.dyn_into::<web_sys::Element>().ok())
                .and_then(|element| element.closest("a[href]").ok().flatten())
                .is_some();
            if on_link || *menu_open || !popup::touch_only() {
                return;
            }
            event.prevent_default();
            menu_style.set(placed(
                actions_button.cast::<web_sys::Element>().as_ref(),
                &article_ref,
            ));
            menu_open.set(true);
        })
    };

    html! {
        <article
            ref={article_ref}
            id={format!("m-{id}")}
            oncontextmenu={on_long_press}
            class={classes!(
                "bubble",
                mine.then_some("is-mine"),
                (!acked).then_some("is-pending"),
                props.failed.is_some().then_some("is-failed"),
                message.call.is_some().then_some("is-call"),
                emoji_size.is_some().then_some("is-emoji-only"),
                media_only.then_some("is-media-only"),
                sticker.is_some().then_some("is-chat-sticker"),
                round.is_some().then_some("is-round-video"),
            )}
            ondblclick={on_double}
        >
            if props.shows_sender {
                <span class="sender">
                    <Avatar
                        title={name_of(&props.names, message.sender_id)}
                        user_id={Some(message.sender_id)}
                        version={props.sender_avatar_version}
                        size={18}
                    />
                    { name_of(&props.names, message.sender_id) }
                </span>
            }
            { quote.unwrap_or_default() }
            if let Some(sticker) = sticker {
                <StickerTile
                    attachment={sticker}
                    on_open={props.on_action.reform(Action::OpenSticker)}
                />
            } else if let Some(round) = round {
                <RoundVideoTile
                    attachment={round}
                    my_user_id={me}
                    {mine}
                    sending={!acked && props.failed.is_none()}
                    on_open={props.on_action.reform(move |attachment| Action::OpenViewer { items: vec![attachment], index: 0, sent_at })}
                    transcribing={transcribing.clone()}
                />
            } else if !message.attachments().is_empty() {
                <AttachmentStack
                    attachments={message.attachments().to_vec()}
                    mine={mine && !media_only}
                    on_open={props.on_action.reform(move |(items, index)| Action::OpenViewer { items, index, sent_at })}
                    on_notice={props.on_action.reform(Action::Fail)}
                    {transcribing}
                    my_user_id={me}
                />
            }
            { body }
            if message.poll.is_some() {
                <PollView
                    message={message.clone()}
                    my_user_id={me}
                    member_count={props.member_count}
                    names={(*props.names).clone()}
                    blocked={(*props.blocked).clone()}
                    on_vote={props.on_action.reform(move |option_id| Action::Vote { chat_id, message_id: id, option_id })}
                    on_unvote={props.on_action.reform(move |_| Action::Unvote { chat_id, message_id: id })}
                    on_close={props.on_action.reform(move |_| Action::ClosePoll { chat_id, message_id: id })}
                />
            }
            { chip_row.unwrap_or_default() }
            if let Some(count) = message.reply_count.filter(|_| !props.in_thread) {
                <button class="thread-chip" onclick={emit(Action::OpenThread { chat_id, message_id: id })}
                        aria-label={tn("%lld replies", count)} title={t("Opens the thread")}>
                    { format!("↩ {} ›", tn("%lld replies", count)) }
                </button>
            }
            <div class="bubble-foot">
                { meta }
                <button ref={actions_button} class="more" aria-label={t("Message actions")} aria-haspopup="menu" onclick={toggle_menu}>{ "⋯" }</button>
            </div>
            { menu.unwrap_or_default() }
            { reactors.unwrap_or_default() }
            { picker.unwrap_or_default() }
        </article>
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wasm_bindgen_test::*;

    /// The ported wording, through the web's own model type — the full
    /// table is pinned in fc_text::call_record against the Swift tests.
    #[wasm_bindgen_test]
    fn a_call_record_reads_the_way_the_apps_word_it() {
        let call = |outcome: &str, seconds: Option<i64>, video: bool| Call {
            outcome: outcome.into(),
            duration_secs: seconds,
            video,
        };
        assert_eq!(
            call_record_line(&call("completed", Some(222), false), true),
            "Voice call · 3:42"
        );
        assert_eq!(
            call_record_line(&call("missed", None, false), true),
            "No answer"
        );
        assert_eq!(
            call_record_line(&call("missed", None, true), false),
            "Missed video call"
        );
    }

    use crate::model::Reaction;
    use fc_text::emoji::QUICK_REACTIONS;
    use std::cell::RefCell;
    use std::rc::Rc;
    use wasm_bindgen::JsCast;
    use web_sys::{Element, HtmlElement};

    const ME: i64 = 7;
    const ANNA: i64 = 9;

    fn message(id: i64, sender: i64, body: &str) -> Message {
        Message {
            id,
            chat_id: 42,
            sender_id: sender,
            client_msg_id: Some(format!("c{id}")),
            body: body.into(),
            created_at: if id == 0 {
                String::new()
            } else {
                "2026-09-10T10:00:00Z".into()
            },
            ..Message::default()
        }
    }

    fn props(message: Message, actions: Rc<RefCell<Vec<Action>>>) -> BubbleProps {
        BubbleProps {
            message,
            my_user_id: ME,
            calls_enabled: false,
            video_calls_enabled: false,
            names: Rc::new(HashMap::from([(ANNA, "Anna".to_string())])),
            blocked: Rc::new(HashSet::new()),
            hidden: false,
            quote_revealed: false,
            parent_revealed: false,
            quote_round: false,
            quote_animation: false,
            shows_sender: true,
            run_end: true,
            seen: false,
            awaited: false,
            ai_failed: None,
            failed: None,
            chat_kind: "family".into(),
            assistant_user_id: Some(2),
            in_thread: false,
            can_reply: true,
            member_count: 3,
            member_ids: Rc::new(HashSet::from([ANNA])),
            on_action: Callback::from(move |action: Action| actions.borrow_mut().push(action)),
            on_reply: Callback::noop(),
            on_edit: Callback::noop(),
            on_report: Callback::noop(),
            on_report_assistant: Callback::noop(),
            on_add_fact: None,
            on_jump: Callback::noop(),
            transcription: None,
            transcripts: Default::default(),
            sender_avatar_version: 0,
        }
    }

    async fn render(props: BubbleProps) -> (Element, yew::AppHandle<Bubble>) {
        let document = web_sys::window().unwrap().document().unwrap();
        let root = document.create_element("div").unwrap();
        document.body().unwrap().append_child(&root).unwrap();
        let handle = yew::Renderer::<Bubble>::with_root_and_props(root.clone(), props).render();
        gloo_timers::future::TimeoutFuture::new(20).await;
        (root, handle)
    }

    fn text(root: &Element) -> String {
        root.text_content().unwrap_or_default()
    }

    /// Delivered, on its way, and not sent: three bubbles that must not look
    /// alike — and the failed one can be tried again or given up.
    #[wasm_bindgen_test]
    async fn a_bubble_says_whether_it_was_delivered() {
        let actions = Rc::new(RefCell::new(Vec::new()));

        let (root, handle) = render(props(message(101, ME, "delivered"), actions.clone())).await;
        assert!(!text(&root).contains("Sending"), "{}", text(&root));
        handle.destroy();
        root.remove();

        let (root, handle) = render(props(message(0, ME, "on its way"), actions.clone())).await;
        assert!(text(&root).contains("Sending…"), "{}", text(&root));
        assert!(root.query_selector(".bubble.is-pending").unwrap().is_some());
        handle.destroy();
        root.remove();

        let mut failed = props(message(0, ME, "refused"), actions.clone());
        failed.failed = Some("Not sent: blocked.".into());
        let (root, handle) = render(failed).await;
        assert!(text(&root).contains("Not sent: blocked."));
        let buttons = root.query_selector_all(".send-failed button").unwrap();
        buttons
            .item(0)
            .unwrap()
            .dyn_into::<HtmlElement>()
            .unwrap()
            .click();
        buttons
            .item(1)
            .unwrap()
            .dyn_into::<HtmlElement>()
            .unwrap()
            .click();
        assert_eq!(
            *actions.borrow(),
            vec![Action::Retry("c0".into()), Action::Discard("c0".into())]
        );
        handle.destroy();
        root.remove();
    }

    /// A hidden row draws the placeholder and the time and NOTHING else —
    /// no name, no words, no chips — and one click asks to reveal it.
    #[wasm_bindgen_test]
    async fn a_hidden_row_shows_nothing_of_its_sender() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut blocked = message(101, ANNA, "something unkind");
        blocked.reactions = Some(vec![Reaction {
            user_id: ME,
            emoji: "👍".into(),
        }]);
        let mut hidden = props(blocked, actions.clone());
        hidden.hidden = true;
        let (root, handle) = render(hidden).await;
        let shown = text(&root);
        assert!(shown.contains("Hidden — blocked member"));
        assert!(
            !shown.contains("unkind") && !shown.contains("Anna") && !shown.contains("👍"),
            "{shown}"
        );
        root.query_selector("button")
            .unwrap()
            .unwrap()
            .dyn_into::<HtmlElement>()
            .unwrap()
            .click();
        assert_eq!(*actions.borrow(), vec![Action::Reveal { message_id: 101 }]);
        handle.destroy();
        root.remove();
    }

    /// Chips, the thread affordance, and a call record that never shows its
    /// English placeholder body.
    #[wasm_bindgen_test]
    async fn chips_the_thread_chip_and_a_call_record_draw() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut answered = message(101, ANNA, "Dinner?");
        answered.reactions = Some(vec![
            Reaction {
                user_id: ANNA,
                emoji: "👍".into(),
            },
            Reaction {
                user_id: ME,
                emoji: "👍".into(),
            },
        ]);
        answered.reply_count = Some(2);
        let (root, handle) = render(props(answered, actions.clone())).await;
        let chip = root
            .query_selector(".chip.is-mine")
            .unwrap()
            .expect("my chip");
        assert!(chip.text_content().unwrap_or_default().contains('2'));
        assert!(text(&root).contains("2 replies"));
        root.query_selector(".thread-chip")
            .unwrap()
            .unwrap()
            .dyn_into::<HtmlElement>()
            .unwrap()
            .click();
        assert_eq!(
            actions.borrow().last(),
            Some(&Action::OpenThread {
                chat_id: 42,
                message_id: 101
            })
        );
        handle.destroy();
        root.remove();

        let mut record = message(102, ANNA, "Missed voice call");
        record.call = Some(Call {
            outcome: "completed".into(),
            duration_secs: Some(65),
            video: false,
        });
        let (root, handle) = render(props(record, actions.clone())).await;
        assert!(text(&root).contains("Voice call · 1:05"));
        assert!(
            !text(&root).contains("Missed"),
            "the placeholder body is never shown"
        );
        handle.destroy();
        root.remove();
    }

    /// A sticker is drawn WITHOUT a bubble, in its own fixed box, from the
    /// original bytes — never as a photo tile — and a click asks to show it
    /// larger. The same attachment without the flag is the photo it always
    /// was: that is what an older server, or an ordinary send, leaves it as.
    #[wasm_bindgen_test]
    async fn a_sticker_draws_bare_and_a_plain_photo_draws_as_before() {
        use crate::model::Attachment;
        let actions = Rc::new(RefCell::new(Vec::new()));
        let picture = |sticker: bool| Attachment {
            id: 90,
            kind: "photo".into(),
            mime: Some("image/webp".into()),
            size: Some(18_234),
            width: Some(512),
            height: Some(256),
            // True by inheritance, as dedup can make it: still no preview
            // is asked for.
            has_preview: true,
            sticker,
            ..Attachment::default()
        };
        let mut sent = message(101, ANNA, "");
        sent.attachments = Some(vec![picture(true)]);
        let (root, handle) = render(props(sent, actions.clone())).await;
        assert!(root
            .query_selector(".bubble.is-chat-sticker")
            .unwrap()
            .is_some());
        let tile = root
            .query_selector(".chat-sticker")
            .unwrap()
            .expect("the sticker's own box")
            .dyn_into::<HtmlElement>()
            .unwrap();
        assert!(
            root.query_selector(".tile").unwrap().is_none(),
            "not a photo tile"
        );
        let style = tile.get_attribute("style").unwrap_or_default();
        assert!(
            style.contains("width:160px") && style.contains("height:160px"),
            "one fixed box, whatever the picture's own size: {style}"
        );
        tile.click();
        assert_eq!(*actions.borrow(), vec![Action::OpenSticker(picture(true))]);
        handle.destroy();
        root.remove();

        let mut photo = message(102, ANNA, "");
        photo.attachments = Some(vec![picture(false)]);
        let (root, handle) = render(props(photo, actions.clone())).await;
        assert!(root
            .query_selector(".bubble.is-chat-sticker")
            .unwrap()
            .is_none());
        assert!(root.query_selector(".chat-sticker").unwrap().is_none());
        assert!(
            root.query_selector(".tile").unwrap().is_some(),
            "the photo it always was"
        );
        handle.destroy();
        root.remove();

        // A blocked member's sticker is hidden like any message of theirs:
        // the placeholder, and no picture.
        let mut blocked = message(103, ANNA, "");
        blocked.attachments = Some(vec![picture(true)]);
        let mut hidden = props(blocked, actions.clone());
        hidden.hidden = true;
        let (root, handle) = render(hidden).await;
        assert!(root.query_selector(".chat-sticker").unwrap().is_none());
        assert!(text(&root).contains("Hidden — blocked member"));
        handle.destroy();
        root.remove();
    }

    /// A menu item that ACTS closes the menu — found end to end: after
    /// "Block" the menu stayed open under the hidden row, and after a reveal
    /// the next "⋯" merely closed it again.
    #[wasm_bindgen_test]
    async fn choosing_from_the_menu_closes_it() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let (root, handle) = render(props(message(101, ANNA, "Dinner?"), actions.clone())).await;
        let click = |selector: &str| {
            root.query_selector(selector)
                .unwrap()
                .unwrap_or_else(|| panic!("{selector}"))
                .dyn_into::<HtmlElement>()
                .unwrap()
                .click();
        };
        for item in [".menu-emoji", ".menu .danger:last-child"] {
            click(".more");
            gloo_timers::future::TimeoutFuture::new(20).await;
            click(item);
            gloo_timers::future::TimeoutFuture::new(20).await;
            assert!(
                root.query_selector(".menu").unwrap().is_none(),
                "{item} left the menu open"
            );
        }
        assert!(matches!(actions.borrow()[0], Action::React { .. }));
        assert_eq!(
            actions.borrow()[1],
            Action::Block {
                user_id: ANNA,
                blocked: true
            }
        );
        handle.destroy();
        root.remove();
    }

    /// Double-click is the heart.
    #[wasm_bindgen_test]
    async fn a_double_click_sends_the_heart() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let (root, handle) = render(props(message(101, ANNA, "Dinner?"), actions.clone())).await;
        let bubble = root.query_selector("article").unwrap().unwrap();
        let event = web_sys::MouseEvent::new("dblclick").unwrap();
        bubble.dispatch_event(&event).unwrap();
        assert_eq!(
            *actions.borrow(),
            vec![Action::React {
                chat_id: 42,
                message_id: 101,
                emoji: HEART.to_string()
            }]
        );
        handle.destroy();
        root.remove();
    }

    fn click(root: &Element, selector: &str) {
        root.query_selector(selector)
            .unwrap()
            .unwrap_or_else(|| panic!("{selector} is on the page"))
            .dyn_into::<HtmlElement>()
            .unwrap()
            .click();
    }

    fn click_text(root: &Element, selector: &str, label: &str) {
        let found = root.query_selector_all(selector).unwrap();
        for index in 0..found.length() {
            let element = found.item(index).unwrap();
            if element.text_content().unwrap_or_default().trim() == label {
                element.dyn_into::<HtmlElement>().unwrap().click();
                return;
            }
        }
        panic!("no {selector} reading {label:?}");
    }

    fn labels(root: &Element, selector: &str) -> Vec<String> {
        let found = root.query_selector_all(selector).unwrap();
        (0..found.length())
            .map(|index| {
                found
                    .item(index)
                    .unwrap()
                    .text_content()
                    .unwrap_or_default()
                    .trim()
                    .to_string()
            })
            .collect()
    }

    async fn settle() {
        gloo_timers::future::TimeoutFuture::new(20).await;
    }

    fn key(target: &Element, name: &str) {
        let init = web_sys::KeyboardEventInit::new();
        init.set_key(name);
        init.set_bubbles(true);
        init.set_cancelable(true);
        let event =
            web_sys::KeyboardEvent::new_with_keyboard_event_init_dict("keydown", &init).unwrap();
        target.dispatch_event(&event).unwrap();
    }

    fn focused() -> Element {
        web_sys::window()
            .unwrap()
            .document()
            .unwrap()
            .active_element()
            .unwrap()
    }

    /// The menu from the keyboard (#236): opened, it has the focus on its
    /// first item; the arrows walk it and wrap; Escape closes it and gives
    /// the focus back to ⋯.
    #[wasm_bindgen_test]
    async fn the_menu_takes_the_focus_walks_with_the_arrows_and_escape_gives_it_back() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let (root, handle) = render(props(message(101, ANNA, "Dinner?"), actions)).await;

        click(&root, ".more");
        settle().await;
        let items = root.query_selector_all(".menu [role=menuitem]").unwrap();
        let first = items.item(0).unwrap().dyn_into::<Element>().unwrap();
        let second = items.item(1).unwrap().dyn_into::<Element>().unwrap();
        let last = items
            .item(items.length() - 1)
            .unwrap()
            .dyn_into::<Element>()
            .unwrap();
        assert_eq!(focused(), first, "the first item has the focus");

        key(&focused(), "ArrowDown");
        assert_eq!(focused(), second);
        key(&focused(), "ArrowUp");
        key(&focused(), "ArrowUp");
        assert_eq!(focused(), last, "up from the first goes round to the last");

        key(&focused(), "Escape");
        settle().await;
        assert!(
            root.query_selector(".menu").unwrap().is_none(),
            "Escape closes it"
        );
        assert_eq!(
            focused(),
            root.query_selector(".more").unwrap().unwrap(),
            "and the focus is back on ⋯"
        );
        handle.destroy();
        root.remove();
    }

    /// A click or a tap outside closes the menu and "Who reacted" (#236).
    #[wasm_bindgen_test]
    async fn a_click_outside_closes_the_menu_and_who_reacted() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut reacted = message(101, ANNA, "Dinner?");
        reacted.reactions = Some(vec![Reaction {
            user_id: ME,
            emoji: QUICK_REACTIONS[0].to_string(),
        }]);
        let (root, handle) = render(props(reacted, actions.clone())).await;

        click(&root, ".more");
        settle().await;
        click(&root, ".menu-backdrop");
        settle().await;
        assert!(root.query_selector(".menu").unwrap().is_none());

        click(&root, ".chip.is-mine");
        settle().await;
        assert!(root.query_selector(".popover").unwrap().is_some());
        key(&focused(), "Escape");
        settle().await;
        assert!(
            root.query_selector(".popover").unwrap().is_none(),
            "Escape closes it"
        );
        click(&root, ".chip.is-mine");
        settle().await;
        click(&root, ".menu-backdrop");
        settle().await;
        assert!(
            root.query_selector(".popover").unwrap().is_none(),
            "so does a click outside"
        );
        assert!(
            actions.borrow().is_empty(),
            "and neither does anything else"
        );
        handle.destroy();
        root.remove();
    }

    /// A reply's quote is a keyboard stop, and Enter jumps to the original
    /// as a click does (#236).
    #[wasm_bindgen_test]
    async fn enter_on_a_quote_jumps_to_what_it_answers() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut reply = message(102, ANNA, "Yes");
        reply.reply_to = Some(crate::model::ReplyTo {
            message_id: 77,
            sender_id: ME,
            excerpt: "Dinner?".into(),
            parent: None,
        });
        let jumps = Rc::new(RefCell::new(Vec::new()));
        let mut with_jump = props(reply, actions);
        with_jump.on_jump = {
            let jumps = jumps.clone();
            Callback::from(move |id: i64| jumps.borrow_mut().push(id))
        };
        let (root, handle) = render(with_jump).await;

        let quote = root.query_selector(".quote").unwrap().unwrap();
        assert_eq!(quote.get_attribute("tabindex").as_deref(), Some("0"));
        key(&quote, "Enter");
        key(&quote, " ");
        assert_eq!(*jumps.borrow(), vec![77, 77]);
        handle.destroy();
        root.remove();
    }

    /// One pair of words for a failed message, under it and in its menu
    /// (#236).
    #[wasm_bindgen_test]
    async fn a_failed_message_says_try_again_and_delete_in_both_places() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut failed = props(message(0, ME, "lost"), actions);
        failed.failed = Some("Not sent.".into());
        let (root, handle) = render(failed).await;

        assert_eq!(
            labels(&root, ".send-failed button"),
            ["Try Again", "Delete"]
        );
        click(&root, ".more");
        settle().await;
        let menu = labels(&root, ".menu [role=menuitem]");
        assert!(
            menu.contains(&"Try Again".to_string()) && menu.contains(&"Delete".to_string()),
            "{menu:?}"
        );
        handle.destroy();
        root.remove();
    }

    /// The quick row adds the reader's habits to the six (#135, #152): the
    /// emoji used last, then the most used, then my reaction when it is
    /// none of those. Setting one from the row counts; taking mine off and
    /// one of the six do not.
    #[wasm_bindgen_test]
    async fn the_quick_row_adds_my_habits_and_counts_what_i_set() {
        let storage = web_sys::window().unwrap().local_storage().unwrap().unwrap();
        let key = format!("fc.reaction.usage.{ME}");
        storage
            .set_item(&key, r#"[["🔥",1],["🎉",5],["🚀",2]]"#)
            .unwrap();
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut reacted = message(101, ANNA, "Dinner?");
        reacted.reactions = Some(vec![Reaction {
            user_id: ME,
            emoji: "👀".into(),
        }]);
        let (root, handle) = render(props(reacted, actions.clone())).await;

        click(&root, ".more");
        settle().await;
        let mut wanted: Vec<String> = QUICK_REACTIONS.iter().map(|e| e.to_string()).collect();
        wanted.extend(["🔥", "🎉", "🚀", "👀"].map(String::from));
        assert_eq!(labels(&root, ".menu-emoji"), wanted);
        assert_eq!(labels(&root, ".menu-emoji.is-mine"), vec!["👀"]);

        // Taking mine off is not a use, and neither is one of the six.
        click(&root, ".menu-emoji.is-mine");
        settle().await;
        click(&root, ".more");
        settle().await;
        click_text(&root, ".menu-emoji", QUICK_REACTIONS[0]);
        settle().await;
        assert_eq!(
            storage.get_item(&key).unwrap().as_deref(),
            Some(r#"[["🔥",1],["🎉",5],["🚀",2]]"#),
            "nothing was counted, so nothing was written"
        );

        // Setting one is: it moves to the front with one more.
        click(&root, ".more");
        settle().await;
        click_text(&root, ".menu-emoji", "🚀");
        settle().await;
        assert_eq!(
            storage.get_item(&key).unwrap().as_deref(),
            Some(r#"[["🚀",3],["🔥",1],["🎉",5]]"#)
        );
        assert_eq!(
            crate::session::reaction_extras(ME),
            vec!["🚀", "🎉", "🔥"],
            "the last used, then the most used"
        );
        assert_eq!(
            actions.borrow().last(),
            Some(&Action::React {
                chat_id: 42,
                message_id: 101,
                emoji: "🚀".into()
            })
        );

        // Sign-out takes the record with the recents.
        crate::session::clear();
        assert_eq!(storage.get_item(&key).unwrap(), None);
        assert!(crate::session::reaction_extras(ME).is_empty());
        handle.destroy();
        root.remove();
    }

    /// The menu and the picker TOGGLE — choosing the emoji that is already
    /// mine takes it off, the Mac's `toggleReaction` — while a chip never
    /// removes: mine shows who reacted, somebody else's joins.
    #[wasm_bindgen_test]
    async fn the_menu_toggles_my_reaction_and_my_chip_shows_who_reacted() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut reacted = message(101, ANNA, "Dinner?");
        let mine = QUICK_REACTIONS[0].to_string();
        let theirs = QUICK_REACTIONS[1].to_string();
        reacted.reactions = Some(vec![
            Reaction {
                user_id: ME,
                emoji: mine.clone(),
            },
            Reaction {
                user_id: ANNA,
                emoji: theirs.clone(),
            },
        ]);
        let (root, handle) = render(props(reacted, actions.clone())).await;

        click(&root, ".more");
        settle().await;
        click(&root, ".menu-emoji.is-mine");
        settle().await;
        click(&root, ".more");
        settle().await;
        click_text(&root, ".menu-emoji", &theirs);
        settle().await;
        assert_eq!(
            *actions.borrow(),
            vec![
                Action::Unreact {
                    chat_id: 42,
                    message_id: 101
                },
                Action::React {
                    chat_id: 42,
                    message_id: 101,
                    emoji: theirs.clone()
                },
            ]
        );

        actions.borrow_mut().clear();
        click(&root, ".chip.is-mine");
        settle().await;
        assert!(actions.borrow().is_empty(), "my chip takes nothing away");
        assert!(
            root.query_selector(".popover").unwrap().is_some(),
            "it shows who reacted"
        );
        click_text(&root, ".chip:not(.is-mine)", &theirs);
        settle().await;
        assert_eq!(
            *actions.borrow(),
            vec![Action::React {
                chat_id: 42,
                message_id: 101,
                emoji: theirs
            }]
        );
        handle.destroy();
        root.remove();
    }

    /// "Add to Family Facts" (#171): the reader's own words, for a member
    /// who may add a fact — heard with the words, the menu closed behind it
    /// — and on nothing else: not without the callback (a member who may
    /// not add, or a thread), not on somebody else's message (#262), not on
    /// a voice note, a call's record or a body of nothing but space.
    #[wasm_bindgen_test]
    async fn add_to_family_facts_is_offered_on_words_for_somebody_who_may_add() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let heard = Rc::new(RefCell::new(Vec::<String>::new()));
        let adding = |message: Message| {
            let mut offered = props(message, actions.clone());
            let heard = heard.clone();
            offered.on_add_fact = Some(Callback::from(move |body: String| {
                heard.borrow_mut().push(body)
            }));
            offered
        };
        const ITEM: &str = "Add to Family Facts";

        let (root, handle) = render(adding(message(101, ME, "Mia is allergic to peanuts."))).await;
        click(&root, ".more");
        settle().await;
        assert!(
            labels(&root, ".menu [role=menuitem]").contains(&ITEM.to_string()),
            "{:?}",
            labels(&root, ".menu [role=menuitem]")
        );
        click_text(&root, ".menu [role=menuitem]", ITEM);
        settle().await;
        assert_eq!(
            *heard.borrow(),
            vec!["Mia is allergic to peanuts.".to_string()]
        );
        assert!(
            root.query_selector(".menu").unwrap().is_none(),
            "the menu closed"
        );
        handle.destroy();
        root.remove();

        let mut voice = message(102, ME, "");
        voice.attachments = Some(vec![recording(34, "audio/mp4")]);
        let mut call = message(103, ME, "Voice call");
        call.call = Some(Call {
            outcome: "completed".into(),
            duration_secs: Some(60),
            video: false,
        });
        for (why, not_offered) in [
            (
                "nobody to hear it",
                props(message(104, ME, "words"), actions.clone()),
            ),
            (
                "somebody else's words",
                adding(message(106, ANNA, "Mia is allergic to peanuts.")),
            ),
            ("a voice note", adding(voice)),
            ("a call's record", adding(call)),
            ("only space", adding(message(105, ME, " \n "))),
        ] {
            let (root, handle) = render(not_offered).await;
            if root.query_selector(".more").unwrap().is_some() {
                click(&root, ".more");
                settle().await;
            }
            assert!(
                !labels(&root, ".menu [role=menuitem]").contains(&ITEM.to_string()),
                "{why}"
            );
            handle.destroy();
            root.remove();
        }
        assert_eq!(heard.borrow().len(), 1);
    }

    /// A hidden row's menu offers Report and Unblock and NOTHING else —
    /// Copy would put the hidden words on the clipboard.
    #[wasm_bindgen_test]
    async fn a_hidden_row_offers_report_and_unblock_only() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let reported = Rc::new(RefCell::new(Vec::new()));
        let mut hidden = props(message(101, ANNA, "something unkind"), actions.clone());
        hidden.hidden = true;
        hidden.blocked = Rc::new(HashSet::from([ANNA]));
        hidden.on_report = {
            let reported = reported.clone();
            Callback::from(move |target: (i64, Option<i64>)| reported.borrow_mut().push(target))
        };
        let (root, handle) = render(hidden).await;

        click(&root, ".more");
        settle().await;
        assert_eq!(
            labels(&root, ".menu [role=menuitem]"),
            vec!["Report…", "Unblock"]
        );
        click_text(&root, ".menu [role=menuitem]", "Report…");
        settle().await;
        assert_eq!(*reported.borrow(), vec![(ANNA, Some(101))]);
        click(&root, ".more");
        settle().await;
        click_text(&root, ".menu [role=menuitem]", "Unblock");
        settle().await;
        assert_eq!(
            *actions.borrow(),
            vec![Action::Block {
                user_id: ANNA,
                blocked: false
            }]
        );
        assert!(!text(&root).contains("unkind"));
        handle.destroy();
        root.remove();
    }

    /// THE ASSISTANT'S REPLY gets one Safety row, and it is a different one:
    /// "Report This Reply…", which goes to the people who run the server
    /// rather than to the family owner, and NO Block — the assistant is not
    /// a member, so blocking it would name a non-member and the server would
    /// refuse (docs/protocol.md, "Reporting the assistant").
    #[wasm_bindgen_test]
    async fn an_assistant_reply_offers_its_own_report_and_no_block() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let reported = Rc::new(RefCell::new(Vec::new()));
        let member_reports = Rc::new(RefCell::new(Vec::new()));
        // Sender 2 is the assistant in these fixtures (`assistant_user_id`).
        let mut reply = props(
            message(101, 2, "Your grandmother was born in 1812."),
            actions.clone(),
        );
        reply.on_report_assistant = {
            let reported = reported.clone();
            Callback::from(move |message_id: i64| reported.borrow_mut().push(message_id))
        };
        reply.on_report = {
            let member_reports = member_reports.clone();
            Callback::from(move |target: (i64, Option<i64>)| {
                member_reports.borrow_mut().push(target)
            })
        };
        let (root, handle) = render(reply).await;

        click(&root, ".more");
        settle().await;
        let rows = labels(&root, ".menu [role=menuitem]");
        assert!(
            rows.contains(&"Report This Reply…".to_string()),
            "the assistant's own row is missing: {rows:?}"
        );
        assert!(
            !rows.contains(&"Report…".to_string()),
            "the MEMBER report must not be offered for a model: {rows:?}"
        );
        assert!(
            !rows.iter().any(|row| row == "Block" || row == "Unblock"),
            "there is nothing to block: {rows:?}"
        );

        click_text(&root, ".menu [role=menuitem]", "Report This Reply…");
        settle().await;
        assert_eq!(*reported.borrow(), vec![101], "it names the reply, by id");
        assert!(
            member_reports.borrow().is_empty(),
            "the member path must not have been rung"
        );
        assert!(
            actions.borrow().is_empty(),
            "the dialog asks for a reason first; nothing is sent from the menu"
        );
        handle.destroy();
        root.remove();
    }

    /// Each level of a hidden quote is its own reveal, asked of the app —
    /// which holds it, so it outlives this bubble being drawn again.
    #[wasm_bindgen_test]
    async fn each_level_of_a_hidden_quote_reveals_on_its_own() {
        use crate::model::{ReplyParent, ReplyTo};
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut reply = message(101, ME, "no");
        reply.reply_to = Some(ReplyTo {
            message_id: 100,
            sender_id: ANNA,
            excerpt: "the quote".into(),
            parent: Some(ReplyParent {
                message_id: 99,
                sender_id: ANNA,
                excerpt: "the parent".into(),
            }),
        });
        let mut quoted = props(reply, actions.clone());
        quoted.blocked = Rc::new(HashSet::from([ANNA]));
        let (root, handle) = render(quoted.clone_for_test()).await;
        assert!(!text(&root).contains("the quote") && !text(&root).contains("the parent"));
        click_text(&root, ".quote button", "Replying to a hidden message");
        click_text(&root, ".quote button", "which replied to a hidden message");
        assert_eq!(
            *actions.borrow(),
            vec![
                Action::RevealQuote {
                    message_id: 101,
                    level: 0
                },
                Action::RevealQuote {
                    message_id: 101,
                    level: 1
                },
            ]
        );
        handle.destroy();
        root.remove();

        let mut revealed = quoted;
        revealed.quote_revealed = true;
        let (root, handle) = render(revealed).await;
        assert!(text(&root).contains("the quote"), "{}", text(&root));
        assert!(
            !text(&root).contains("the parent"),
            "the parent is its own reveal"
        );
        handle.destroy();
        root.remove();
    }

    /// "EDIT" IS NEVER OFFERED ON A STICKER — its author's own included,
    /// and by the rule itself rather than by a sticker having no words: one
    /// that arrived WITH a body is still not editable. Everything else a
    /// message can have done to it is still there, and the same message of
    /// mine without the flag — a photo with a caption — is edited as ever.
    #[wasm_bindgen_test]
    async fn edit_is_never_offered_on_a_sticker() {
        use crate::model::Attachment;
        let actions = Rc::new(RefCell::new(Vec::new()));
        let picture = |sticker: bool| Attachment {
            id: 90,
            kind: "photo".into(),
            mime: Some("image/webp".into()),
            sticker,
            ..Attachment::default()
        };
        let menu = |body: &'static str, sticker: bool| {
            let actions = actions.clone();
            async move {
                let mut mine = message(101, ME, body);
                mine.attachments = Some(vec![picture(sticker)]);
                let (root, handle) = render(props(mine, actions)).await;
                click(&root, ".more");
                settle().await;
                let rows = labels(&root, ".menu [role=menuitem]");
                handle.destroy();
                root.remove();
                rows
            }
        };
        for body in ["", "words a sticker should never have"] {
            let rows = menu(body, true).await;
            assert!(!rows.contains(&"Edit".to_string()), "{body:?}: {rows:?}");
            assert!(rows.contains(&"Reply".to_string()), "{rows:?}");
        }
        let captioned = menu("a caption", false).await;
        assert!(captioned.contains(&"Edit".to_string()), "{captioned:?}");
    }

    /// Where Reply would do nothing — the open-polls list has no composer —
    /// it is not offered.
    #[wasm_bindgen_test]
    async fn reply_is_offered_only_where_it_does_something() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let (root, handle) = render(props(message(101, ANNA, "Dinner?"), actions.clone())).await;
        click(&root, ".more");
        settle().await;
        assert!(labels(&root, ".menu [role=menuitem]").contains(&"Reply".to_string()));
        handle.destroy();
        root.remove();

        let mut no_reply = props(message(101, ANNA, "Dinner?"), actions);
        no_reply.can_reply = false;
        let (root, handle) = render(no_reply).await;
        click(&root, ".more");
        settle().await;
        assert!(!labels(&root, ".menu [role=menuitem]").contains(&"Reply".to_string()));
        handle.destroy();
        root.remove();
    }

    /// A failed answer says WHICH failure it was — in the row still waiting
    /// for words and under a partial answer alike: the provider's refusal
    /// says to put it another way, and every other failure keeps "ask
    /// again" (docs/protocol.md, "The assistant").
    #[wasm_bindgen_test]
    async fn a_failed_answer_says_whether_the_provider_refused_it() {
        const ASK_AGAIN: &str = "Couldn't answer that. Ask again.";
        const REFUSED: &str = "The assistant's provider refused that. Try putting it another way.";
        let failed_line = |root: &Element| labels(root, ".ai-failed");

        // A paid family's month used up names the day it renews.
        let spent = AiFailure::AllowanceUsed {
            renews_at: Some("2026-12-01T00:00:00Z".into()),
        };
        let spent_says = spent.sentence();
        for (failure, says, never) in [
            (AiFailure::Failed, ASK_AGAIN, REFUSED),
            (AiFailure::Refused, REFUSED, ASK_AGAIN),
            (spent, spent_says.as_str(), ASK_AGAIN),
        ] {
            // Still waiting for its first word: the streaming row.
            let mut waiting = props(message(101, 2, ""), Rc::new(RefCell::new(Vec::new())));
            waiting.chat_kind = "ai".into();
            waiting.awaited = true;
            waiting.ai_failed = Some(failure.clone());
            let (root, handle) = render(waiting).await;
            assert_eq!(failed_line(&root), vec![says.to_string()], "{failure:?}");
            assert!(!text(&root).contains(never), "{}", text(&root));
            assert!(root.query_selector(".awaiting").unwrap().is_none());
            handle.destroy();
            root.remove();

            // Stopped midway: the words that arrived, and the sentence under them.
            let mut partial = props(
                message(102, 2, "Half an"),
                Rc::new(RefCell::new(Vec::new())),
            );
            partial.chat_kind = "ai".into();
            partial.ai_failed = Some(failure.clone());
            let (root, handle) = render(partial).await;
            assert_eq!(failed_line(&root), vec![says.to_string()], "{failure:?}");
            assert!(text(&root).contains("Half an"), "{}", text(&root));
            handle.destroy();
            root.remove();
        }

        // Not failed: neither sentence.
        let mut fine = props(
            message(103, 2, "All of it."),
            Rc::new(RefCell::new(Vec::new())),
        );
        fine.chat_kind = "ai".into();
        let (root, handle) = render(fine).await;
        assert!(failed_line(&root).is_empty(), "{}", text(&root));
        handle.destroy();
        root.remove();
    }

    /// The sentence each failure says, and the reason each wire word is.
    #[wasm_bindgen_test]
    fn the_refusal_sentence_is_chosen_only_for_refused() {
        assert_eq!(
            AiFailure::from_reason(Some("refused"), None).sentence(),
            "The assistant's provider refused that. Try putting it another way."
        );
        for absent in [None, Some("rate_limited"), Some(""), Some("Refused")] {
            assert_eq!(
                AiFailure::from_reason(absent, None).sentence(),
                "Couldn't answer that. Ask again.",
                "{absent:?} reads as absent"
            );
        }
    }

    /// `"allowance_used"` says the month is used up and names the day it
    /// renews — the frame's `renews_at`, else the 1st of the next month, UTC
    /// — as its UTC calendar day, in the reader's language (docs/protocol.md,
    /// "Paid families").
    #[wasm_bindgen_test]
    fn a_used_allowance_names_the_day_it_renews() {
        const LEAD: &str = "This family has used this month’s assistant allowance. It renews on ";
        let now = js_sys::Date::now();
        let said =
            AiFailure::from_reason(Some("allowance_used"), Some("2026-12-01T00:00:00Z")).sentence();
        let day = crate::time::utc_day_in_sentence("2026-12-01T00:00:00Z", now);
        assert!(!day.is_empty() && !day.contains("2026-12"), "{day}");
        // Its UTC day, the 1st, wherever this machine is — never "30 November".
        assert!(day.contains('1') && !day.contains("30"), "{day}");
        assert_eq!(said, format!("{LEAD}{day}."));
        // Without a day from the frame, the month's own rule finds it.
        let next = fc_text::paid::next_month_utc(now);
        assert_eq!(
            AiFailure::from_reason(Some("allowance_used"), None).sentence(),
            format!("{LEAD}{}.", crate::time::utc_day_in_sentence(&next, now))
        );
        // A day beside any other reason means nothing.
        assert_eq!(
            AiFailure::from_reason(Some("refused"), Some("2026-12-01T00:00:00Z")),
            AiFailure::Refused
        );
    }

    fn recording(id: i64, mime: &str) -> crate::model::Attachment {
        crate::model::Attachment {
            id,
            kind: "audio".into(),
            mime: Some(mime.into()),
            size: Some(40_000),
            duration_ms: Some(4_000),
            ..Default::default()
        }
    }

    fn transcription(family_allows: bool) -> Transcription {
        Transcription {
            transcribe: true,
            max_bytes: Some(26_214_400),
            processor: Some("Microsoft — Azure OpenAI".into()),
            family_allows,
            on_review_consent: Callback::noop(),
        }
    }

    fn show_buttons(root: &Element) -> Vec<HtmlElement> {
        let found = root.query_selector_all(".transcript-action").unwrap();
        (0..found.length())
            .filter_map(|at| found.item(at))
            .filter_map(|node| node.dyn_into::<HtmlElement>().ok())
            .collect()
    }

    /// "SHOW TEXT" IS DRAWN BY THE RULE: under a voice note this member may
    /// ask about — their own anywhere; the other person's in a direct chat
    /// whatever the switch (2026-10-21); another member's in the family chat
    /// only with the owner's switch on — whether the server sends it as
    /// stored or this device supplies its sound (an Ogg file), and never on
    /// a server with no transcription deployment. Pressed, it asks for THAT
    /// attachment, with the metadata the device path needs.
    #[wasm_bindgen_test]
    async fn show_text_is_offered_by_the_rule_and_asks_for_its_attachment() {
        let with = |sender: i64, kind: &'static str, allows: bool, attachments| {
            let actions = Rc::new(RefCell::new(Vec::new()));
            let mut message = message(1338, sender, "");
            message.attachments = Some(attachments);
            let mut props = props(message, actions.clone());
            props.chat_kind = kind.into();
            props.transcription = Some(transcription(allows));
            (props, actions)
        };
        // (sender, chat, switch, offered)
        for (sender, kind, allows, offered) in [
            (ME, "direct", false, true),
            (ME, "family", false, true),
            (ANNA, "family", true, true),
            (ANNA, "family", false, false),
            (ANNA, "direct", true, true),
            (ANNA, "direct", false, true),
            // A group follows the direct chat's rule (2026-10-22, D4).
            (ANNA, "group", true, true),
            (ANNA, "group", false, true),
            (ME, "group", false, true),
            (2, "family", true, false),
            (2, "group", true, false),
        ] {
            let (props, _) = with(sender, kind, allows, vec![recording(34, "audio/mp4")]);
            let (root, handle) = render(props).await;
            assert_eq!(
                show_buttons(&root).len(),
                usize::from(offered),
                "sender {sender}, {kind}, switch {allows}"
            );
            handle.destroy();
            root.remove();
        }

        // In the assistant's chat nobody else's message is ever offered.
        let (mut props, _) = with(ANNA, "direct", true, vec![recording(34, "audio/mp4")]);
        props.chat_kind = "ai".into();
        let (root, handle) = render(props).await;
        assert!(show_buttons(&root).is_empty(), "the assistant's chat");
        handle.destroy();
        root.remove();

        // An Ogg file is offered too — this device supplies its sound —
        // and each button asks for its own recording.
        let (props, actions) = with(
            ME,
            "family",
            false,
            vec![recording(33, "audio/ogg"), recording(34, "audio/mp4")],
        );
        let (root, handle) = render(props).await;
        let buttons = show_buttons(&root);
        assert_eq!(buttons.len(), 2);
        assert_eq!(buttons[0].text_content().as_deref(), Some("Show Text"));
        buttons[1].click();
        buttons[0].click();
        let asked: Vec<(i64, i64, crate::model::Attachment)> = actions
            .borrow()
            .iter()
            .filter_map(|action| match action {
                Action::ShowTranscript {
                    chat_id,
                    message_id,
                    attachment,
                    ..
                } => Some((*chat_id, *message_id, attachment.clone())),
                _ => None,
            })
            .collect();
        assert_eq!(
            asked,
            vec![
                (42, 1338, recording(34, "audio/mp4")),
                (42, 1338, recording(33, "audio/ogg")),
            ]
        );
        handle.destroy();
        root.remove();

        // No transcription deployment: nothing offered at all.
        let (mut props, _) = with(ME, "family", true, vec![recording(34, "audio/mp4")]);
        props.transcription = None;
        let (root, handle) = render(props).await;
        assert!(show_buttons(&root).is_empty());
        assert!(root.query_selector(".transcript").unwrap().is_none());
        handle.destroy();
        root.remove();
    }

    /// Each state under the player: "Getting the text…"; the text, labelled
    /// as the recording's and keeping its own double-click; "No speech" for
    /// silence; a refusal with no retry; a transient failure with one.
    #[wasm_bindgen_test]
    async fn the_text_draws_under_the_player_in_each_state() {
        use fc_text::transcript::{Failure, State, Transcript};
        let drawn = |state: State| {
            let actions = Rc::new(RefCell::new(Vec::new()));
            let mut message = message(1338, ME, "");
            message.attachments = Some(vec![recording(34, "audio/mp4")]);
            let mut props = props(message, actions.clone());
            props.transcription = Some(transcription(false));
            props.transcripts = HashMap::from([(34, state)]);
            (props, actions)
        };

        let (props, _) = drawn(State::Asking);
        let (root, handle) = render(props).await;
        assert!(text(&root).contains("Getting the text…"));
        assert!(show_buttons(&root).is_empty(), "nothing to press meanwhile");
        handle.destroy();
        root.remove();

        let said = Transcript {
            text: "Dinner at seven".into(),
            language: Some("en".into()),
        };
        let (props, actions) = drawn(State::Shown(said.clone()));
        let (root, handle) = render(props).await;
        let block = root
            .query_selector(".transcript-text")
            .unwrap()
            .expect("the text");
        assert_eq!(
            block.get_attribute("aria-label").as_deref(),
            Some("Text of the recording")
        );
        assert_eq!(block.text_content().as_deref(), Some("Dinner at seven"));
        // Double-clicking a word to select it is not a heart.
        let event = web_sys::MouseEvent::new_with_mouse_event_init_dict("dblclick", &{
            let init = web_sys::MouseEventInit::new();
            init.set_bubbles(true);
            init
        })
        .unwrap();
        block
            .query_selector("p")
            .unwrap()
            .unwrap()
            .dispatch_event(&event)
            .unwrap();
        assert!(
            !actions
                .borrow()
                .iter()
                .any(|action| matches!(action, Action::React { .. })),
            "no heart"
        );
        let hide = show_buttons(&root);
        assert_eq!(hide.len(), 1);
        assert_eq!(hide[0].text_content().as_deref(), Some("Hide Text"));
        hide[0].click();
        assert!(actions
            .borrow()
            .iter()
            .any(|action| matches!(action, Action::HideTranscript { attachment_id: 34 })));
        handle.destroy();
        root.remove();

        let (props, _) = drawn(State::Hidden(said));
        let (root, handle) = render(props).await;
        assert!(!text(&root).contains("Dinner at seven"));
        assert_eq!(
            show_buttons(&root)[0].text_content().as_deref(),
            Some("Show Text")
        );
        handle.destroy();
        root.remove();

        let (props, _) = drawn(State::Shown(Transcript::default()));
        let (root, handle) = render(props).await;
        assert!(text(&root).contains("No speech"));
        assert!(root
            .query_selector(".transcript-failure")
            .unwrap()
            .is_none());
        handle.destroy();
        root.remove();

        let (props, _) = drawn(State::Failed(Failure::Refused));
        let (root, handle) = render(props).await;
        assert!(text(&root).contains("The assistant's provider refused this recording."));
        assert!(show_buttons(&root).is_empty(), "no retry for a refusal");
        handle.destroy();
        root.remove();

        let (props, _) = drawn(State::Failed(Failure::NotAvailable));
        let (root, handle) = render(props).await;
        assert!(text(&root).contains("Not available for this message."));
        assert!(show_buttons(&root).is_empty());
        handle.destroy();
        root.remove();

        let (props, actions) = drawn(State::Failed(Failure::TryAgain));
        let (root, handle) = render(props).await;
        assert!(text(&root).contains("Couldn't get the text. Try again."));
        let retry = show_buttons(&root);
        assert_eq!(retry[0].text_content().as_deref(), Some("Try Again"));
        retry[0].click();
        assert!(actions.borrow().iter().any(|action| matches!(
            action,
            Action::ShowTranscript { attachment, .. } if attachment.id == 34
        )));
        handle.destroy();
        root.remove();

        // What this device could not make: terminal, no retry — and a paid
        // family's minutes used up, which names the day they renew and is
        // terminal until then.
        for (failure, said) in [
            (
                Failure::TooLong,
                "This recording is too long to turn into text.",
            ),
            (Failure::Unreadable, "Couldn't read the sound in this file."),
            (
                Failure::AllowanceUsed {
                    renews_on: "1 December".into(),
                    renews_at_ms: fc_text::paid::next_month_utc_ms(js_sys::Date::now()),
                },
                "This family has used this month’s assistant allowance. It renews on 1 December.",
            ),
        ] {
            let (props, _) = drawn(State::Failed(failure.clone()));
            let (root, handle) = render(props).await;
            assert!(text(&root).contains(said), "{failure:?}");
            assert!(show_buttons(&root).is_empty(), "{failure:?}: no retry");
            handle.destroy();
            root.remove();
        }

        // ...until the month renews: drawn after that, the line is "Show
        // text" again, and nothing of the refusal is left on it.
        let (props, actions) = drawn(State::Failed(Failure::AllowanceUsed {
            renews_on: "1 December".into(),
            renews_at_ms: 0,
        }));
        let (root, handle) = render(props).await;
        assert!(!text(&root).contains("assistant allowance"));
        let show = show_buttons(&root);
        assert_eq!(show[0].text_content().as_deref(), Some("Show Text"));
        show[0].click();
        assert!(actions.borrow().iter().any(|action| matches!(
            action,
            Action::ShowTranscript { attachment, .. } if attachment.id == 34
        )));
        handle.destroy();
        root.remove();
    }

    fn video(id: i64) -> crate::model::Attachment {
        crate::model::Attachment {
            id,
            kind: "video".into(),
            mime: Some("video/quicktime".into()),
            size: Some(60_000_000),
            width: Some(1920),
            height: Some(1080),
            duration_ms: Some(30_000),
            has_preview: false,
            ..Default::default()
        }
    }

    /// A VIDEO OFFERS "SHOW TEXT" TOO, under its picture — its sound comes
    /// from this device, so its size is no bar — by the same rule as a
    /// voice note. In a pile with more than one video, each video's block
    /// says which it is, and asks for its own; a photo has none.
    #[wasm_bindgen_test]
    async fn a_video_offers_show_text_under_its_picture() {
        let with = |sender: i64, allows: bool, attachments| {
            let actions = Rc::new(RefCell::new(Vec::new()));
            let mut message = message(1338, sender, "");
            message.attachments = Some(attachments);
            let mut props = props(message, actions.clone());
            props.chat_kind = "family".into();
            props.transcription = Some(transcription(allows));
            (props, actions)
        };
        let (props, actions) = with(ME, false, vec![video(40)]);
        let (root, handle) = render(props).await;
        let buttons = show_buttons(&root);
        assert_eq!(buttons.len(), 1);
        assert_eq!(buttons[0].text_content().as_deref(), Some("Show Text"));
        assert!(
            root.query_selector(".tile + .transcript")
                .unwrap()
                .is_some(),
            "under the picture"
        );
        assert!(root.query_selector(".transcript-marker").unwrap().is_none());
        buttons[0].click();
        assert!(actions.borrow().iter().any(|action| matches!(
            action,
            Action::ShowTranscript { attachment, .. } if *attachment == video(40)
        )));
        handle.destroy();
        root.remove();

        // Another member's video, with the owner's switch off: nothing.
        let (props, _) = with(ANNA, false, vec![video(40)]);
        let (root, handle) = render(props).await;
        assert!(show_buttons(&root).is_empty());
        handle.destroy();
        root.remove();

        // A pile: a photo, then two videos — two blocks, marked by place.
        let photo = crate::model::Attachment {
            id: 41,
            kind: "photo".into(),
            mime: Some("image/jpeg".into()),
            width: Some(800),
            height: Some(600),
            ..Default::default()
        };
        let (props, actions) = with(ANNA, true, vec![photo, video(42), video(43)]);
        let (root, handle) = render(props).await;
        let buttons = show_buttons(&root);
        assert_eq!(buttons.len(), 2);
        let marks = root.query_selector_all(".transcript-marker").unwrap();
        let marks: Vec<String> = (0..marks.length())
            .filter_map(|at| marks.item(at)?.text_content())
            .collect();
        assert_eq!(marks, vec!["▶ 2".to_string(), "▶ 3".to_string()]);
        buttons[1].click();
        assert!(actions.borrow().iter().any(|action| matches!(
            action,
            Action::ShowTranscript { attachment, .. } if attachment.id == 43
        )));
        handle.destroy();
        root.remove();
    }

    fn round_video(id: i64, round: bool) -> crate::model::Attachment {
        crate::model::Attachment {
            id,
            kind: "video".into(),
            mime: Some("video/mp4".into()),
            size: Some(1_649_700),
            width: Some(480),
            height: Some(480),
            duration_ms: Some(23_400),
            has_preview: true,
            round,
            ..Default::default()
        }
    }

    /// A VIDEO MESSAGE IS DRAWN AS A CIRCLE WITHOUT A BUBBLE (S5.1, S5.2):
    /// the class `is-round-video`, the circle and nothing of a tile — and
    /// the same video without the flag is the tile it always was, which is
    /// what an older server leaves it as. "Show Text" goes under the circle,
    /// outside its gestures (S5.5).
    #[wasm_bindgen_test]
    async fn a_video_message_draws_round_and_a_plain_video_as_before() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut sent = message(1501, ANNA, "");
        sent.attachments = Some(vec![round_video(91, true)]);
        let mut with_text = props(sent, actions.clone());
        with_text.transcription = Some(transcription(true));
        let (root, handle) = render(with_text).await;
        assert!(root
            .query_selector(".bubble.is-round-video")
            .unwrap()
            .is_some());
        assert!(root.query_selector(".round-face").unwrap().is_some());
        assert!(
            root.query_selector(".tile").unwrap().is_none(),
            "not a tile"
        );
        assert!(
            root.query_selector(".round-video .round-transcript .transcript")
                .unwrap()
                .is_some(),
            "Show text under the circle"
        );
        let buttons = show_buttons(&root);
        assert_eq!(buttons.len(), 1);
        buttons[0].click();
        assert!(actions.borrow().iter().any(|action| matches!(
            action,
            Action::ShowTranscript { attachment, .. } if attachment.id == 91
        )));
        handle.destroy();
        root.remove();

        let mut plain = message(1502, ANNA, "");
        plain.attachments = Some(vec![round_video(92, false)]);
        let (root, handle) = render(props(plain, actions.clone())).await;
        assert!(root
            .query_selector(".bubble.is-round-video")
            .unwrap()
            .is_none());
        assert!(root.query_selector(".round-face").unwrap().is_none());
        assert!(
            root.query_selector(".tile").unwrap().is_some(),
            "the tile it always was"
        );
        handle.destroy();
        root.remove();

        // Words beside it — which the server refuses — are not a circle.
        let mut worded = message(1503, ANNA, "words");
        worded.attachments = Some(vec![round_video(93, true)]);
        let (root, handle) = render(props(worded, actions)).await;
        assert!(root.query_selector(".round-face").unwrap().is_none());
        handle.destroy();
        root.remove();
    }

    /// A VIDEO MESSAGE'S MENU (S5.4): "Open Full Screen", which opens the
    /// viewer on it, and NEVER "Edit" — mine included; an ordinary video of
    /// mine with a caption is edited as ever, and offers no full screen of
    /// its own (its tile opens the viewer).
    #[wasm_bindgen_test]
    async fn a_video_message_opens_full_screen_and_is_never_edited() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut mine = message(1504, ME, "");
        mine.attachments = Some(vec![round_video(94, true)]);
        let (root, handle) = render(props(mine, actions.clone())).await;
        click(&root, ".more");
        settle().await;
        let rows = labels(&root, ".menu [role=menuitem]");
        assert!(rows.contains(&"Open Full Screen".to_string()), "{rows:?}");
        assert!(!rows.contains(&"Edit".to_string()), "{rows:?}");
        assert!(rows.contains(&"Reply".to_string()), "{rows:?}");
        click_text(&root, ".menu [role=menuitem]", "Open Full Screen");
        settle().await;
        assert!(actions.borrow().iter().any(|action| matches!(
            action,
            Action::OpenViewer { items, index: 0, .. } if items.len() == 1 && items[0].id == 94
        )));
        assert!(
            root.query_selector(".menu").unwrap().is_none(),
            "the menu closed"
        );
        handle.destroy();
        root.remove();

        let mut captioned = message(1505, ME, "a caption");
        captioned.attachments = Some(vec![round_video(95, false)]);
        let (root, handle) = render(props(captioned, actions)).await;
        click(&root, ".more");
        settle().await;
        let rows = labels(&root, ".menu [role=menuitem]");
        assert!(rows.contains(&"Edit".to_string()), "{rows:?}");
        assert!(!rows.contains(&"Open Full Screen".to_string()), "{rows:?}");
        handle.destroy();
        root.remove();
    }

    /// A REPLY QUOTING A VIDEO MESSAGE SAYS "Video message" (S5.7): the
    /// server's excerpt of a message with no words is empty. A quote with
    /// words says them, whatever it quotes.
    #[wasm_bindgen_test]
    async fn a_quote_of_a_video_message_says_so() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut reply = message(1506, ANNA, "nice!");
        reply.reply_to = Some(crate::model::ReplyTo {
            message_id: 1501,
            sender_id: ME,
            excerpt: String::new(),
            parent: None,
        });
        let mut quoting = props(reply.clone(), actions.clone());
        quoting.quote_round = true;
        let (root, handle) = render(quoting).await;
        assert_eq!(
            root.query_selector(".quote .quote-text")
                .unwrap()
                .and_then(|text| text.text_content())
                .as_deref(),
            Some("Video message")
        );
        handle.destroy();
        root.remove();
        let (root, handle) = render(props(reply.clone(), actions.clone())).await;
        assert_eq!(
            root.query_selector(".quote .quote-text")
                .unwrap()
                .and_then(|text| text.text_content())
                .as_deref(),
            Some(""),
            "not a video message: what the server said"
        );
        handle.destroy();
        root.remove();
        // The rule the conversation decides it by.
        let mut circle = message(1501, ME, "");
        circle.attachments = Some(vec![round_video(91, true)]);
        let mut held = vec![circle.clone()];
        assert!(crate::views::conversation::quotes_round(&reply, &held));
        held[0].attachments = Some(vec![round_video(91, false)]);
        assert!(!crate::views::conversation::quotes_round(&reply, &held));
        assert!(!crate::views::conversation::quotes_round(&reply, &[]));
    }

    fn animation(id: i64, flagged: bool) -> crate::model::Attachment {
        crate::model::Attachment {
            id,
            kind: "video".into(),
            mime: Some("video/mp4".into()),
            size: Some(182_330),
            width: Some(480),
            height: Some(270),
            duration_ms: Some(2_100),
            has_preview: true,
            animation: flagged,
            ..Default::default()
        }
    }

    /// AN ANIMATION IS DRAWN AS A PICTURE THAT MOVES (docs/protocol.md,
    /// "Animations"): a photo's box with "GIF" in its corner — no play
    /// button, no duration — caption or not; the same video without the flag
    /// is the ordinary video tile. A reply quoting one with no caption says
    /// "GIF".
    #[wasm_bindgen_test]
    async fn an_animation_is_a_tile_that_says_gif_and_so_does_its_quote() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut sent = message(1600, ANNA, "");
        sent.attachments = Some(vec![animation(93, true)]);
        let (root, handle) = render(props(sent.clone(), actions.clone())).await;
        let tile = root
            .query_selector(".tile.is-animation")
            .unwrap()
            .expect("drawn as an animation");
        assert_eq!(
            tile.query_selector(".gif-label")
                .unwrap()
                .and_then(|label| label.text_content())
                .as_deref(),
            Some("GIF")
        );
        assert!(
            tile.query_selector(".play").unwrap().is_none(),
            "no play button"
        );
        assert_eq!(
            tile.get_attribute("aria-label").as_deref(),
            Some("Open GIF")
        );
        assert!(
            tile.get_attribute("style")
                .unwrap_or_default()
                .contains("aspect-ratio:320/180"),
            "a photo's box of its shape"
        );
        handle.destroy();
        root.remove();

        let mut captioned = sent.clone();
        captioned.body = "look at him go".into();
        let (root, handle) = render(props(captioned, actions.clone())).await;
        assert!(root.query_selector(".tile.is-animation").unwrap().is_some());
        assert!(text(&root).contains("look at him go"));
        handle.destroy();
        root.remove();

        let mut plain = sent.clone();
        plain.attachments = Some(vec![animation(93, false)]);
        let (root, handle) = render(props(plain.clone(), actions.clone())).await;
        assert!(root.query_selector(".tile.is-animation").unwrap().is_none());
        assert!(
            root.query_selector(".tile .play").unwrap().is_some(),
            "a video"
        );
        handle.destroy();
        root.remove();

        let mut reply = message(1606, ME, "ha");
        reply.reply_to = Some(crate::model::ReplyTo {
            message_id: 1600,
            sender_id: ANNA,
            excerpt: String::new(),
            parent: None,
        });
        let mut quoting = props(reply.clone(), actions.clone());
        quoting.quote_animation = true;
        let (root, handle) = render(quoting).await;
        assert_eq!(
            root.query_selector(".quote .quote-text")
                .unwrap()
                .and_then(|text| text.text_content())
                .as_deref(),
            Some("GIF")
        );
        handle.destroy();
        root.remove();
        assert!(crate::views::conversation::quotes_animation(
            &reply,
            &[sent]
        ));
        assert!(!crate::views::conversation::quotes_animation(
            &reply,
            &[plain]
        ));
        assert!(!crate::views::conversation::quotes_animation(&reply, &[]));
    }

    impl BubbleProps {
        fn clone_for_test(&self) -> BubbleProps {
            BubbleProps {
                message: self.message.clone(),
                my_user_id: self.my_user_id,
                calls_enabled: self.calls_enabled,
                video_calls_enabled: self.video_calls_enabled,
                names: self.names.clone(),
                blocked: self.blocked.clone(),
                hidden: self.hidden,
                quote_revealed: self.quote_revealed,
                parent_revealed: self.parent_revealed,
                quote_round: self.quote_round,
                quote_animation: self.quote_animation,
                shows_sender: self.shows_sender,
                run_end: self.run_end,
                seen: self.seen,
                awaited: self.awaited,
                ai_failed: self.ai_failed.clone(),
                failed: self.failed.clone(),
                chat_kind: self.chat_kind.clone(),
                assistant_user_id: self.assistant_user_id,
                in_thread: self.in_thread,
                can_reply: self.can_reply,
                member_count: self.member_count,
                member_ids: self.member_ids.clone(),
                on_action: self.on_action.clone(),
                on_reply: self.on_reply.clone(),
                on_edit: self.on_edit.clone(),
                on_report: self.on_report.clone(),
                on_report_assistant: self.on_report_assistant.clone(),
                on_add_fact: self.on_add_fact.clone(),
                on_jump: self.on_jump.clone(),
                transcription: self.transcription.clone(),
                transcripts: self.transcripts.clone(),
                sender_avatar_version: 0,
            }
        }
    }

    /// A RECORDING'S MENU (the approved design for #79): a voice message
    /// offers the reactions, Reply, Show text, Playback speed, Download and
    /// Report… — and NO Copy or Edit, there being no words; its speed goes
    /// 1× → 1.5× → 2× in place, the menu staying open on the new value, and
    /// is the device's own. A video message offers Download and Open Full
    /// Screen and no speed. A message with words keeps the menu it had, and
    /// a voice note WITH a caption is such a message — whose sound is
    /// downloaded like any attachment (#187).
    #[wasm_bindgen_test]
    async fn a_recordings_menu_offers_what_a_recording_has_and_nothing_a_text_has() {
        let speed_was = crate::session::voice_speed();
        crate::session::set_voice_speed(1.0);
        let actions = Rc::new(RefCell::new(Vec::new()));
        let mut voice = message(1601, ANNA, "");
        voice.attachments = Some(vec![recording(96, "audio/mp4")]);
        let mut asked = props(voice, actions.clone());
        asked.chat_kind = "family".into();
        asked.transcription = Some(transcription(true));
        let (root, handle) = render(asked).await;
        // The speed changed AFTER this bubble was drawn — by a chip on a
        // playing note, this one's or another's: the menu says the device's
        // speed as it is now, and goes on from it.
        crate::views::attachments::set_voice_speed(1.5);
        settle().await;
        click(&root, ".more");
        settle().await;
        let rows = labels(&root, ".menu [role=menuitem]");
        for wanted in ["Reply", "Show Text", "Download", "Report…"] {
            assert!(rows.contains(&wanted.to_string()), "{wanted}: {rows:?}");
        }
        assert!(
            QUICK_REACTIONS
                .iter()
                .all(|emoji| rows.contains(&emoji.to_string())),
            "the reactions: {rows:?}"
        );
        for never in ["Copy", "Edit", "Open Full Screen"] {
            assert!(!rows.contains(&never.to_string()), "{never}: {rows:?}");
        }
        let speed = crate::layout_tests::query(&root, ".menu .menu-value-row");
        assert_eq!(
            speed.get_attribute("aria-label").as_deref(),
            Some("Playback speed, 1.5×")
        );
        assert_eq!(speed.text_content().as_deref(), Some("Playback Speed1.5×"));
        speed.clone().dyn_into::<HtmlElement>().unwrap().click();
        settle().await;
        assert!(
            root.query_selector(".menu").unwrap().is_some(),
            "still open"
        );
        assert_eq!(
            crate::layout_tests::query(&root, ".menu .menu-value-row")
                .get_attribute("aria-label")
                .as_deref(),
            Some("Playback speed, 2×")
        );
        assert_eq!(crate::session::voice_speed(), 2.0, "the device's now");
        click(&root, ".menu .menu-value-row");
        settle().await;
        assert_eq!(crate::session::voice_speed(), 1.0, "and round again");
        assert_eq!(
            crate::layout_tests::query(&root, ".menu .menu-value-row")
                .get_attribute("aria-label")
                .as_deref(),
            Some("Playback speed, 1×")
        );
        // Report… is drawn in the destructive red, as the design has it.
        let report = crate::layout_tests::query(&root, ".menu [role=menuitem].danger");
        assert_eq!(
            report.text_content().as_deref(),
            Some("Report…"),
            "Report… is red"
        );
        // Show text asks for THAT recording, and closes the menu.
        click_text(&root, ".menu [role=menuitem]", "Show Text");
        settle().await;
        assert!(root.query_selector(".menu").unwrap().is_none());
        assert!(actions.borrow().iter().any(|action| matches!(
            action,
            Action::ShowTranscript { attachment, .. } if attachment.id == 96
        )));
        handle.destroy();
        root.remove();

        // A video message: Download and Open Full Screen, no speed.
        let mut circle = message(1602, ANNA, "");
        circle.attachments = Some(vec![round_video(97, true)]);
        let (root, handle) = render(props(circle, actions.clone())).await;
        click(&root, ".more");
        settle().await;
        let rows = labels(&root, ".menu [role=menuitem]");
        for wanted in ["Reply", "Download", "Open Full Screen", "Report…"] {
            assert!(rows.contains(&wanted.to_string()), "{wanted}: {rows:?}");
        }
        assert!(root
            .query_selector(".menu .menu-value-row")
            .unwrap()
            .is_none());
        for never in ["Copy", "Edit"] {
            assert!(!rows.contains(&never.to_string()), "{never}: {rows:?}");
        }
        handle.destroy();
        root.remove();

        // Words: the menu it always had — Copy, no recording items; a sound
        // beside them is downloaded as any attachment is (#187).
        for (id, attachments) in [(1603, None), (1604, Some(vec![recording(98, "audio/mp4")]))] {
            let mut words = message(id, ANNA, "Dinner?");
            let sound = attachments.is_some();
            words.attachments = attachments;
            let (root, handle) = render(props(words, actions.clone())).await;
            click(&root, ".more");
            settle().await;
            let rows = labels(&root, ".menu [role=menuitem]");
            assert!(rows.contains(&"Copy".to_string()), "{rows:?}");
            assert_eq!(rows.contains(&"Download".to_string()), sound, "{rows:?}");
            assert!(!rows.contains(&"Show Text".to_string()), "{rows:?}");
            assert!(root
                .query_selector(".menu .menu-value-row")
                .unwrap()
                .is_none());
            handle.destroy();
            root.remove();
        }
        crate::session::set_voice_speed(speed_was);
    }

    /// What a message's attachments offer (#187): Download for every
    /// attachment with a file — under the word as a heading, each by its
    /// name or its numbered kind, when there are several — and nothing for a
    /// location, which has no file.
    #[wasm_bindgen_test]
    async fn every_attachment_with_a_file_is_downloaded_from_the_menu() {
        let actions = Rc::new(RefCell::new(Vec::new()));
        let photo = |id: i64| crate::model::Attachment {
            id,
            kind: "photo".into(),
            mime: Some("image/jpeg".into()),
            ..Default::default()
        };
        let file = crate::model::Attachment {
            id: 1703,
            kind: "file".into(),
            mime: Some("application/pdf".into()),
            name: Some("Plan.pdf".into()),
            ..Default::default()
        };
        let place = crate::model::Attachment {
            id: 1704,
            kind: "location".into(),
            latitude: Some(51.5),
            longitude: Some(-0.1),
            ..Default::default()
        };
        let menu = |attachments: Vec<crate::model::Attachment>, id: i64| {
            let actions = actions.clone();
            async move {
                let mut sent = message(id, ANNA, "");
                sent.attachments = Some(attachments);
                let (root, handle) = render(props(sent, actions)).await;
                click(&root, ".more");
                settle().await;
                let rows = labels(&root, ".menu [role=menuitem]");
                let headings = labels(&root, ".menu .menu-section");
                handle.destroy();
                root.remove();
                (rows, headings)
            }
        };

        let (rows, headings) = menu(vec![photo(1711)], 1701).await;
        assert!(rows.contains(&"Download".to_string()), "{rows:?}");
        assert!(!headings.contains(&"Download".to_string()), "{headings:?}");

        let (rows, headings) = menu(
            vec![photo(1712), photo(1713), file.clone(), place.clone()],
            1702,
        )
        .await;
        assert!(headings.contains(&"Download".to_string()), "{headings:?}");
        for wanted in ["Photo 1", "Photo 2", "Plan.pdf"] {
            assert!(rows.contains(&wanted.to_string()), "{wanted}: {rows:?}");
        }
        assert!(!rows.contains(&"Download".to_string()), "{rows:?}");

        let (rows, headings) = menu(vec![place], 1705).await;
        assert!(!rows.contains(&"Download".to_string()), "{rows:?}");
        assert!(!headings.contains(&"Download".to_string()), "{headings:?}");
    }
}
