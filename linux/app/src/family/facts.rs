//! The family's own assistant, for everybody (docs/protocol.md, "The family's own assistant"; the
//! Mac's `FamilyFactsView`, Windows' Family Facts card): the owner's instructions as every other
//! member reads them, the Family Facts group — who added each fact and when, Add for whoever may
//! add, Remove where the reader may and the owner's Remove All Facts… — and the Add dialog, which a
//! message's menu opens too ([`add`]).
//!
//! Facts take no frame, so the list is read every time the dialog opens or shows another family,
//! and after every change (`FamilyDialog::load_facts`). The rules are `fc_text::facts`', the words
//! `fc_core::text::family_facts`', and one Add is `fc_logic::facts::save`: the consent question for
//! a member who has not agreed is asked OVER the Add dialog, which keeps the words and says under
//! them why nothing was saved.

use std::cell::{Cell, RefCell};
use std::rc::Rc;

use adw::prelude::*;
use fc_core::protocol::{AssistantFactDto, MemberDto};
use fc_core::text::family_facts;
use fc_core::text::string_catalog::StringCatalog;
use fc_logic::app_session::SessionState;
use fc_logic::assistant_consent;
use fc_logic::facts::{Agreement, FactsModel, Saved};
use fc_text::facts::{self as rules, Action, Failure, Prefill};

use super::FamilyDialog;
use crate::composer::consent;
use crate::settings::ui;
use crate::shell::{Connection, Shell};

/// The facts as last read (see the module's comment).
#[derive(Debug, Default)]
pub struct Held {
    /// The family they were read for; another family shown starts again empty.
    family: Option<i64>,
    list: Vec<AssistantFactDto>,
    /// A read has answered for this family — "No facts yet" is drawn only then.
    loaded: bool,
    /// A remove on its way: every control holds still.
    changing: bool,
    /// Why the last read or remove did not do what was asked, in words.
    problem: Option<String>,
}

/// The owner's instructions as every OTHER member reads them: read-only, and only where there are
/// some.
pub fn member_instructions(state: &SessionState) -> Option<adw::PreferencesGroup> {
    let text = family_facts::instructions(state.family.as_ref());
    if state.is_owner() || text.is_empty() {
        return None;
    }
    let shell = Shell::get();
    let say: &dyn StringCatalog = shell.say.as_ref();
    let group = adw::PreferencesGroup::builder()
        .title(say.get("Instructions for the assistant"))
        .build();
    let words = gtk::Label::builder()
        .label(text)
        .selectable(true)
        .wrap(true)
        .wrap_mode(gtk::pango::WrapMode::WordChar)
        .xalign(0.0)
        .build();
    words.add_css_class("fc-member-instructions");
    group.add(&words);
    group.add(&ui::footnote(say.get(
        "Written by the family owner. They go with every question asked in this family.",
    )));
    Some(group)
}

