//! Settings: who is signed in, their picture, birthday and password, the
//! family they are in and the way out of it, the family's numbers, and the
//! account itself (ios MacSettingsView, with the iPhone's picture controls —
//! the Mac has none).
//!
//! Leaving is built from a FRESH read of the roster, never the one held:
//! who inherits, and whether anybody is left to, may have changed since
//! (docs/protocol.md, `POST /families/leave`) — and when the roster moves
//! while the dialog is open, it is built again. A read that FAILED is not a
//! family with nobody left in it: that dialog says leaving deletes the
//! family, and it is shown only when the server said so.
//!
//! The family here is the one on screen. For an account in several, leaving
//! says WHICH, and that its direct chats stay with anybody it shares
//! another family with; in one family the dialog is today's, word for word
//! (docs/protocol.md, "Several families"). This is also where a second
//! family starts: "New Family…" and "Join Another Family…".

use fc_text::i18n::{t, t1, tn, tp};
use fc_text::lookups;
use fc_text::media::display_size;
use wasm_bindgen_futures::spawn_local;
use web_sys::HtmlInputElement;
use yew::prelude::*;

use crate::actions::{Action, LeaveContext};
use crate::api::ApiError;
use crate::live::Panel;
use crate::model::{Allowance, Assistant, Family, Me, MemberStats, Stats};
use crate::notify;
use crate::prep;
use crate::time;
use crate::views::avatar::Avatar;
use crate::views::birthday::BirthdayDialog;
use crate::views::consent::{AssistantConsentDialog, LookupConsentDialog};
use crate::views::dialog::{Confirm, Modal};
use crate::views::password::ChangePasswordDialog;

pub const PRIVACY_URL: &str = "https://nettrash.me/appstore/familyconnect/privacy.html";
pub const SUPPORT_URL: &str = "https://nettrash.me/appstore/familyconnect/support.html";

#[derive(Properties, PartialEq)]
pub struct SettingsProps {
    pub account: Me,
    pub family: Option<Family>,
    /// The server's assistant, for the one thing this screen needs from
    /// it: WHO answers, so the consent row can name them (docs/protocol.md,
    /// "Consenting to the assistant"). None — or one that names nobody —
    /// means no such row at all.
    #[prop_or_default]
    pub assistant: Option<Assistant>,
    /// Bumped by every frame that changes who is in the family or owns it.
    pub roster_changes: u64,
    pub on_action: Callback<Action>,
    pub on_close: Callback<()>,
    /// Asks the app to sign out — which asks first.
    pub on_sign_out: Callback<()>,
    /// The account is in more than one family: leaving says which.
    #[prop_or_default]
    pub several: bool,
    /// "New Family…" is offered (fc_text::families::offers_new_family).
    #[prop_or_default]
    pub new_family: bool,
    /// "Join Another Family…" is offered.
    #[prop_or_default]
    pub join_another: bool,
}

#[derive(Clone, PartialEq)]
enum Open {
    Nothing,
    Birthday,
    Password,
    Statistics,
    Delete,
    /// The screen that asks whether this member's words may go to the
    /// model — reached from the row below, not only from a blocked send.
    AssistantConsent,
    /// The lookup question alone, for a member who has agreed to the
    /// assistant already (docs/protocol.md, "Looking things up").
    LookupConsent,
}

#[derive(Clone, PartialEq)]
enum Leave {
    Closed,
    /// The fresh roster is being read.
    Reading,
    Ready(LeaveContext),
    Leaving(LeaveContext),
}

/// What the leave dialog says (ios MacSettingsView).
pub fn leave_message(context: &LeaveContext) -> String {
    match context {
        LeaveContext::Member => t("You'll lose access to the family chat and your direct chats. Your history returns if you rejoin.").to_string(),
        LeaveContext::Successor(name) => t1(
            "%@ becomes the owner. You'll lose access to the family chat and your direct chats; your history returns if you rejoin.",
            name,
        ),
        LeaveContext::LastMember => t("You're the only member left. Leaving deletes the family and everything in it.").to_string(),
    }
}

/// A function, not a const: a translated string is not a constant.
fn leave_failed() -> &'static str {
    t("Couldn't leave right now. Try again.")
}

/// Leaving as the last member DELETES the family, which the protocol makes
/// "a different dialog and a different confirmation" (`next_owner_user_id`)
/// — not the ordinary leave with one sentence changed, which is the Mac's.
pub fn leave_title(context: &LeaveContext) -> &'static str {
    match context {
        LeaveContext::LastMember => t("Delete the family?"),
        _ => t("Leave the family?"),
    }
}

/// The leave dialog's title and words: today's in one family; in one of
/// several, which family, and that the direct chats shared through another
/// family stay. Leaving as its LAST member still deletes it, and says so
/// as it always has: that is a different dialog, not a sentence changed.
pub fn leave_wording(context: &LeaveContext, several: Option<&str>) -> (String, String) {
    match (context, several) {
        (LeaveContext::LastMember, _) | (_, None) => {
            (leave_title(context).to_string(), leave_message(context))
        }
        (_, Some(family)) => (
            fc_text::families::leave_title(family),
            fc_text::families::leave_message().to_string(),
        ),
    }
}

pub fn leave_button(context: &LeaveContext) -> &'static str {
    match context {
        LeaveContext::LastMember => t("Leave and Delete"),
        _ => t("Leave Family"),
    }
}

