//! The family's own assistant (docs/protocol.md, "The family's own
//! assistant"; ios FamilyFactsView, AssistantInstructionsSection): the
//! owner's instructions, and the facts the family saved for the assistant
//! to know.
//!
//! Five things are drawn here:
//! - the OWNER'S instructions field, in the assistant's settings — written
//!   when it is left or saved, as the greeting's places are;
//! - the instructions, READ-ONLY, for every other member;
//! - the Family pane's "Family Facts" section, for everyone, with the way
//!   into the list;
//! - the LIST, in a dialog of its own like the statistics: read afresh on
//!   every opening, because facts take no frame, with the add field at the
//!   top for whoever may add and a Remove on each fact the reader may remove;
//! - "Add a Fact" from a message's menu, with the message's words in it.
//!
//! The rules — what fits, who may, what each refusal says — are
//! fc_text::facts, shared with the other Rust client.

use fc_text::assistant_consent;
use fc_text::facts::{self, Check, Failure};
use fc_text::i18n::{t, t2};
use web_sys::HtmlTextAreaElement;
use yew::prelude::*;

use crate::actions::{Action, Done};
use crate::api::{ApiError, FamilyPatch};
use crate::model::{Assistant, Fact, Family};
use crate::time;
use crate::views::consent::AssistantConsentDialog;
use crate::views::dialog::{generic_failure, server_trouble, server_trouble_line, Confirm, Modal};

/// What the consent screen needs, where the server names who answers — the
/// one screen the app asks with everywhere (views/consent.rs). None where it
/// names nobody: then there is no consent to ask, and the server's refusal
/// is said in words.
#[derive(Debug, Clone, PartialEq)]
pub struct ConsentAsk {
    pub processor: String,
    pub family_history: bool,
    pub family_vision: bool,
    pub transcribe: bool,
    pub facts: bool,
    pub lookups: Vec<String>,
}

impl ConsentAsk {
    pub fn of(assistant: Option<&Assistant>, family: Option<&Family>) -> Option<ConsentAsk> {
        let assistant = assistant?;
        let processor = assistant.processor.clone()?;
        assistant_consent::is_available(Some(&processor)).then(|| ConsentAsk {
            processor,
            family_history: family.is_some_and(|family| family.ai_history),
            family_vision: family.is_some_and(|family| family.ai_vision),
            transcribe: assistant.transcribe,
            facts: assistant.facts,
            lookups: assistant.lookups.clone(),
        })
    }
}

/// A refusal in this client's words: the protocol's codes as
/// fc_text::facts words them, and a failure of the server or the network as
/// every other dialog here says it.
pub fn fact_failure(error: &ApiError, action: facts::Action) -> Failure {
    match error {
        ApiError::Server { code, .. } if code != "internal" => facts::failure(code, action),
        ApiError::Throttled { .. } => Failure::Message(error.detail()),
        _ if server_trouble(error) => Failure::Message(server_trouble_line().to_string()),
        _ => Failure::Message(generic_failure(error)),
    }
}

/// The server's count of `text` against `limit`, as "12 / 500" — and the
/// same in words for a screen reader, which would otherwise read a slash.
fn counter(count: usize, limit: usize) -> Html {
    html! {
        <span class={classes!("char-counter", (count > limit).then_some("is-over"))}>
            <span aria-hidden="true">{ format!("{count} / {limit}") }</span>
            <span class="visually-hidden">
                { t2("Characters: %lld of %lld", &count.to_string(), &limit.to_string()) }
            </span>
        </span>
    }
}