/// The Family Facts group, where the server keeps facts.
pub fn group(
    family: &Rc<FamilyDialog>,
    state: &SessionState,
    present: &[MemberDto],
) -> Option<adw::PreferencesGroup> {
    if !state
        .assistant
        .as_ref()
        .is_some_and(|assistant| assistant.facts)
    {
        return None;
    }
    let shell = Shell::get();
    let say: &dyn StringCatalog = shell.say.as_ref();
    let owner = state.is_owner();
    let me = state.me.as_ref().map_or(0, |me| me.id);
    let held = family.facts.borrow();
    // Read for the family shown — until the new family's read answers, nothing of the last one's.
    let current = held.family == state.current_family_id;
    let list: &[AssistantFactDto] = if current { &held.list } else { &[] };
    let idle = !held.changing;
    let may_add = rules::may_add(true, owner, family_facts::editors(state.family.as_ref()));
    let group = adw::PreferencesGroup::builder()
        .title(say.get("Family Facts"))
        .description(say.get("Things the family saved for the assistant to know."))
        .build();
    group.add_css_class("fc-family-facts");
    if may_add {
        let add = gtk::Button::builder()
            .label(say.get("Add a Fact"))
            .valign(gtk::Align::Center)
            .sensitive(idle)
            .build();
        add.add_css_class("fc-add-fact");
        let weak = Rc::downgrade(family);
        add.connect_clicked(move |_| {
            if let (Some(family), Some(connection)) = (weak.upgrade(), Shell::get().connection()) {
                self::add(
                    &family.dialog,
                    &connection,
                    Prefill {
                        text: String::new(),
                        was_cut: false,
                    },
                );
            }
        });
        group.set_header_suffix(Some(&add));
    }
    // Kept but unused: said once, to whoever can turn them on in their own words, and to everyone
    // else in theirs.
    if !state.family.as_ref().is_some_and(|family| family.ai_facts) {
        let off = ui::footnote(if owner {
            say.get("These facts are kept, but the assistant isn't using them until you turn on Use the family's facts.")
        } else {
            say.get("These facts are kept, but the assistant isn't using them until the family owner turns on Use the family's facts.")
        });
        off.set_margin_top(0);
        off.set_margin_bottom(6);
        off.add_css_class("fc-facts-off");
        group.add(&off);
    }
    if current && held.loaded && list.is_empty() {
        let empty = adw::ActionRow::builder()
            .title(say.get("No facts yet"))
            .subtitle(if may_add {
                say.get("Add things the assistant should know about your family — names, birthdays, allergies, house rules.")
            } else {
                say.get("Nobody has saved anything for the assistant to know yet.")
            })
            .use_markup(false)
            .subtitle_lines(0)
            .activatable(false)
            .build();
        empty.add_css_class("fc-facts-empty");
        group.add(&empty);
    }
    // A byline names a member still in the family; anybody else is "a former member", never a
    // number.
    for fact in list {
        let name = present
            .iter()
            .find(|member| member.id == fact.added_by)
            .map(|member| member.display_name.as_str());
        let row = adw::ActionRow::builder()
            .title(&fact.text)
            .subtitle(fc_logic::facts::byline(
                fact,
                me,
                name,
                say,
                &shell.culture,
                shell.zone.as_ref(),
            ))
            .use_markup(false)
            .title_lines(0)
            .title_selectable(true)
            .activatable(false)
            .build();
        row.add_css_class("fc-fact");
        // Whoever added it, or the owner. Anybody else is not shown a control the server would
        // refuse.
        if rules::may_remove(fact.added_by, me, owner) {
            let remove = gtk::Button::builder()
                .icon_name("user-trash-symbolic")
                .valign(gtk::Align::Center)
                .css_classes(["flat"])
                .tooltip_text(say.get("Remove"))
                .sensitive(idle)
                .build();
            remove.update_property(&[gtk::accessible::Property::Label(say.get("Remove"))]);
            let (weak, id) = (Rc::downgrade(family), fact.id);
            remove.connect_clicked(move |_| {
                if let Some(family) = weak.upgrade() {
                    family.remove_fact(id);
                }
            });
            row.add_suffix(&remove);
        }
        group.add(&row);
    }
    if rules::may_remove_all(owner, list.len()) {
        let weak = Rc::downgrade(family);
        let all = ui::button_row(say.get("Remove All Facts…"), true, move || {
            if let Some(family) = weak.upgrade() {
                family.remove_all_facts();
            }
        });
        all.set_sensitive(idle);
        all.add_css_class("fc-remove-all-facts");
        group.add(&all);
    }
    let problem = ui::problem_label();
    problem.set_margin_top(6);
    ui::show_problem(
        &problem,
        held.problem.as_deref().filter(|_| current).unwrap_or(""),
    );
    group.add(&problem);
    group.add(&ui::footnote(say.get(
        "With each question, the assistant is sent the few facts closest to it. Everyone in the family can read these facts, and the assistant may repeat any of them to anyone in the family.",
    )));
    Some(group)
}

impl FamilyDialog {
    /// The list as the server now has it, for the family shown when it was asked — then a redraw.
    /// Where the server keeps no facts nothing is asked.
    pub fn load_facts(self: &Rc<Self>) {
        let offered = Shell::get().connection().is_some_and(|connection| {
            connection
                .session
                .state()
                .assistant
                .is_some_and(|assistant| assistant.facts)
        });
        if !offered {
            return;
        }
        let weak = Rc::downgrade(self);
        ui::spawn(async move {
            if let Some(me) = weak.upgrade() {
                me.read_facts().await;
                me.rebuild();
            }
        });
    }