#[function_component(SettingsPane)]
pub fn settings_pane(props: &SettingsProps) -> Html {
    let open = use_state(|| Open::Nothing);
    let leave = use_state(|| Leave::Closed);
    let leave_error = use_state(|| Option::<String>::None);
    // Only the latest read may build the dialog: a slow answer from before
    // ownership moved is the one that must not.
    let leave_reads = use_mut_ref(|| 0u64);
    let picture_busy = use_state(|| false);
    let picture_error = use_state(|| Option::<String>::None);
    // The switch, and what the browser has already been told: a site whose
    // notifications were refused cannot ask again, and says so instead.
    let notify_on = use_state(|| notify::wanted() && notify::permission() == "granted");
    let notify_refused = use_state(|| notify::permission() == "denied");
    let ask_to_notify = {
        let notify_on = notify_on.clone();
        let notify_refused = notify_refused.clone();
        Callback::from(move |event: Event| {
            let input: HtmlInputElement = event.target_unchecked_into();
            if !input.checked() {
                notify::set_wanted(false);
                notify_on.set(false);
                return;
            }
            // Asked for from the click that asked for it — the only moment
            // a browser allows the question at all.
            let notify_on = notify_on.clone();
            let notify_refused = notify_refused.clone();
            spawn_local(async move {
                let allowed = notify::ask().await;
                notify::set_wanted(allowed);
                notify_on.set(allowed);
                notify_refused.set(notify::permission() == "denied");
            });
        })
    };

    let read_leave = {
        let leave = leave.clone();
        let leave_error = leave_error.clone();
        let leave_reads = leave_reads.clone();
        let on_action = props.on_action.clone();
        Callback::from(move |_: ()| {
            let this_read = {
                let mut reads = leave_reads.borrow_mut();
                *reads += 1;
                *reads
            };
            leave.set(Leave::Reading);
            leave_error.set(None);
            let leave = leave.clone();
            let leave_error = leave_error.clone();
            let leave_reads = leave_reads.clone();
            on_action.emit(Action::ReadLeaveContext {
                done: Callback::from(move |answer: Result<LeaveContext, ApiError>| {
                    if *leave_reads.borrow() != this_read {
                        return;
                    }
                    match answer {
                        Ok(context) => leave.set(Leave::Ready(context)),
                        Err(_) => {
                            leave.set(Leave::Closed);
                            leave_error.set(Some(leave_failed().to_string()));
                        }
                    }
                }),
            });
        })
    };
    // The roster moved while the dialog was up — ownership, or somebody
    // joining or leaving: who inherits, and what leaving means, may have
    // changed with it — read again, and say it again.
    {
        let leave = leave.clone();
        let read_leave = read_leave.clone();
        use_effect_with(props.roster_changes, move |_| {
            if matches!(*leave, Leave::Ready(_) | Leave::Reading) {
                read_leave.emit(());
            }
        });
    }

    let account = &props.account;
    let me = &account.user;
    let show = |what: Open| {
        let open = open.clone();
        Callback::from(move |_: MouseEvent| open.set(what.clone()))
    };
    let close_open = {
        let open = open.clone();
        Callback::from(move |_: ()| open.set(Open::Nothing))
    };

    // Stopping is one press and no dialog: agreeing has a screen to read
    // first, and stopping has nothing to say beyond what it cannot undo,
    // which the footnote already says.
    let withdraw_assistant_consent = {
        let on_action = props.on_action.clone();
        Callback::from(move |_: MouseEvent| {
            on_action.emit(Action::SetAssistantConsent { granted: false })
        })
    };
    // The same for lookups: one press, and the footnote says what it
    // cannot undo.
    let withdraw_lookup_consent = {
        let on_action = props.on_action.clone();
        Callback::from(move |_: MouseEvent| {
            on_action.emit(Action::SetAssistantLookupConsent { granted: false })
        })
    };
    let sources = props
        .assistant
        .as_ref()
        .map(|assistant| lookups::providers(&assistant.lookups))
        .unwrap_or_default();
    let family_history = props
        .family
        .as_ref()
        .is_some_and(|family| family.ai_history);

    let pick_picture = {
        let busy = picture_busy.clone();
        let error = picture_error.clone();
        let on_action = props.on_action.clone();
        Callback::from(move |event: Event| {
            let input: HtmlInputElement = event.target_unchecked_into();
            let Some(file) = input.files().and_then(|files| files.get(0)) else {
                return;
            };
            // The same file chosen twice is a change the second time too.
            input.set_value("");
            if *busy {
                return;
            }
            busy.set(true);
            error.set(None);
            let busy = busy.clone();
            let error = error.clone();
            let on_action = on_action.clone();
            spawn_local(async move {
                match prep::avatar(&file).await {
                    Ok(jpeg) => on_action.emit(Action::SetAvatar {
                        jpeg: Some(jpeg),
                        done: Callback::from(move |failure: Option<ApiError>| {
                            busy.set(false);
                            error.set(failure.map(|failure| picture_failure(&failure, true)));
                        }),
                    }),
                    Err(_) => {
                        busy.set(false);
                        error.set(Some(t("That image couldn't be read.").to_string()));
                    }
                }
            });
        })
    };
    let remove_picture = {
        let busy = picture_busy.clone();
        let error = picture_error.clone();
        let on_action = props.on_action.clone();
        Callback::from(move |_: MouseEvent| {
            if *busy {
                return;
            }
            busy.set(true);
            error.set(None);
            let busy = busy.clone();
            let error = error.clone();
            on_action.emit(Action::SetAvatar {
                jpeg: None,
                done: Callback::from(move |failure: Option<ApiError>| {
                    busy.set(false);
                    error.set(failure.map(|failure| picture_failure(&failure, false)));
                }),
            });
        })
    };

    let start_leave = {
        let read_leave = read_leave.clone();
        Callback::from(move |_: MouseEvent| read_leave.emit(()))
    };
    let cancel_leave = {
        let leave = leave.clone();
        let leave_reads = leave_reads.clone();
        let leave_error = leave_error.clone();
        Callback::from(move |_: ()| {
            *leave_reads.borrow_mut() += 1;
            leave.set(Leave::Closed);
            leave_error.set(None);
        })
    };
    let confirm_leave = {
        let leave = leave.clone();
        let leave_error = leave_error.clone();
        let on_action = props.on_action.clone();
        Callback::from(move |_: ()| {
            let Leave::Ready(context) = (*leave).clone() else {
                return;
            };
            leave.set(Leave::Leaving(context.clone()));
            let leave = leave.clone();
            let leave_error = leave_error.clone();
            on_action.emit(Action::LeaveFamily {
                done: Callback::from(move |answer: Result<Option<String>, ApiError>| {
                    // Not the dialog again: what it said was read before
                    // the attempt, and may not be true now. Leaving again
                    // reads afresh.
                    if answer.is_err() {
                        leave.set(Leave::Closed);
                        leave_error.set(Some(leave_failed().to_string()));
                    }
                }),
            });
        })
    };

    let birthday = me
        .birthday
        .map(|held| time::birthday(held.month, held.day))
        .unwrap_or_else(|| t("Not set").to_string());
    let has_picture = me.avatar_version > 0;
    let close = props.on_close.reform(|_: MouseEvent| ());

    let several = props
        .family
        .as_ref()
        .filter(|_| props.several)
        .map(|family| family.name.clone());
    let leave_dialog = match &*leave {
        Leave::Ready(context) | Leave::Leaving(context) => {
            let (title, message) = leave_wording(context, several.as_deref());
            html! {
            <Confirm
                {title}
                {message}
                confirm={leave_button(context)}
                busy={matches!(*leave, Leave::Leaving(_))}
                error={(*leave_error).clone()}
                on_confirm={confirm_leave}
                on_cancel={cancel_leave}
            />
            }
        }
        _ => Html::default(),
    };
    let open_panel = |panel: Panel| {
        props
            .on_action
            .reform(move |_: MouseEvent| Action::OpenPanel(panel))
    };
    let dialog = match &*open {
        Open::Nothing => Html::default(),
        Open::Birthday => html! {
            <BirthdayDialog
                current={me.birthday}
                on_action={props.on_action.clone()}
                on_close={close_open.clone()}
            />
        },
        Open::Password => html! {
            <ChangePasswordDialog on_action={props.on_action.clone()} on_close={close_open.clone()} />
        },
        Open::Statistics => html! {
            <StatisticsDialog on_action={props.on_action.clone()} on_close={close_open.clone()} />
        },
        Open::Delete => html! {
            <DeleteAccountDialog
                owner={account.is_owner()}
                on_action={props.on_action.clone()}
                on_close={close_open.clone()}
            />
        },
        Open::AssistantConsent => {
            let processor = props
                .assistant
                .as_ref()
                .and_then(|assistant| assistant.processor.clone())
                .unwrap_or_default();
            let on_agree = {
                let on_action = props.on_action.clone();
                let close_open = close_open.clone();
                Callback::from(move |with_lookups: bool| {
                    close_open.emit(());
                    on_action.emit(Action::agreement(with_lookups));
                })
            };
            html! {
                <AssistantConsentDialog
                    {processor}
                    {family_history}
                    family_vision={props.family.as_ref().is_some_and(|family| family.ai_vision)}
                    transcribe={props.assistant.as_ref().is_some_and(|assistant| assistant.transcribe)}
                    facts={props.assistant.as_ref().is_some_and(|assistant| assistant.facts)}
                    lookups={sources.clone()}
                    {on_agree}
                    on_cancel={close_open.clone()}
                />
            }
        }
        Open::LookupConsent => {
            let on_agree = {
                let on_action = props.on_action.clone();
                let close_open = close_open.clone();
                Callback::from(move |_: ()| {
                    close_open.emit(());
                    on_action.emit(Action::SetAssistantLookupConsent { granted: true });
                })
            };
            html! {
                <LookupConsentDialog
                    lookups={sources.clone()}
                    {family_history}
                    {on_agree}
                    on_cancel={close_open.clone()}
                />
            }
        }
    };
    let lookup_row = lookups::settings(
        account.assistant_consent_at.is_some(),
        account.assistant_lookup_consent_at.is_some(),
        &sources,
    );
    let named_sources = lookups::names(&sources);

    html! {
        <section class="pane settings-pane" aria-labelledby="settings-title">
            <header class="pane-head">
                <h2 id="settings-title">{ t("Settings") }</h2>
                <button class="link" onclick={close}>{ t("Done") }</button>
            </header>
            <div class="pane-body">
                <div class="identity">
                    <Avatar title={me.display_name.clone()} user_id={Some(me.id)} version={me.avatar_version} size={56} />
                    <div class="identity-text">
                        <strong>{ me.display_name.clone() }</strong>
                        <span class="muted">{ format!("@{}", me.username) }</span>
                    </div>
                    if account.is_owner() {
                        <span class="capsule">{ t("Owner") }</span>
                    }
                </div>

                <section class="group" aria-labelledby="settings-profile">
                    <h3 id="settings-profile">{ t("Profile") }</h3>
                    <div class="setting-row">
                        <span>{ t("Photo") }</span>
                        <span class="row-actions">
                            <label class={classes!("button-like", picture_busy.then_some("is-disabled"))}>
                                { if has_picture { t("Change Photo") } else { t("Add Photo") } }
                                <input
                                    type="file"
                                    accept="image/*"
                                    class="visually-hidden"
                                    disabled={*picture_busy}
                                    onchange={pick_picture}
                                />
                            </label>
                            if has_picture {
                                <button class="link danger" disabled={*picture_busy} onclick={remove_picture}>
                                    { t("Remove Photo") }
                                </button>
                            }
                        </span>
                    </div>
                    if let Some(message) = (*picture_error).clone() {
                        <p class="error" role="alert">{ message }</p>
                    }
                    <div class="setting-row">
                        <span>{ t("Birthday") }</span>
                        <span class="row-actions">
                            <span class="muted">{ birthday }</span>
                            <button class="link" onclick={show(Open::Birthday)}>
                                { if me.birthday.is_some() { t("Change Birthday…") } else { t("Add Birthday…") } }
                            </button>
                        </span>
                    </div>
                    <div class="setting-row">
                        <button class="link" onclick={show(Open::Password)}>{ t("Change Password…") }</button>
                    </div>
                </section>

                if let Some(family) = &props.family {
                    <section class="group" aria-labelledby="settings-family">
                        <h3 id="settings-family">{ t("Family") }</h3>
                        <div class="setting-row">
                            <span>{ t("Name") }</span>
                            <span class="muted">{ family.name.clone() }</span>
                        </div>
                        <div class="setting-row">
                            <button
                                class="link danger"
                                disabled={matches!(*leave, Leave::Reading | Leave::Leaving(_))}
                                onclick={start_leave}
                            >{ t("Leave Family") }</button>
                        </div>
                        if let (Some(message), Leave::Closed) = ((*leave_error).clone(), &*leave) {
                            <p class="error" role="alert">{ message }</p>
                        }
                        // The way in to another family — here even with one
                        // family and nothing pending, where there is no
                        // switcher to find it in.
                        if props.new_family || props.join_another {
                            <div class="setting-row">
                                <span class="row-actions">
                                    if props.new_family {
                                        <button class="link" onclick={open_panel(Panel::NewFamily)}>{ t("New Family…") }</button>
                                    }
                                    if props.join_another {
                                        <button class="link" onclick={open_panel(Panel::JoinFamily)}>{ t("Join Another Family…") }</button>
                                    }
                                </span>
                            </div>
                        }
                    </section>
                }

                <section class="group" aria-labelledby="settings-statistics">
                    <h3 id="settings-statistics">{ t("Statistics") }</h3>
                    <div class="setting-row">
                        <button class="link" onclick={show(Open::Statistics)}>{ t("Statistics…") }</button>
                    </div>
                </section>

                <section class="group" aria-labelledby="settings-notify">
                    <h3 id="settings-notify">{ t("Notifications") }</h3>
                    <label class="setting-row toggle">
                        <span>{ t("Tell me when a message arrives") }</span>
                        <input
                            type="checkbox"
                            role="switch"
                            disabled={!notify::supported() || *notify_refused}
                            checked={*notify_on}
                            onchange={ask_to_notify}
                        />
                    </label>
                    <p class="footnote">
                        if !notify::supported() {
                            { t("This browser doesn't show notifications.") }
                        } else if *notify_refused {
                            { t("Notifications are blocked for this site. Allow them in your browser's site settings and switch this on again.") }
                        } else {
                            { t("While this tab is not in front, a notification says who wrote — never what they wrote, which stays on this page.") }
                        }
                    </p>
                </section>

                if let Some(processor) = props
                    .assistant
                    .as_ref()
                    .and_then(|assistant| assistant.processor.clone())
                    .filter(|processor| !processor.trim().is_empty())
                {
                    <section class="group" aria-labelledby="settings-assistant">
                        <h3 id="settings-assistant">{ t("Assistant") }</h3>
                        if let Some(agreed) = account.assistant_consent_at.clone() {
                            <div class="setting-row">
                                <span>{ t("Agreed") }</span>
                                <span class="meta">{ time::stamp(&agreed) }</span>
                            </div>
                            <div class="setting-row">
                                <button class="link danger" onclick={withdraw_assistant_consent.clone()}>
                                    { t("Stop Sending My Messages") }
                                </button>
                            </div>
                            <p class="footnote">
                                { t1("What you write to the assistant is sent to %@. Stopping takes effect at once; what has already been sent cannot be taken back.", &processor) }
                            </p>
                        } else {
                            <div class="setting-row">
                                <button class="link" onclick={show(Open::AssistantConsent)}>
                                    { t("Review and Agree…") }
                                </button>
                            </div>
                            <p class="footnote">
                                { t1("Until you agree, nothing you write is sent to %@ and the assistant does not answer you.", &processor) }
                            </p>
                        }
                    </section>
                    if let Some(row) = lookup_row {
                        <section class="group lookup-consent" aria-labelledby="settings-lookups">
                            <h3 id="settings-lookups">{ lookups::heading() }</h3>
                            if let (lookups::Settings::Allowed, Some(agreed)) = (row, account.assistant_lookup_consent_at.clone()) {
                                <div class="setting-row">
                                    <span>{ t("Agreed") }</span>
                                    <span class="meta">{ time::stamp(&agreed) }</span>
                                </div>
                                <div class="setting-row">
                                    <button class="link danger stop-lookups" onclick={withdraw_lookup_consent.clone()}>
                                        { t("Stop Lookups") }
                                    </button>
                                </div>
                            } else {
                                <div class="setting-row">
                                    <button class="link allow-lookups" onclick={show(Open::LookupConsent)}>
                                        { t("Review and Allow Lookups…") }
                                    </button>
                                </div>
                            }
                            <p class="footnote">{ lookups::settings_footnote(row, &named_sources) }</p>
                        </section>
                    }
                }

                <section class="group" aria-labelledby="settings-privacy">
                    <h3 id="settings-privacy">{ t("Privacy") }</h3>
                    <div class="setting-row">
                        <a href={PRIVACY_URL} target="_blank" rel="noopener noreferrer">{ t("Privacy Policy") }</a>
                    </div>
                    <div class="setting-row">
                        <a href={SUPPORT_URL} target="_blank" rel="noopener noreferrer">{ t("Support") }</a>
                    </div>
                </section>

                <section class="group">
                    <div class="setting-row">
                        <button class="link" onclick={props.on_sign_out.reform(|_: MouseEvent| ())}>{ t("Log Out") }</button>
                    </div>
                    <div class="setting-row">
                        <button class="link danger" onclick={show(Open::Delete)}>{ t("Delete Account…") }</button>
                    </div>
                </section>

                <p class="version">{ t1("Family Connect for the web %@", env!("CARGO_PKG_VERSION")) }</p>
            </div>
            { leave_dialog }
            { dialog }
        </section>
    }
}