/// What is wrong with a text as typed, in words — or nothing.
fn refusal(check: Check, too_long: &'static str) -> Option<&'static str> {
    match check {
        Check::TooLong(_) => Some(too_long),
        Check::ControlCharacter => Some(t("This text has a character in it that can't be saved.")),
        Check::Empty | Check::Fits(_) => None,
    }
}

fn count_of(check: Check) -> usize {
    match check {
        Check::Fits(count) | Check::TooLong(count) => count,
        Check::Empty | Check::ControlCharacter => 0,
    }
}

// ---------------------------------------------------------------------------
// The owner's instructions.

#[derive(Properties, PartialEq)]
pub struct InstructionsProps {
    /// The family's `ai_instructions`, as the server last answered.
    pub stored: String,
    pub on_action: Callback<Action>,
}

/// The owner's instructions for the family's own assistant: a field of at
/// most 2 000 characters with a counter, written when it is left or when
/// Save is pressed — and Save offered only while what is typed differs from
/// what the server holds. Empty is a clear. The answer, not what was sent,
/// is what is then drawn.
#[function_component(InstructionsField)]
pub fn instructions_field(props: &InstructionsProps) -> Html {
    // None while nothing is being edited: the field shows the server's text.
    let draft = use_state(|| Option::<String>::None);
    let busy = use_state(|| false);
    let error = use_state(|| Option::<String>::None);
    let text = (*draft).clone().unwrap_or_else(|| props.stored.clone());
    let check = facts::check(&text, facts::MAX_INSTRUCTIONS_CHARS);
    let changed = facts::can_save_instructions(&text, &props.stored);
    let commit = {
        let draft = draft.clone();
        let busy = busy.clone();
        let error = error.clone();
        let stored = props.stored.clone();
        let on_action = props.on_action.clone();
        Callback::from(move |_: ()| {
            let Some(typed) = (*draft).clone() else {
                return;
            };
            if *busy {
                return;
            }
            if facts::normalize(&typed) == stored {
                draft.set(None);
                return;
            }
            if !facts::can_save_instructions(&typed, &stored) {
                return;
            }
            busy.set(true);
            error.set(None);
            let draft = draft.clone();
            let busy = busy.clone();
            let error = error.clone();
            on_action.emit(Action::ChangeFamily {
                patch: FamilyPatch {
                    ai_instructions: Some(facts::normalize(&typed)),
                    ..FamilyPatch::default()
                },
                done: Callback::from(move |failure: Option<ApiError>| {
                    busy.set(false);
                    match failure {
                        // The family holds the server's text by the time
                        // this is drawn.
                        None => draft.set(None),
                        // What was typed stays, to be tried again.
                        Some(failure) => error.set(Some(
                            match failure.code() {
                                Some("not_family_owner") => {
                                    t("Only the family owner can change this.")
                                }
                                Some("validation") => {
                                    t("Instructions can be at most 2,000 characters.")
                                }
                                _ => t("Couldn't save that. Try again."),
                            }
                            .to_string(),
                        )),
                    }
                }),
            });
        })
    };
    let input = {
        let draft = draft.clone();
        Callback::from(move |event: InputEvent| {
            let field: HtmlTextAreaElement = event.target_unchecked_into();
            draft.set(Some(field.value()));
        })
    };
    let leave = commit.reform(|_: Event| ());
    let save = commit.reform(|_: MouseEvent| ());
    let placeholder = t("How the assistant should answer in this family");
    html! {
        <section class="group instructions" aria-labelledby="assistant-instructions">
            <h3 id="assistant-instructions">{ t("Instructions for the assistant") }</h3>
            <textarea class="instructions-text" rows="5" value={text.clone()}
                placeholder={placeholder} aria-label={placeholder}
                disabled={*busy} oninput={input} onchange={leave} />
            <div class="setting-row">
                { counter(count_of(check), facts::MAX_INSTRUCTIONS_CHARS) }
                if changed {
                    <button class="link" disabled={*busy} onclick={save}>{ t("Save") }</button>
                }
            </div>
            if let Some(line) = refusal(check, t("Instructions can be at most 2,000 characters.")) {
                <p class="error" role="alert">{ line }</p>
            }
            <p class="footnote">
                { t("What the assistant should be in this family — its tone, what it is for, what it should not do. They go with every question asked in this family, and everyone in the family can read them.") }
            </p>
            if let Some(message) = (*error).clone() {
                <p class="error" role="alert">{ message }</p>
            }
        </section>
    }
}

/// The instructions as a member reads them: verbatim, and said to be the
/// owner's. Nothing at all while there are none.
pub fn member_instructions(text: &str) -> Html {
    if text.trim().is_empty() {
        return Html::default();
    }
    html! {
        <section class="group" aria-labelledby="family-instructions">
            <h3 id="family-instructions">{ t("Instructions for the assistant") }</h3>
            <p class="verbatim">{ text.to_string() }</p>
            <p class="footnote">
                { t("Written by the family owner. They go with every question asked in this family.") }
            </p>
        </section>
    }
}

// ---------------------------------------------------------------------------
// One fact, as it is typed.

#[derive(Properties, PartialEq)]
struct FactFieldProps {
    value: String,
    /// "Add a Fact" from a message cut the words to fit.
    #[prop_or_default]
    was_cut: bool,
    busy: bool,
    on_input: Callback<String>,
}

/// The field a fact is typed into, with its counter, what is wrong with it,
/// and who will read it. No `maxlength`: that counts UTF-16 units, and
/// would stop at 250 emoji where the server keeps 500.
#[function_component(FactField)]
fn fact_field(props: &FactFieldProps) -> Html {
    let check = facts::check(&props.value, facts::MAX_FACT_CHARS);
    let input = props.on_input.reform(|event: InputEvent| {
        let field: HtmlTextAreaElement = event.target_unchecked_into();
        field.value()
    });
    let placeholder = t("Something the assistant should know");
    html! {
        <div class="fact-field">
            <textarea rows="4" value={props.value.clone()} placeholder={placeholder}
                aria-label={placeholder} disabled={props.busy} oninput={input} />
            <div class="setting-row">
                { counter(count_of(check), facts::MAX_FACT_CHARS) }
            </div>
            if props.was_cut {
                <p class="footnote">{ t("The message was cut to 500 characters, the most one fact can hold.") }</p>
            }
            if let Some(line) = refusal(check, t("A fact can be at most 500 characters.")) {
                <p class="error" role="alert">{ line }</p>
            }
            <p class="footnote">
                { t("Everyone in the family can read it, and the assistant may repeat it to anyone in the family.") }
            </p>
        </div>
    }
}

/// The consent screen, over whatever asked for it. Agreeing writes the
/// answer; the fact is added when Add is pressed again, as a message held
/// back for consent is sent when Send is pressed again.
fn consent_dialog(
    ask: &ConsentAsk,
    on_action: &Callback<Action>,
    open: &UseStateHandle<bool>,
) -> Html {
    let on_agree = {
        let on_action = on_action.clone();
        let open = open.clone();
        Callback::from(move |with_lookups: bool| {
            open.set(false);
            on_action.emit(Action::agreement(with_lookups));
        })
    };
    let on_cancel = {
        let open = open.clone();
        Callback::from(move |_: ()| open.set(false))
    };
    html! {
        <AssistantConsentDialog
            processor={ask.processor.clone()}
            family_history={ask.family_history}
            family_vision={ask.family_vision}
            transcribe={ask.transcribe}
            facts={ask.facts}
            lookups={ask.lookups.clone()}
            {on_agree}
            {on_cancel}
        />
    }
}

/// What adding a fact needs of the dialog it is added from.
#[derive(Clone)]
struct Adding {
    agreed: bool,
    consent: Option<ConsentAsk>,
    on_action: Callback<Action>,
    busy: UseStateHandle<bool>,
    notice: UseStateHandle<Option<String>>,
    consent_open: UseStateHandle<bool>,
}

impl Adding {
    /// Send `text` as a new fact — or, for a member the server would refuse
    /// for want of consent, ask for it first. `on_added` hears that it is
    /// in; a refusal is said on `notice`.
    fn add(&self, text: &str, on_added: Callback<()>) {
        if !facts::can_add(text) || *self.busy {
            return;
        }
        if !self.agreed && self.consent.is_some() {
            self.consent_open.set(true);
            return;
        }
        self.busy.set(true);
        self.notice.set(None);
        let asks = self.consent.is_some();
        let busy = self.busy.clone();
        let notice = self.notice.clone();
        let consent_open = self.consent_open.clone();
        self.on_action.emit(Action::AddFact {
            text: facts::normalize(text),
            done: Callback::from(move |answer: Result<Fact, ApiError>| {
                busy.set(false);
                match answer {
                    Ok(_) => on_added.emit(()),
                    Err(error) => match fact_failure(&error, facts::Action::Add) {
                        // Withdrawn on another device: asked again here.
                        Failure::ConsentRequired if asks => consent_open.set(true),
                        Failure::ConsentRequired | Failure::AlreadyGone => {
                            notice.set(Some(t("The server refused it.").to_string()))
                        }
                        Failure::Message(words) => notice.set(Some(words)),
                    },
                }
            }),
        });
    }
}

// ---------------------------------------------------------------------------
// The list.

#[derive(Properties, PartialEq)]
pub struct FactsDialogProps {
    pub my_user_id: i64,
    pub owner: bool,
    /// The family's `ai_facts`: off, the facts are kept and not used.
    pub facts_on: bool,
    /// Whether this member may add (fc_text::facts::may_add).
    pub may_add: bool,
    /// userId → name, for "Added by …" — the names old messages are drawn
    /// with, so somebody who has left is still named. A fact whose adder is
    /// not in it was added by a former member.
    pub names: std::collections::HashMap<i64, String>,
    pub agreed_to_assistant: bool,
    pub consent: Option<ConsentAsk>,
    pub on_action: Callback<Action>,
    pub on_close: Callback<()>,
}

#[derive(Clone, PartialEq)]
enum Listed {
    Loading,
    Failed(String),
    Shown(Vec<Fact>),
}

/// What is being asked about before it is done.
#[derive(Clone, Copy, PartialEq)]
enum Asking {
    Nothing,
    Remove(i64),
    RemoveAll,
}

/// The family's facts: read on every opening, oldest first, each with who
/// added it and when; the add field at the top for whoever may add; a
/// Remove on each the reader may remove, asked about first; and the owner's
/// "Remove All Facts…".
#[function_component(FactsDialog)]
pub fn facts_dialog(props: &FactsDialogProps) -> Html {
    let listed = use_state(|| Listed::Loading);
    let draft = use_state(String::new);
    let busy = use_state(|| false);
    let notice = use_state(|| Option::<String>::None);
    let asking = use_state(|| Asking::Nothing);
    let asking_error = use_state(|| Option::<String>::None);
    let consent_open = use_state(|| false);

    let load = {
        let listed = listed.clone();
        let on_action = props.on_action.clone();
        Callback::from(move |_: ()| {
            let listed = listed.clone();
            on_action.emit(Action::LoadFacts {
                done: Callback::from(move |answer: Result<Vec<Fact>, ApiError>| {
                    listed.set(match answer {
                        Ok(facts) => Listed::Shown(facts),
                        Err(error) => {
                            Listed::Failed(match fact_failure(&error, facts::Action::Load) {
                                Failure::Message(words) => words,
                                _ => t("Couldn't load the family's facts.").to_string(),
                            })
                        }
                    })
                }),
            });
        })
    };
    {
        let load = load.clone();
        use_effect_with((), move |_| load.emit(()));
    }

    let adding = Adding {
        agreed: props.agreed_to_assistant,
        consent: props.consent.clone(),
        on_action: props.on_action.clone(),
        busy: busy.clone(),
        notice: notice.clone(),
        consent_open: consent_open.clone(),
    };
    let add = {
        let draft = draft.clone();
        let load = load.clone();
        Callback::from(move |_: MouseEvent| {
            // In: the field emptied, and the list read again — which also
            // brings in what anybody else added meanwhile.
            let on_added = {
                let draft = draft.clone();
                let load = load.clone();
                Callback::from(move |_: ()| {
                    draft.set(String::new());
                    load.emit(());
                })
            };
            adding.add(&draft, on_added);
        })
    };
    let typed = {
        let draft = draft.clone();
        Callback::from(move |text: String| draft.set(text))
    };

    // A removal answered: the list read again — what is gone is gone,
    // whoever took it — and the question closed. A fact somebody else
    // removed first is the same outcome, said nowhere.
    let removal_done = {
        let busy = busy.clone();
        let asking = asking.clone();
        let asking_error = asking_error.clone();
        let load = load.clone();
        move |action: facts::Action| -> Done {
            busy.set(true);
            asking_error.set(None);
            let busy = busy.clone();
            let asking = asking.clone();
            let asking_error = asking_error.clone();
            let load = load.clone();
            Callback::from(move |failure: Option<ApiError>| {
                busy.set(false);
                match failure.map(|error| fact_failure(&error, action)) {
                    None | Some(Failure::AlreadyGone) => {
                        asking.set(Asking::Nothing);
                        load.emit(());
                    }
                    Some(Failure::Message(words)) => asking_error.set(Some(words)),
                    Some(Failure::ConsentRequired) => {
                        asking_error.set(Some(t("The server refused it.").to_string()))
                    }
                }
            })
        }
    };
    let confirm = match *asking {
        Asking::Nothing => Html::default(),
        Asking::Remove(id) => {
            let on_confirm = {
                let on_action = props.on_action.clone();
                let removal_done = removal_done.clone();
                Callback::from(move |_: ()| {
                    on_action.emit(Action::RemoveFact {
                        id,
                        done: removal_done(facts::Action::Remove),
                    })
                })
            };
            html! {
                <Confirm
                    title={t("Remove this fact?")}
                    message={t("The assistant will no longer know it.")}
                    confirm={t("Remove")}
                    busy={*busy}
                    error={(*asking_error).clone()}
                    {on_confirm}
                    on_cancel={close_asking(&asking, &asking_error)}
                />
            }
        }
        Asking::RemoveAll => {
            let on_confirm = {
                let on_action = props.on_action.clone();
                let removal_done = removal_done.clone();
                Callback::from(move |_: ()| {
                    on_action.emit(Action::RemoveAllFacts {
                        done: removal_done(facts::Action::RemoveAll),
                    })
                })
            };
            html! {
                <Confirm
                    title={t("Remove all of the family's facts?")}
                    message={t("The assistant will no longer know any of them. This can't be undone.")}
                    confirm={t("Remove All Facts")}
                    busy={*busy}
                    error={(*asking_error).clone()}
                    {on_confirm}
                    on_cancel={close_asking(&asking, &asking_error)}
                />
            }
        }
    };
    let ask = |what: Asking| {
        let asking = asking.clone();
        let asking_error = asking_error.clone();
        Callback::from(move |_: MouseEvent| {
            asking_error.set(None);
            asking.set(what);
        })
    };

    let count = match &*listed {
        Listed::Shown(facts) => facts.len(),
        _ => 0,
    };
    let retry = load.reform(|_: MouseEvent| ());
    let body = match &*listed {
        Listed::Loading => html! { <p class="muted" role="status">{ t("Loading…") }</p> },
        Listed::Failed(words) => html! {
            <div class="unavailable">
                <strong>{ words.clone() }</strong>
                <button onclick={retry}>{ t("Retry") }</button>
            </div>
        },
        Listed::Shown(list) if list.is_empty() => html! {
            <div class="unavailable">
                <strong>{ t("No facts yet") }</strong>
                <p class="muted">
                    { if props.may_add {
                        t("Add things the assistant should know about your family — names, birthdays, allergies, house rules.")
                    } else {
                        t("Nobody has saved anything for the assistant to know yet.")
                    } }
                </p>
            </div>
        },
        Listed::Shown(list) => html! {
            <ul class="facts">
                { for list.iter().map(|fact| {
                    let removable = facts::may_remove(fact.added_by, props.my_user_id, props.owner);
                    let who = facts::added_by_line(
                        fact.added_by,
                        props.my_user_id,
                        props.names.get(&fact.added_by).map(String::as_str),
                    );
                    let when = fact.created_at.as_deref().map(time::stamp).unwrap_or_default();
                    let byline = if when.is_empty() { who } else { format!("{who} · {when}") };
                    html! {
                        <li class="fact-row" key={fact.id.to_string()}>
                            <div class="fact-text">
                                <p class="verbatim">{ fact.text.clone() }</p>
                                <span class="muted fact-byline">{ byline }</span>
                            </div>
                            if removable {
                                <button class="link danger" disabled={*busy}
                                    aria-haspopup="dialog" onclick={ask(Asking::Remove(fact.id))}>
                                    { t("Remove") }
                                </button>
                            }
                        </li>
                    }
                }) }
            </ul>
        },
    };
    let close = props.on_close.reform(|_: MouseEvent| ());
    let can_add = facts::can_add(&draft);
    html! {
        <>
            <Modal title={t("Family Facts")} class={classes!("facts-dialog")}
                on_cancel={props.on_close.clone()} busy={*busy}>
                if !props.facts_on {
                    <p class="footnote facts-off">
                        { if props.owner {
                            t("These facts are kept, but the assistant isn't using them until you turn on Use the family's facts.")
                        } else {
                            t("These facts are kept, but the assistant isn't using them until the family owner turns on Use the family's facts.")
                        } }
                    </p>
                }
                if props.may_add {
                    <FactField value={(*draft).clone()} busy={*busy} on_input={typed} />
                    <div class="dialog-actions">
                        <button disabled={!can_add || *busy} onclick={add}>{ t("Add a Fact") }</button>
                    </div>
                }
                if let Some(words) = (*notice).clone() {
                    <p class="error" role="alert">{ words }</p>
                }
                { body }
                <p class="footnote">
                    { t("With each question, the assistant is sent the few facts closest to it. Everyone in the family can read these facts, and the assistant may repeat any of them to anyone in the family.") }
                </p>
                <div class="dialog-actions">
                    if facts::may_remove_all(props.owner, count) {
                        <button class="secondary danger push-left" disabled={*busy} aria-haspopup="dialog"
                            onclick={ask(Asking::RemoveAll)}>{ t("Remove All Facts…") }</button>
                    }
                    <button class="primary" onclick={close}>{ t("Done") }</button>
                </div>
            </Modal>
            // Beside the list, not inside it: each its own dialog over it,
            // so the keyboard goes round the one in front.
            { confirm }
            if *consent_open {
                if let Some(ask) = props.consent.as_ref() {
                    { consent_dialog(ask, &props.on_action, &consent_open) }
                }
            }
        </>
    }
}

fn close_asking(
    asking: &UseStateHandle<Asking>,
    asking_error: &UseStateHandle<Option<String>>,
) -> Callback<()> {
    let asking = asking.clone();
    let asking_error = asking_error.clone();
    Callback::from(move |_: ()| {
        asking_error.set(None);
        asking.set(Asking::Nothing);
    })
}

// ---------------------------------------------------------------------------
// The Family pane's section.

#[derive(Properties, PartialEq)]
pub struct FactsSectionProps {
    pub on_open: Callback<()>,
}

/// The way into the family's facts, for every member, where the server
/// keeps them (`assistant.facts`).
#[function_component(FactsSection)]
pub fn facts_section(props: &FactsSectionProps) -> Html {
    let open = props.on_open.reform(|_: MouseEvent| ());
    html! {
        <section class="group" aria-labelledby="family-facts">
            <h3 id="family-facts">{ t("Family Facts") }</h3>
            <div class="setting-row">
                <span class="muted">{ t("Things the family saved for the assistant to know.") }</span>
                <button class="link" aria-haspopup="dialog" onclick={open}>{ t("Manage…") }</button>
            </div>
        </section>
    }
}

// ---------------------------------------------------------------------------
// From a message.

#[derive(Properties, PartialEq)]
pub struct AddFactProps {
    /// The message's words, cut to fit (fc_text::facts::prefill).
    pub prefill: facts::Prefill,
    pub agreed_to_assistant: bool,
    pub consent: Option<ConsentAsk>,
    pub on_action: Callback<Action>,
    pub on_close: Callback<()>,
}

/// "Add to Family Facts" from a message's menu: its words in the field, to
/// edit before they are saved. Closes once the fact is in.
#[function_component(AddFactDialog)]
pub fn add_fact_dialog(props: &AddFactProps) -> Html {
    let draft = use_state(|| props.prefill.text.clone());
    let busy = use_state(|| false);
    let notice = use_state(|| Option::<String>::None);
    let consent_open = use_state(|| false);
    let typed = {
        let draft = draft.clone();
        Callback::from(move |text: String| draft.set(text))
    };
    let adding = Adding {
        agreed: props.agreed_to_assistant,
        consent: props.consent.clone(),
        on_action: props.on_action.clone(),
        busy: busy.clone(),
        notice: notice.clone(),
        consent_open: consent_open.clone(),
    };
    let add = {
        let draft = draft.clone();
        let on_close = props.on_close.clone();
        Callback::from(move |_: MouseEvent| adding.add(&draft, on_close.clone()))
    };
    let cancel = props.on_close.reform(|_: MouseEvent| ());
    html! {
        <>
            <Modal title={t("Add a Fact")} class={classes!("facts-dialog")}
                on_cancel={props.on_close.clone()} busy={*busy}>
                <FactField value={(*draft).clone()} was_cut={props.prefill.was_cut}
                    busy={*busy} on_input={typed} />
                if let Some(words) = (*notice).clone() {
                    <p class="error" role="alert">{ words }</p>
                }
                <div class="dialog-actions">
                    <button class="secondary" disabled={*busy} onclick={cancel}>{ t("Cancel") }</button>
                    <button class="primary" disabled={!facts::can_add(&draft) || *busy} onclick={add}>
                        { t("Add") }
                    </button>
                </div>
            </Modal>
            if *consent_open {
                if let Some(ask) = props.consent.as_ref() {
                    { consent_dialog(ask, &props.on_action, &consent_open) }
                }
            }
        </>
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::collections::HashMap;
    use std::rc::Rc;
    use wasm_bindgen::JsCast;
    use wasm_bindgen_test::wasm_bindgen_test;
    use web_sys::{Element, HtmlElement};

    const ME: i64 = 7;
    const ANNA: i64 = 9;

    /// What the dialog asked the app for.
    #[derive(Debug, Clone, PartialEq)]
    enum Asked {
        Load,
        Add(String),
        Remove(i64),
        RemoveAll,
        Consent,
    }

    struct Setup {
        owner: bool,
        may_add: bool,
        facts_on: bool,
        agreed: bool,
        list: Vec<Fact>,
        /// What the server answers an add with: None keeps it.
        refuse_add: Option<&'static str>,
    }

    impl Default for Setup {
        fn default() -> Self {
            Setup {
                owner: false,
                may_add: false,
                facts_on: true,
                agreed: true,
                list: Vec::new(),
                refuse_add: None,
            }
        }
    }

    fn fact(id: i64, added_by: i64, text: &str) -> Fact {
        Fact {
            id,
            text: text.into(),
            added_by,
            created_at: Some("2026-12-11T09:30:00Z".into()),
        }
    }

    fn consent() -> ConsentAsk {
        ConsentAsk {
            processor: "Microsoft — Azure OpenAI".into(),
            family_history: true,
            family_vision: false,
            transcribe: false,
            facts: true,
            lookups: Vec::new(),
        }
    }

    /// The facts dialog drawn into the page, over a server that answers at
    /// once — the list as `setup` holds it, an add kept or refused.
    async fn dialog(setup: Setup) -> (Element, Rc<RefCell<Vec<Asked>>>) {
        let document = web_sys::window().unwrap().document().unwrap();
        let root = document.create_element("div").unwrap();
        document.body().unwrap().append_child(&root).unwrap();
        let asked = Rc::new(RefCell::new(Vec::new()));
        let into = asked.clone();
        let list = setup.list.clone();
        let refuse_add = setup.refuse_add;
        let on_action = Callback::from(move |action: Action| match action {
            Action::LoadFacts { done } => {
                into.borrow_mut().push(Asked::Load);
                done.emit(Ok(list.clone()));
            }
            Action::AddFact { text, done } => {
                into.borrow_mut().push(Asked::Add(text.clone()));
                done.emit(match refuse_add {
                    Some(code) => Err(ApiError::Server {
                        code: code.into(),
                        message: String::new(),
                    }),
                    None => Ok(fact(50, ME, &text)),
                });
            }
            Action::RemoveFact { id, done } => {
                into.borrow_mut().push(Asked::Remove(id));
                done.emit(None);
            }
            Action::RemoveAllFacts { done } => {
                into.borrow_mut().push(Asked::RemoveAll);
                done.emit(None);
            }
            Action::SetAssistantConsent { .. } | Action::AgreeWithLookups => {
                into.borrow_mut().push(Asked::Consent)
            }
            _ => {}
        });
        let props = FactsDialogProps {
            my_user_id: ME,
            owner: setup.owner,
            facts_on: setup.facts_on,
            may_add: setup.may_add,
            names: HashMap::from([(ANNA, "Anna".to_string())]),
            agreed_to_assistant: setup.agreed,
            consent: Some(consent()),
            on_action,
            on_close: Callback::noop(),
        };
        yew::Renderer::<FactsDialog>::with_root_and_props(root.clone(), props).render();
        settle().await;
        (root, asked)
    }

    async fn settle() {
        gloo_timers::future::TimeoutFuture::new(30).await;
    }

    fn text(root: &Element) -> String {
        root.text_content().unwrap_or_default()
    }

    fn count(root: &Element, selector: &str) -> u32 {
        root.query_selector_all(selector).unwrap().length()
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

    fn button(root: &Element, label: &str) -> HtmlElement {
        let found = root.query_selector_all("button").unwrap();
        (0..found.length())
            .filter_map(|index| found.item(index))
            .find(|element| element.text_content().unwrap_or_default().trim() == label)
            .unwrap_or_else(|| panic!("no button reading {label:?}"))
            .dyn_into()
            .unwrap()
    }

    fn type_fact(root: &Element, value: &str) {
        let field: HtmlTextAreaElement = root
            .query_selector(".fact-field textarea")
            .unwrap()
            .expect("the field")
            .dyn_into()
            .unwrap();
        field.set_value(value);
        let init = web_sys::EventInit::new();
        init.set_bubbles(true);
        field
            .dispatch_event(&web_sys::Event::new_with_event_init_dict("input", &init).unwrap())
            .unwrap();
    }

    /// A MEMBER who may not add: the list as it was read on opening, each
    /// fact with who added it — "you", their name, or a former member,
    /// never a number — and a Remove on their own fact alone, asked about
    /// first; no field, and no "Remove All Facts…".
    #[wasm_bindgen_test]
    async fn a_member_reads_every_fact_and_removes_only_their_own() {
        let (root, asked) = dialog(Setup {
            list: vec![
                fact(1, ME, "The gate code is 4711."),
                fact(2, ANNA, "Mia is allergic to peanuts."),
                fact(3, 99, "Grandpa's birthday is 3 March."),
            ],
            ..Setup::default()
        })
        .await;
        let shown = text(&root);
        for words in [
            "The gate code is 4711.",
            "Mia is allergic to peanuts.",
            "Grandpa's birthday is 3 March.",
            "Added by you",
            "Added by Anna",
            "Added by a former member",
        ] {
            assert!(shown.contains(words), "{words}: {shown}");
        }
        assert_eq!(count(&root, ".fact-row button"), 1, "only their own");
        assert_eq!(count(&root, ".fact-field"), 0, "no field for a reader");
        assert!(!shown.contains("Remove All Facts…"));
        assert_eq!(*asked.borrow(), vec![Asked::Load]);

        click_text(&root, ".fact-row button", "Remove");
        settle().await;
        assert!(text(&root).contains("Remove this fact?"));
        assert!(asked.borrow().len() == 1, "asked first, nothing sent");
        click_text(&root, ".danger-button", "Remove");
        settle().await;
        assert_eq!(
            *asked.borrow(),
            vec![Asked::Load, Asked::Remove(1), Asked::Load],
            "removed, and the list read again"
        );
        assert!(
            !text(&root).contains("Remove this fact?"),
            "the question closed"
        );
        root.remove();
    }

    /// The OWNER removes any fact, and all of them — that one asked about
    /// in words that say it can't be undone.
    #[wasm_bindgen_test]
    async fn the_owner_removes_any_fact_and_all_of_them_after_asking() {
        let (root, asked) = dialog(Setup {
            owner: true,
            may_add: true,
            list: vec![fact(1, ME, "One."), fact(2, ANNA, "Two.")],
            ..Setup::default()
        })
        .await;
        assert_eq!(count(&root, ".fact-row button"), 2);
        click_text(&root, "button", "Remove All Facts…");
        settle().await;
        let shown = text(&root);
        assert!(shown.contains("Remove all of the family's facts?"));
        assert!(shown.contains("This can't be undone."));
        click_text(&root, ".danger-button", "Remove All Facts");
        settle().await;
        assert_eq!(
            *asked.borrow(),
            vec![Asked::Load, Asked::RemoveAll, Asked::Load]
        );
        root.remove();

        // Nothing to remove, nothing offered.
        let (root, _) = dialog(Setup {
            owner: true,
            may_add: true,
            ..Setup::default()
        })
        .await;
        assert!(!text(&root).contains("Remove All Facts…"));
        assert!(text(&root).contains("No facts yet"));
        assert!(text(&root).contains("Add things the assistant should know"));
        root.remove();
    }

    /// ADDING is held to the server's rules before anything is sent — 500
    /// characters as the server counts them, said in words and on the
    /// counter — and what is sent is the text the server would keep. A
    /// member who has not agreed to the assistant is asked first, and
    /// nothing goes until they have.
    #[wasm_bindgen_test]
    async fn adding_is_held_to_the_servers_rules_and_asks_consent_first() {
        let (root, asked) = dialog(Setup {
            may_add: true,
            agreed: false,
            ..Setup::default()
        })
        .await;
        type_fact(&root, &"a".repeat(501));
        settle().await;
        assert!(
            button(&root, "Add a Fact").has_attribute("disabled"),
            "over the limit"
        );
        assert!(text(&root).contains("501 / 500"), "{}", text(&root));
        assert!(text(&root).contains("A fact can be at most 500 characters."));
        type_fact(&root, &"🙂".repeat(500));
        settle().await;
        assert!(
            !button(&root, "Add a Fact").has_attribute("disabled"),
            "500 emoji are 500 characters, not 1000"
        );

        type_fact(&root, "  Mia is allergic to peanuts.\r\n");
        settle().await;
        button(&root, "Add a Fact").click();
        settle().await;
        assert_eq!(*asked.borrow(), vec![Asked::Load], "nothing sent yet");
        assert!(
            text(&root).contains("Microsoft — Azure OpenAI"),
            "the consent screen names who answers"
        );
        root.remove();

        let (root, asked) = dialog(Setup {
            may_add: true,
            ..Setup::default()
        })
        .await;
        type_fact(&root, "  Mia is allergic to peanuts.\r\n");
        settle().await;
        button(&root, "Add a Fact").click();
        settle().await;
        assert_eq!(
            *asked.borrow(),
            vec![
                Asked::Load,
                Asked::Add("Mia is allergic to peanuts.".into()),
                Asked::Load
            ]
        );
        let field: HtmlTextAreaElement = root
            .query_selector(".fact-field textarea")
            .unwrap()
            .unwrap()
            .dyn_into()
            .unwrap();
        assert_eq!(field.value(), "", "the field emptied once it was in");
        root.remove();
    }

    /// A REFUSAL is said in words, and the facts kept while the switch is
    /// off are said to be unused — in the owner's words and a member's.
    #[wasm_bindgen_test]
    async fn a_refusal_and_the_switch_being_off_are_said_in_words() {
        let (root, _) = dialog(Setup {
            may_add: true,
            refuse_add: Some("facts_full"),
            ..Setup::default()
        })
        .await;
        type_fact(&root, "One more.");
        settle().await;
        button(&root, "Add a Fact").click();
        settle().await;
        assert!(text(&root).contains(
            "The family has as many facts as this server keeps. Remove one to make room."
        ));
        root.remove();

        for (owner, words) in [
            (true, "until you turn on Use the family's facts."),
            (
                false,
                "until the family owner turns on Use the family's facts.",
            ),
        ] {
            let (root, _) = dialog(Setup {
                owner,
                facts_on: false,
                ..Setup::default()
            })
            .await;
            assert!(text(&root).contains(words), "{owner}: {}", text(&root));
            root.remove();
        }
        let (root, _) = dialog(Setup::default()).await;
        assert!(!text(&root).contains("isn't using them"));
        assert!(text(&root).contains("Nobody has saved anything for the assistant to know yet."));
        root.remove();
    }

    /// The server's codes, through the web's own error type: a protocol
    /// refusal in fc_text::facts' words, a server fault and a lost network
    /// as every other dialog here says them.
    #[wasm_bindgen_test]
    fn a_failure_is_worded_by_what_went_wrong() {
        let code = |code: &str| ApiError::Server {
            code: code.into(),
            message: "English for developers".into(),
        };
        assert_eq!(
            fact_failure(&code("assistant_consent_required"), facts::Action::Add),
            Failure::ConsentRequired
        );
        assert_eq!(
            fact_failure(&code("fact_not_found"), facts::Action::Remove),
            Failure::AlreadyGone
        );
        assert_eq!(
            fact_failure(&code("internal"), facts::Action::Add),
            Failure::Message(server_trouble_line().to_string())
        );
        assert_eq!(
            fact_failure(&ApiError::Network("offline".into()), facts::Action::Load),
            Failure::Message(t("Can't reach the server. Check your connection.").to_string())
        );
    }
}