    /// Reads the list into [`Held`]; a read for a family no longer shown is dropped.
    async fn read_facts(self: &Rc<Self>) {
        let Some(connection) = Shell::get().connection() else {
            return;
        };
        let state = connection.session.state();
        let asked = state.current_family_id;
        {
            let mut held = self.facts.borrow_mut();
            if held.family != asked {
                // Another family on screen: nothing of the last one's is shown meanwhile.
                *held = Held {
                    family: asked,
                    ..Held::default()
                };
            }
        }
        if !state
            .assistant
            .as_ref()
            .is_some_and(|assistant| assistant.facts)
        {
            return;
        }
        let answer = FactsModel::new(Rc::clone(&connection.api)).list().await;
        if connection.session.state().current_family_id != asked {
            return;
        }
        let say = Rc::clone(&Shell::get().say);
        let mut held = self.facts.borrow_mut();
        match answer {
            Ok(list) => {
                held.list = list;
                held.loaded = true;
                held.problem = None;
            }
            Err(error) => {
                crate::fc_info!("family: the facts did not load ({})", error.code);
                let failure = family_facts::failure(&error, Action::Load, say.as_ref());
                held.problem = Some(family_facts::failure_words(&failure, say.as_ref()));
            }
        }
    }

    /// Remove one, asked first. Gone already is not a failure: the list is read again either way.
    fn remove_fact(self: &Rc<Self>, id: i64) {
        let say = Rc::clone(&Shell::get().say);
        let weak = Rc::downgrade(self);
        ui::ask(
            &self.dialog,
            say.get("Remove this fact?"),
            say.get("The assistant will no longer know it."),
            say.get("Cancel"),
            say.get("Remove"),
            true,
            move || {
                if let Some(me) = weak.upgrade() {
                    me.change_facts(Action::Remove, move |model| {
                        Box::pin(async move { model.remove(id).await })
                    });
                }
            },
        );
    }

    /// Every fact at once — the owner's, asked first, because it cannot be undone.
    fn remove_all_facts(self: &Rc<Self>) {
        let say = Rc::clone(&Shell::get().say);
        let weak = Rc::downgrade(self);
        ui::ask(
            &self.dialog,
            say.get("Remove all of the family's facts?"),
            say.get("The assistant will no longer know any of them. This can't be undone."),
            say.get("Cancel"),
            say.get("Remove All Facts"),
            true,
            move || {
                if let Some(me) = weak.upgrade() {
                    me.change_facts(Action::RemoveAll, |model| {
                        Box::pin(async move { model.remove_all().await })
                    });
                }
            },
        );
    }

    /// One remove, sent: every control held still, then the list as the server now has it — and
    /// the refusal, if there was one, said under it. Never logged beyond the code: a fact is the
    /// family's words.
    fn change_facts(
        self: &Rc<Self>,
        action: Action,
        send: impl FnOnce(
            FactsModel,
        ) -> fc_core::rt::LocalBoxFuture<
            'static,
            Result<(), fc_core::protocol::ApiError>,
        > + 'static,
    ) {
        let Some(connection) = Shell::get().connection() else {
            return;
        };
        if self.facts.borrow().changing {
            return;
        }
        let asked = connection.session.state().current_family_id;
        {
            let mut held = self.facts.borrow_mut();
            held.changing = true;
            held.problem = None;
        }
        self.rebuild();
        let weak = Rc::downgrade(self);
        ui::spawn(async move {
            let answer = send(FactsModel::new(Rc::clone(&connection.api))).await;
            let Some(me) = weak.upgrade() else {
                return;
            };
            me.read_facts().await;
            let say = Rc::clone(&Shell::get().say);
            let mut held = me.facts.borrow_mut();
            held.changing = false;
            match answer {
                Ok(()) => crate::fc_info!("family: facts removed"),
                Err(error) => {
                    crate::fc_info!("family: facts not removed ({})", error.code);
                    // Somebody else removed it first: the list read again says so, and nothing else
                    // needs saying. Nor is a refusal said under another family's list.
                    match family_facts::failure(&error, action, say.as_ref()) {
                        Failure::AlreadyGone => {}
                        _ if held.family != asked => {}
                        failure => {
                            held.problem =
                                Some(family_facts::failure_words(&failure, say.as_ref()));
                        }
                    }
                }
            }
            drop(held);
            me.rebuild();
        });
    }
}