/// Why a picture did not go up, or come down (ios AvatarFailure).
pub fn picture_failure(error: &ApiError, uploading: bool) -> String {
    match error.code() {
        Some("avatar_too_large") | Some(crate::api::TOO_LARGE) => {
            t("That photo is too large for this server.").to_string()
        }
        Some("invalid_image") => t("That file isn't a photo we can use.").to_string(),
        _ => match error {
            ApiError::Network(_) => t("Can't reach the server. Check your connection.").to_string(),
            ApiError::Throttled { .. } => error.detail(),
            _ if uploading => t("Couldn't upload the photo.").to_string(),
            _ => t("Couldn't remove the photo.").to_string(),
        },
    }
}

#[derive(Properties, PartialEq)]
struct DeleteProps {
    owner: bool,
    on_action: Callback<Action>,
    on_close: Callback<()>,
}

/// Deleting the account: what happens, said before it does; the password,
/// because being signed in is not proof; and one last question.
#[function_component(DeleteAccountDialog)]
fn delete_account_dialog(props: &DeleteProps) -> Html {
    let password = use_state(String::new);
    let asking = use_state(|| false);
    let busy = use_state(|| false);
    let error = use_state(|| Option::<String>::None);
    let on_input = {
        let password = password.clone();
        Callback::from(move |event: InputEvent| {
            let input: HtmlInputElement = event.target_unchecked_into();
            password.set(input.value());
        })
    };
    let ask = {
        let asking = asking.clone();
        let password = password.clone();
        Callback::from(move |event: SubmitEvent| {
            event.prevent_default();
            if !password.is_empty() {
                asking.set(true);
            }
        })
    };
    let delete = {
        let (password, asking, busy, error) = (
            password.clone(),
            asking.clone(),
            busy.clone(),
            error.clone(),
        );
        let on_action = props.on_action.clone();
        Callback::from(move |_: ()| {
            if *busy {
                return;
            }
            busy.set(true);
            let (asking, busy, error) = (asking.clone(), busy.clone(), error.clone());
            on_action.emit(Action::DeleteAccount {
                password: (*password).clone(),
                done: Callback::from(move |failure: Option<ApiError>| {
                    busy.set(false);
                    asking.set(false);
                    if let Some(failure) = failure {
                        error.set(Some(match failure.code() {
                            Some("invalid_credentials") => {
                                t("That password is not right.").to_string()
                            }
                            Some("validation") => t("Type your password to confirm.").to_string(),
                            _ => t("Couldn't delete your account. Try again.").to_string(),
                        }));
                    }
                }),
            });
        })
    };
    let back = {
        let asking = asking.clone();
        Callback::from(move |_: ()| asking.set(false))
    };
    let cancel = props.on_close.reform(|_: MouseEvent| ());
    html! {
        <>
            <Modal title={t("Delete Account")} on_cancel={props.on_close.clone()} busy={*busy}>
                <form class="dialog-form" onsubmit={ask}>
                    <h3>{ t("What happens") }</h3>
                    <ul class="consequences">
                        <li>{ t("Your account, password, profile picture and birthday are deleted, and every device you are signed in on is signed out.") }</li>
                        <li>{ t("Your direct chats are deleted — for the other person too. So is your private chat with the assistant.") }</li>
                        <li>{ t("Your messages in the family chat, your board notes and your reactions stay. They are shown from then on as “Deleted account”.") }</li>
                        if props.owner {
                            <li>{ t("You own this family: ownership passes to the longest-standing remaining member. If you are its last member, the family is deleted with you — its chat, its board and its invite code.") }</li>
                        }
                    </ul>
                    <p class="footnote">{ t("There is no grace period and no way to cancel afterwards.") }</p>
                    <label class="field">
                        { t("Password") }
                        <input type="password" autocomplete="current-password" value={(*password).clone()} oninput={on_input} />
                    </label>
                    <p class="footnote">{ t("Type your password to confirm it is you. Being signed in is not proof.") }</p>
                    if let Some(message) = (*error).clone() {
                        <p class="error" role="alert">{ message }</p>
                    }
                    <div class="dialog-actions">
                        <button type="button" class="secondary" disabled={*busy} onclick={cancel}>{ t("Cancel") }</button>
                        <button type="submit" class="danger-button" disabled={*busy || password.is_empty()}>
                            { t("Delete") }
                        </button>
                    </div>
                </form>
            </Modal>
            if *asking {
                <Confirm
                    title={t("Delete your account?")}
                    message={t("This happens immediately and cannot be undone.")}
                    confirm={t("Delete Account")}
                    busy={*busy}
                    on_confirm={delete}
                    on_cancel={back}
                />
            }
        </>
    }
}

#[derive(Properties, PartialEq)]
struct StatisticsProps {
    on_action: Callback<Action>,
    on_close: Callback<()>,
}

#[derive(Clone, PartialEq)]
enum Numbers {
    Loading,
    Failed,
    Shown(Box<Stats>),
}

/// The family's numbers, read afresh on every opening. The rows are never
/// added up into the totals: a member the reader blocked is left out of the
/// rows and not of the totals (docs/protocol.md, `GET /families/mine/stats`).
#[function_component(StatisticsDialog)]
fn statistics_dialog(props: &StatisticsProps) -> Html {
    let numbers = use_state(|| Numbers::Loading);
    let load = {
        let numbers = numbers.clone();
        let on_action = props.on_action.clone();
        Callback::from(move |_: ()| {
            numbers.set(Numbers::Loading);
            let numbers = numbers.clone();
            on_action.emit(Action::LoadStats {
                done: Callback::from(move |answer: Result<Stats, ApiError>| {
                    numbers.set(match answer {
                        Ok(stats) => Numbers::Shown(Box::new(stats)),
                        Err(_) => Numbers::Failed,
                    })
                }),
            });
        })
    };
    {
        let load = load.clone();
        use_effect_with((), move |_| load.emit(()));
    }
    let retry = load.reform(|_: MouseEvent| ());
    let close = props.on_close.reform(|_: MouseEvent| ());
    let body = match &*numbers {
        Numbers::Loading => html! { <p class="muted" role="status">{ t("Loading…") }</p> },
        Numbers::Failed => html! {
            <div class="unavailable">
                <strong>{ t("Couldn't load statistics") }</strong>
                <p class="muted">{ t("Check your connection and try again.") }</p>
                <button onclick={retry}>{ t("Retry") }</button>
            </div>
        },
        Numbers::Shown(stats) => statistics(stats),
    };
    html! {
        <Modal title={t("Statistics")} class={classes!("statistics")} on_cancel={props.on_close.clone()}>
            { body }
            <div class="dialog-actions">
                <button class="primary" onclick={close}>{ t("Done") }</button>
            </div>
        </Modal>
    }
}