/// The Add dialog over `parent`: a field of at most 500 characters with a counter, the note when a
/// message's words were cut, who reads a fact, and why the last Add saved nothing. Add is pressable
/// only on a fact the server will keep; Enter starts a new line — a fact may hold several — so Add
/// is pressed, never reached by a reflex. A saved fact closes it, and the Family dialog, when open,
/// reads its list again.
pub fn add(parent: &impl IsA<gtk::Widget>, connection: &Rc<Connection>, start: Prefill) {
    let shell = Shell::get();
    let say = Rc::clone(&shell.say);
    let (dialog, view, _) = ui::dialog(say.get("Add a Fact"), 440, 420);
    dialog.add_css_class("fc-add-fact-dialog");
    let (header, add) = ui::dialog_bar(&dialog, say.get("Cancel"), say.get("Add"), false);
    view.add_top_bar(&header);
    let group = adw::PreferencesGroup::builder()
        .title(say.get("Something the assistant should know"))
        .build();
    let text = gtk::TextView::builder()
        .wrap_mode(gtk::WrapMode::WordChar)
        .top_margin(8)
        .bottom_margin(8)
        .left_margin(8)
        .right_margin(8)
        .accepts_tab(false)
        .height_request(140)
        .build();
    text.buffer().set_text(&start.text);
    text.update_property(&[gtk::accessible::Property::Label(
        say.get("Something the assistant should know"),
    )]);
    let frame = gtk::Frame::new(None);
    frame.set_child(Some(&text));
    frame.add_css_class("view");
    group.add(&frame);
    let counter = counter_label();
    group.add(&counter);
    if start.was_cut {
        group.add(&ui::footnote(say.get(
            "The message was cut to 500 characters, the most one fact can hold.",
        )));
    }
    let problem = ui::problem_label();
    problem.set_margin_top(6);
    group.add(&problem);
    group.add(&ui::footnote(say.get(
        "Everyone in the family can read it, and the assistant may repeat it to anyone in the family.",
    )));
    let page = adw::PreferencesPage::new();
    page.add(&group);
    view.set_content(Some(&page));

    // The reason the last Add saved nothing stays until the words change; then only the words' own
    // problem is said.
    let refusal: Rc<RefCell<Option<String>>> = Rc::default();
    let busy = Rc::new(Cell::new(false));
    let judge: Rc<dyn Fn()> = {
        let (text, add, counter, problem, refusal, busy, say) = (
            text.clone(),
            add.clone(),
            counter.clone(),
            problem.clone(),
            Rc::clone(&refusal),
            Rc::clone(&busy),
            Rc::clone(&say),
        );
        Rc::new(move || {
            let typed = buffer_text(&text);
            add.set_sensitive(!busy.get() && rules::can_add(&typed));
            draw_counter(&counter, &typed, rules::MAX_FACT_CHARS, say.as_ref());
            let sentence = family_facts::problem(&typed, false, say.as_ref())
                .or_else(|| refusal.borrow().clone());
            ui::show_problem(&problem, sentence.as_deref().unwrap_or(""));
        })
    };
    {
        let (judge, refusal) = (Rc::clone(&judge), Rc::clone(&refusal));
        text.buffer().connect_changed(move |_| {
            refusal.borrow_mut().take();
            judge();
        });
    }
    {
        let (weak, text, connection) = (dialog.downgrade(), text.clone(), Rc::clone(connection));
        let (judge, refusal, busy) = (Rc::clone(&judge), Rc::clone(&refusal), Rc::clone(&busy));
        add.connect_clicked(move |_| {
            let typed = buffer_text(&text);
            if busy.get() || !rules::can_add(&typed) {
                judge();
                return;
            }
            busy.set(true);
            judge();
            let (weak, connection) = (weak.clone(), Rc::clone(&connection));
            let (judge, refusal, busy) = (Rc::clone(&judge), Rc::clone(&refusal), Rc::clone(&busy));
            ui::spawn(async move {
                let saved = save(&weak, &connection, typed).await;
                busy.set(false);
                match saved {
                    Saved::Fact(_) => {
                        crate::fc_info!("family: a fact saved");
                        if let Some(dialog) = weak.upgrade() {
                            dialog.close();
                        }
                        if let Some(family) = super::current() {
                            family.load_facts();
                        }
                        return;
                    }
                    // Not Now: nothing went anywhere — Add again, as it was.
                    Saved::Declined => {}
                    Saved::Problem(words) => *refusal.borrow_mut() = Some(words),
                }
                judge();
            });
        });
    }
    judge();
    dialog.present(Some(parent));
    // At the end, after a message's words: they are there to be edited.
    text.grab_focus();
    let buffer = text.buffer();
    buffer.place_cursor(&buffer.end_iter());
}

/// One press of Add: the consent question over the dialog where it is needed, then the request.
async fn save(
    dialog: &glib::WeakRef<adw::Dialog>,
    connection: &Rc<Connection>,
    typed: String,
) -> Saved {
    let session = Rc::clone(&connection.session);
    let asks_first = move || {
        let state = session.state();
        fc_logic::facts::asks_first(
            state
                .assistant
                .as_ref()
                .and_then(|assistant| assistant.processor.as_deref()),
            state.assistant_consent_at.as_deref(),
        )
    };
    let (asking, anchor) = (Rc::clone(connection), dialog.clone());
    let ask = move || {
        let (connection, anchor) = (Rc::clone(&asking), anchor.upgrade());
        async move {
            let state = connection.session.state();
            let named = state
                .assistant
                .as_ref()
                .and_then(|assistant| assistant.processor.as_deref())
                .is_some_and(|processor| assistant_consent::is_available(Some(processor)));
            match anchor {
                _ if !named => Agreement::NobodyNamed,
                Some(dialog) => match consent::ask(&dialog, &connection).await {
                    consent::Answer::Agreed => Agreement::Agreed,
                    consent::Answer::NotNow => Agreement::NotNow,
                    consent::Answer::NotSaved => Agreement::NotSaved,
                },
                None => Agreement::NotNow,
            }
        }
    };
    let adding = Rc::clone(connection);
    let request = move || {
        let (api, typed) = (Rc::clone(&adding.api), typed.clone());
        async move { FactsModel::new(api).add(&typed).await }
    };
    let say = Rc::clone(&Shell::get().say);
    fc_logic::facts::save(asks_first, ask, request, say.as_ref()).await
}

/// The counter under a field: right-aligned, in figures that do not jump as they change.
pub fn counter_label() -> gtk::Label {
    let counter = gtk::Label::new(None);
    counter.set_xalign(1.0);
    counter.set_margin_top(4);
    counter.add_css_class("caption");
    counter.add_css_class("numeric");
    counter
}

/// "n / limit" under a field — red past the limit or on a character the server refuses — and read
/// aloud as "Characters: n of limit".
pub fn draw_counter(counter: &gtk::Label, typed: &str, limit: usize, say: &dyn StringCatalog) {
    counter.set_text(&family_facts::counter(typed, limit));
    counter.update_property(&[gtk::accessible::Property::Label(
        &family_facts::counter_name(typed, limit, say),
    )]);
    let refused = family_facts::refused(typed, limit);
    counter.set_css_classes(if refused {
        &["caption", "numeric", "error"]
    } else {
        &["caption", "numeric", "dim-label"]
    });
}

/// What a text view holds, whole.
pub fn buffer_text(view: &gtk::TextView) -> String {
    let buffer = view.buffer();
    buffer
        .text(&buffer.start_iter(), &buffer.end_iter(), false)
        .to_string()
}