fn number_row(label: &str, value: String) -> Html {
    html! {
        <div class="setting-row">
            <span>{ label.to_string() }</span>
            <span class="number">{ value }</span>
        </div>
    }
}

fn statistics(stats: &Stats) -> Html {
    let totals = &stats.totals;
    let files = &totals.attachments;
    let ai = &totals.ai;
    let sent = files.bytes.max(0) as u64;
    let saved = files
        .stored_bytes
        .map(|stored| sent.saturating_sub(stored.max(0) as u64))
        .filter(|saved| *saved > 0);
    html! {
        <>
            <section class="group">
                <h3>{ t("The family") }</h3>
                { number_row(t("Members"), totals.members.to_string()) }
                { number_row(t("Messages"), totals.messages.to_string()) }
                { number_row(t("Board notes"), totals.board_notes.to_string()) }
            </section>
            <section class="group">
                <h3>{ t("Attachments") }</h3>
                { number_row(t("Photos"), files.photo.to_string()) }
                { number_row(t("Videos"), files.video.to_string()) }
                { number_row(t("Audio"), files.audio.to_string()) }
                { number_row(t("Files"), files.file.to_string()) }
                { number_row(t("Locations"), files.location.to_string()) }
                { number_row(t("Sent"), display_size(sent)) }
                if let Some(stored) = files.stored_bytes {
                    { number_row(t("On disk"), display_size(stored.max(0) as u64)) }
                }
                if let Some(saved) = saved {
                    <p class="footnote">{ t1("%@ saved by storing one copy of identical files.", &display_size(saved)) }</p>
                }
            </section>
            if ai.questions > 0 || ai.images > 0 || ai.transcripts > 0 || ai.searches > 0 {
                <section class="group">
                    <h3>{ t("Assistant") }</h3>
                    { number_row(t("Questions"), ai.questions.to_string()) }
                    { number_row(t("Tokens"), (ai.prompt_tokens + ai.completion_tokens).to_string()) }
                    if ai.images > 0 {
                        { number_row(t("Pictures"), ai.images.to_string()) }
                    }
                    // Billed by length, not tokens — so the length is shown.
                    if ai.transcripts > 0 {
                        { number_row(t("Recordings as text"), ai.transcripts.to_string()) }
                        { number_row(t("Recording time"), recording_time(ai.transcript_duration_ms)) }
                    }
                    // Billed per search, as pictures are per picture.
                    if ai.searches > 0 {
                        { number_row(t("Web searches"), ai.searches.to_string()) }
                    }
                </section>
            }
            { stats.allowance.as_ref().map(allowance).unwrap_or_default() }
            <section class="group">
                <h3>{ t("Who sends what") }</h3>
                { for stats.members.iter().map(|member| html! {
                    <div class="setting-row stat-member">
                        <span>
                            <strong>{ member.display_name.clone() }</strong>
                            <span class="footnote">{ member_line(member) }</span>
                        </span>
                        <span class="number">{ member.messages }</span>
                    </div>
                }) }
            </section>
        </>
    }
}

/// A paid family's allowance: a row for each limit the operator has on, and
/// when the monthly ones start again (docs/protocol.md, "Family
/// statistics"). The month is a UTC month, and its first day is shown as
/// that UTC calendar day — the 1st — in the reader's language.
fn allowance(allowance: &Allowance) -> Html {
    let renews = allowance
        .renews_at
        .as_deref()
        .map(|at| crate::time::utc_day_in_sentence(at, js_sys::Date::now()))
        .filter(|day| !day.is_empty());
    html! {
        <section class="group allowance">
            <h3>{ fc_text::paid::allowance_title() }</h3>
            { for allowance.limits().rows().into_iter().map(|(label, value)| number_row(label, value)) }
            if let Some(day) = renews {
                <p class="footnote">{ fc_text::paid::renews_on(&day) }</p>
            }
        </section>
    }
}

/// The total length of the recordings sent for their text, as a duration
/// — `3:42`, or `1:03:42` past an hour — rounded to the nearest second.
pub fn recording_time(duration_ms: i64) -> String {
    fc_text::call_record::duration((duration_ms.max(0) + 500) / 1000)
}

/// What one member sends, besides words (ios StatisticsView).
pub fn member_line(member: &MemberStats) -> String {
    let mut parts = Vec::new();
    let files = &member.attachments;
    if files.count > 0 {
        // The count chooses the form; the arguments are the key's own, and
        // a translation may say the size first.
        parts.push(tp(
            "%lld attachments, %@",
            files.count,
            &[
                &files.count.to_string(),
                &display_size(files.bytes.max(0) as u64),
            ],
        ));
    }
    if member.ai.questions > 0 {
        parts.push(tn("%lld questions to the assistant", member.ai.questions));
    }
    if member.ai.images > 0 {
        parts.push(tn("%lld pictures from the assistant", member.ai.images));
    }
    if member.ai.transcripts > 0 {
        parts.push(tn("%lld recordings as text", member.ai.transcripts));
    }
    if member.ai.searches > 0 {
        parts.push(tn("%lld web searches", member.ai.searches));
    }
    if parts.is_empty() {
        t("Words only").to_string()
    } else {
        parts.join(" · ")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{AiCounts, AttachmentCounts};
    use wasm_bindgen_test::wasm_bindgen_test;

    #[wasm_bindgen_test]
    fn leaving_says_what_it_means_for_who_is_leaving() {
        assert_eq!(
            leave_message(&LeaveContext::Successor("Bob".into())),
            "Bob becomes the owner. You'll lose access to the family chat and your direct chats; your history returns if you rejoin."
        );
        assert!(leave_message(&LeaveContext::LastMember).contains("deletes the family"));
        assert!(!leave_message(&LeaveContext::Member).contains("deletes"));
        // Deleting the family is its own question, and its own button.
        assert_eq!(leave_title(&LeaveContext::LastMember), "Delete the family?");
        assert_eq!(leave_button(&LeaveContext::LastMember), "Leave and Delete");
        assert_eq!(
            leave_button(&LeaveContext::Successor("Bob".into())),
            "Leave Family"
        );
    }

    #[wasm_bindgen_test]
    fn a_members_line_counts_what_they_send_besides_words() {
        let mut member = MemberStats {
            user_id: 1,
            display_name: "Anna".into(),
            messages: 3,
            attachments: AttachmentCounts::default(),
            ai: AiCounts::default(),
        };
        assert_eq!(member_line(&member), "Words only");
        member.attachments.count = 1;
        member.attachments.bytes = 1_234_567;
        member.ai.questions = 2;
        member.ai.images = 1;
        assert_eq!(
            member_line(&member),
            "1 attachment, 1.2 MB · 2 questions to the assistant · 1 picture from the assistant"
        );
        member.ai.transcripts = 3;
        assert!(member_line(&member).ends_with(" · 3 recordings as text"));
        member.ai.searches = 1;
        assert!(member_line(&member).ends_with(" · 3 recordings as text · 1 web search"));
        member.ai.searches = 9;
        assert!(member_line(&member).ends_with(" · 9 web searches"));
    }

    /// The searches line counts in each language's own forms.
    #[wasm_bindgen_test]
    fn web_searches_are_counted_in_the_readers_forms() {
        use fc_text::i18n::{use_lang, Lang};
        let mut member = MemberStats {
            user_id: 1,
            display_name: "Anna".into(),
            messages: 0,
            attachments: AttachmentCounts::default(),
            ai: AiCounts::default(),
        };
        let said = |member: &MemberStats, lang: Lang| {
            use_lang(lang);
            let line = member_line(member);
            use_lang(Lang::En);
            line
        };
        member.ai.searches = 0;
        assert_eq!(said(&member, Lang::En), "Words only", "none is not a line");
        for (count, english, russian, serbian) in [
            (
                1,
                "1 web search",
                "1 поиск в интернете",
                "1 претрага на вебу",
            ),
            (
                2,
                "2 web searches",
                "2 поиска в интернете",
                "2 претраге на вебу",
            ),
            (
                5,
                "5 web searches",
                "5 поисков в интернете",
                "5 претрага на вебу",
            ),
            (
                21,
                "21 web searches",
                "21 поиск в интернете",
                "21 претрага на вебу",
            ),
        ] {
            member.ai.searches = count;
            assert_eq!(said(&member, Lang::En), english);
            assert_eq!(said(&member, Lang::Ru), russian);
            assert_eq!(said(&member, Lang::Sr), serbian);
        }
    }

    #[wasm_bindgen_test]
    fn recording_time_is_a_duration() {
        assert_eq!(recording_time(0), "0:00");
        assert_eq!(recording_time(-5), "0:00");
        assert_eq!(recording_time(222_400), "3:42");
        assert_eq!(recording_time(3_822_000), "1:03:42");
    }

    #[wasm_bindgen_test]
    fn a_picture_refused_is_said_for_what_it_was() {
        let server = |code: &str| ApiError::Server {
            code: code.into(),
            message: String::new(),
        };
        assert_eq!(
            picture_failure(&server("avatar_too_large"), true),
            "That photo is too large for this server."
        );
        assert_eq!(
            picture_failure(&server("internal"), false),
            "Couldn't remove the photo."
        );
    }

    /// THE MEMBER'S LOOKUP ROW (docs/protocol.md, "Consenting to the
    /// assistant", amended 2026-10-03): absent until the assistant consent
    /// stands and wherever the server has no source; before agreeing, a
    /// door to the lookup question alone, whose "I Agree" sends exactly the
    /// lookup consent; after, the date and "Stop Lookups", which withdraws
    /// only that.
    #[wasm_bindgen_test]
    async fn the_lookup_row_asks_alone_and_stops_alone() {
        use std::cell::RefCell;
        use std::rc::Rc;
        use wasm_bindgen::JsCast;

        let document = web_sys::window().unwrap().document().unwrap();
        let assistant = |lookups: &[&str]| Assistant {
            user_id: 2,
            display_name: "Assistant".into(),
            mention: Some("@ai".into()),
            draw: None,
            vision: false,
            images: false,
            processor: Some("Microsoft — Azure OpenAI".into()),
            transcribe: false,
            transcribe_max_bytes: None,
            lookups: lookups.iter().map(|name| name.to_string()).collect(),
            greeting_weather: false,
            instructions: false,
            facts: false,
        };
        let account = |assistant_at: Option<&str>, lookup_at: Option<&str>| Me {
            user: crate::model::User {
                id: 7,
                username: "me".into(),
                display_name: "Me".into(),
                ..Default::default()
            },
            assistant_consent_at: assistant_at.map(str::to_owned),
            assistant_lookup_consent_at: lookup_at.map(str::to_owned),
            ..Default::default()
        };
        let mount = |account: Me, assistant: Assistant| {
            let log = Rc::new(RefCell::new(Vec::<Action>::new()));
            let sink = log.clone();
            let root = document.create_element("div").unwrap();
            document.body().unwrap().append_child(&root).unwrap();
            let props = SettingsProps {
                account,
                family: Some(Family {
                    id: 3,
                    name: "The Smiths".into(),
                    ai_history: true,
                    ..Default::default()
                }),
                assistant: Some(assistant),
                roster_changes: 0,
                on_action: Callback::from(move |action| sink.borrow_mut().push(action)),
                on_close: Callback::noop(),
                on_sign_out: Callback::noop(),
                several: false,
                new_family: false,
                join_another: false,
            };
            yew::Renderer::<SettingsPane>::with_root_and_props(root.clone(), props).render();
            (root, log)
        };
        let click = |root: &web_sys::Element, selector: &str| {
            root.query_selector(selector)
                .unwrap()
                .unwrap_or_else(|| panic!("no {selector}"))
                .dyn_into::<web_sys::HtmlElement>()
                .unwrap()
                .click();
        };
        let three = ["Brave Search", "Open-Meteo", "Wikipedia"];

        // Agreed to the assistant, not to lookups.
        let (root, log) = mount(
            account(Some("2026-10-03T09:00:00Z"), None),
            assistant(&three),
        );
        gloo_timers::future::TimeoutFuture::new(30).await;
        let row = root
            .query_selector(".lookup-consent")
            .unwrap()
            .expect("the row");
        let said = row.text_content().unwrap_or_default();
        assert!(said.contains("Looking things up"));
        assert!(said.contains("Review and Allow Lookups…"));
        assert!(said.contains(
            "nothing from your questions is sent to Brave Search, Open-Meteo and Wikipedia."
        ));
        assert!(row.query_selector(".stop-lookups").unwrap().is_none());
        click(&root, ".allow-lookups");
        gloo_timers::future::TimeoutFuture::new(30).await;
        let dialog = root.text_content().unwrap_or_default();
        assert!(
            dialog.contains("in the family chat or a group, possibly from recent messages too — to Brave Search, Open-Meteo and Wikipedia"),
            "{dialog}"
        );
        let agree = root.query_selector_all(".dialog-actions button").unwrap();
        let labels: Vec<String> = (0..agree.length())
            .map(|index| {
                agree
                    .item(index)
                    .unwrap()
                    .text_content()
                    .unwrap_or_default()
            })
            .collect();
        assert_eq!(labels, ["Not Now", "I Agree"], "the lookup question alone");
        agree
            .item(1)
            .unwrap()
            .dyn_into::<web_sys::HtmlElement>()
            .unwrap()
            .click();
        gloo_timers::future::TimeoutFuture::new(30).await;
        assert_eq!(
            *log.borrow(),
            vec![Action::SetAssistantLookupConsent { granted: true }],
            "the lookup consent, and nothing else"
        );
        root.remove();

        // Agreed to both: the date, and a stop that stops only lookups.
        let (root, log) = mount(
            account(Some("2026-10-03T09:00:00Z"), Some("2026-10-03T09:30:00Z")),
            assistant(&three),
        );
        gloo_timers::future::TimeoutFuture::new(30).await;
        let said = root
            .query_selector(".lookup-consent")
            .unwrap()
            .expect("the row")
            .text_content()
            .unwrap_or_default();
        assert!(said.contains("Agreed"));
        assert!(said.contains("Stopping takes effect at once"));
        click(&root, ".stop-lookups");
        gloo_timers::future::TimeoutFuture::new(30).await;
        assert_eq!(
            *log.borrow(),
            vec![Action::SetAssistantLookupConsent { granted: false }]
        );
        root.remove();

        // No row before the assistant consent, nor on a server without a
        // source.
        for (agreed, sources) in [(None, &three[..]), (Some("2026-10-03T09:00:00Z"), &[][..])] {
            let (root, _log) = mount(account(agreed, None), assistant(sources));
            gloo_timers::future::TimeoutFuture::new(30).await;
            assert!(root.query_selector(".lookup-consent").unwrap().is_none());
            root.remove();
        }
    }

    /// The statistics screen counts searches only where there are some.
    #[wasm_bindgen_test]
    async fn the_statistics_show_searches_where_there_were_some() {
        let document = web_sys::window().unwrap().document().unwrap();
        let draw = |searches: i64| {
            let stats = Stats {
                generated_at: None,
                totals: crate::model::StatsTotals {
                    ai: AiCounts {
                        questions: 3,
                        searches,
                        ..AiCounts::default()
                    },
                    ..Default::default()
                },
                members: Vec::new(),
                allowance: None,
            };
            let root = document.create_element("div").unwrap();
            document.body().unwrap().append_child(&root).unwrap();
            #[derive(Properties, PartialEq)]
            struct Shown {
                stats: Stats,
            }
            #[function_component(Show)]
            fn show(props: &Shown) -> Html {
                statistics(&props.stats)
            }
            yew::Renderer::<Show>::with_root_and_props(root.clone(), Shown { stats }).render();
            root
        };
        let root = draw(9);
        gloo_timers::future::TimeoutFuture::new(30).await;
        let said = root.text_content().unwrap_or_default();
        assert!(said.contains("Web searches9"), "{said}");
        root.remove();
        let root = draw(0);
        gloo_timers::future::TimeoutFuture::new(30).await;
        assert!(!root
            .text_content()
            .unwrap_or_default()
            .contains("Web searches"));
        root.remove();
    }

    /// A PAID family's statistics end their numbers with the allowance — a
    /// row for each limit the server sent, and the day it renews — and a
    /// free family's have no such section (docs/protocol.md, "Family
    /// statistics").
    #[wasm_bindgen_test]
    async fn a_paid_familys_statistics_show_its_allowance() {
        let document = web_sys::window().unwrap().document().unwrap();
        let draw = |json: &str| {
            let stats: Stats = serde_json::from_str(json).expect("reads");
            let root = document.create_element("div").unwrap();
            document.body().unwrap().append_child(&root).unwrap();
            #[derive(Properties, PartialEq)]
            struct Shown {
                stats: Stats,
            }
            #[function_component(Show)]
            fn show(props: &Shown) -> Html {
                statistics(&props.stats)
            }
            yew::Renderer::<Show>::with_root_and_props(root.clone(), Shown { stats }).render();
            root
        };
        let root = draw(
            r#"{"totals": {"members": 3}, "members": [],
                "allowance": {"renews_at": "2026-12-01T00:00:00Z",
                              "storage_bytes": {"used": 3221225472, "limit": 10737418240},
                              "ai_tokens": {"used": 812345, "limit": 2000000},
                              "images": {"used": 4, "limit": 30},
                              "transcript_ms": {"used": 600000, "limit": 7200000}}}"#,
        );
        gloo_timers::future::TimeoutFuture::new(30).await;
        let section = root
            .query_selector(".allowance")
            .unwrap()
            .expect("the allowance");
        let heading = section.query_selector("h3").unwrap().expect("its title");
        assert_eq!(
            heading.text_content().as_deref(),
            Some("This Month’s Allowance")
        );
        let rows = section.query_selector_all(".setting-row").unwrap();
        let said: Vec<String> = (0..rows.length())
            .map(|at| rows.item(at).unwrap().text_content().unwrap_or_default())
            .collect();
        assert_eq!(
            said,
            vec![
                "Storage3.22 GB of 10.74 GB",
                "Assistant40% used",
                "Pictures4 of 30",
                "Transcripts10 of 120 min",
            ]
        );
        let day = crate::time::utc_day_in_sentence("2026-12-01T00:00:00Z", js_sys::Date::now());
        assert!(
            day.contains('1') && !day.contains("30"),
            "the UTC 1st: {day}"
        );
        let footnote = section
            .query_selector(".footnote")
            .unwrap()
            .expect("when it renews");
        assert_eq!(footnote.text_content(), Some(format!("Renews on {day}")));
        root.remove();

        // Only the limits that are on.
        let root = draw(
            r#"{"totals": {}, "allowance": {"renews_at": "2026-12-01T00:00:00Z",
                                            "images": {"used": 0, "limit": 30}}}"#,
        );
        gloo_timers::future::TimeoutFuture::new(30).await;
        let rows = root.query_selector_all(".allowance .setting-row").unwrap();
        assert_eq!(rows.length(), 1);
        assert_eq!(
            rows.item(0).unwrap().text_content().as_deref(),
            Some("Pictures0 of 30")
        );
        root.remove();

        // A free family, or a server that does not charge: no section.
        let root = draw(r#"{"totals": {"members": 3}, "members": []}"#);
        gloo_timers::future::TimeoutFuture::new(30).await;
        assert!(root.query_selector(".allowance").unwrap().is_none());
        assert!(!root
            .text_content()
            .unwrap_or_default()
            .contains("Allowance"));
        root.remove();
    }
}
