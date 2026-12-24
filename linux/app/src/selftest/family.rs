//! The `family` group (P4, §27): the Family dialog over the main window lists the members (the
//! owner's console with them: invite code, join requests, reports, policy, limit); Invite… offers
//! the members of the owner's other family and invites one; a join request is approved; a member's
//! birthday is drawn in the roster; a member is removed (asked first); a group is created from the
//! New Group dialog and its Group Info drawn; the dialog follows a switch to another family; and
//! the account leaves that family (Leave's question, the fresh read); and the family's own assistant
//! — the owner's instructions saved, the facts' switch and who may add, a fact added, one removed
//! (asked first), and a message's words cut to a fact. Screenshots: light, dark, narrow, facts.

use std::rc::Rc;
use std::time::Duration;

use adw::prelude::*;
use fc_core::protocol::{AssistantDto, AssistantFactDto, ReportDto, UserDto};
use fc_core::text::string_catalog::StringCatalog;

use super::Harness;
use super::settings::{button, descendants, find, install, person, sign_in_as, world};
use crate::family;
use crate::windows::main_window::GatePage;

const WAIT: Duration = Duration::from_secs(15);

pub async fn run(h: &Harness) {
    let shell = h.shell();
    let fake = h.fake_server();
    install(&fake);
    let frank = person(&fake, "frank", "Frank");
    let gina = person(&fake, "gina", "Gina");
    let hank = person(&fake, "hank", "Hank");
    let ivy = person(&fake, "ivy", "Ivy");
    let jack = person(&fake, "jack", "Jack");
    let kim = person(&fake, "kim", "Kim");
    let own = fake.add_family("Frank's Family", frank);
    fake.join(gina, own, "member");
    fake.join(hank, own, "member");
    let other = fake.add_family("Ivy's Family", ivy);
    fake.join(frank, other, "member");
    fake.join(jack, other, "member");
    {
        let world = world();
        let mut world = world.borrow_mut();
        let id = world.next_id();
        world.requests.push((id, own, kim));
        let id = world.next_id();
        world.reports.push((
            own,
            ReportDto {
                id,
                reporter: UserDto::new(gina, "gina", "Gina"),
                reported: UserDto::new(hank, "hank", "Hank"),
                reason: "harassment".into(),
                message_excerpt: Some("A message the owner must read whole.".into()),
                ..ReportDto::default()
            },
        ));
    }

    // Gina has a picture (P2's avatars in P4's rows), and the server keeps a sticker pack (the
    // Family dialog's "Family Stickers").
    {
        let mut state = fake.state();
        state.pack_limits = Some((48, 512 * 1024));
        if let Some(user) = state.users.iter_mut().find(|u| u.id == gina) {
            user.avatar_version = 2;
        }
    }
    let Some(connection) = sign_in_as(h, "frank").await else {
        h.check("signed_in", false, "frank could not sign in");
        return;
    };
    let _ = connection.session.switch_family(own).await;
    connection.live.refresh();
    h.sleep(Duration::from_millis(800)).await;
    let main = shell.main_window().expect("the main window");
    let window: gtk::Window = main.window().clone().upcast();

    // ---- the dialog and its roster ------------------------------------------------------------------
    shell
        .app
        .activate_action(crate::seams::actions::OPEN_FAMILY.name, None);
    let listed = h
        .wait_until(WAIT, || {
            family::current().is_some_and(|open| {
                let ids: Vec<i64> = open
                    .member_rows
                    .borrow()
                    .iter()
                    .map(|(id, _)| *id)
                    .collect();
                [frank, gina, hank].iter().all(|id| ids.contains(id))
            })
        })
        .await;
    let Some(open) = family::current() else {
        h.check("members_listed", false, "no Family dialog");
        return;
    };
    // The console's requests and reports come from the server: wait for the read.
    let owner_console = h
        .wait_until(WAIT, || {
            button(&open.dialog, "Rotate").is_some()
                && button(&open.dialog, "Approve").is_some()
                && button(&open.dialog, "Mark as Handled").is_some()
        })
        .await;
    h.check(
        "members_listed",
        listed && open.title.text() == "Frank's Family" && owner_console,
        format!(
            "title {:?}, rows {:?}, owner console {owner_console}",
            open.title.text(),
            open.member_rows
                .borrow()
                .iter()
                .map(|(id, _)| *id)
                .collect::<Vec<_>>()
        ),
    );
    // The dialog's entrance has finished.
    h.sleep(Duration::from_millis(900)).await;
    h.screenshot("dialog").await;

    // ---- a member row opens its menu itself (#137 l8) -------------------------------------------------
    // The button is named for what it does; a secondary click on the row and Shift+F10 on the
    // focused row open its menu.
    let gina_row = open
        .member_rows
        .borrow()
        .iter()
        .find(|(id, _)| *id == gina)
        .map(|(_, row)| row.clone());
    let gina_button = gina_row
        .as_ref()
        .and_then(|row| find::<gtk::MenuButton>(row, |_| true));
    let named = gina_button
        .as_ref()
        .and_then(|button| button.tooltip_text())
        .map(|text| text.to_string());
    let menu_shown = || {
        gina_button
            .as_ref()
            .and_then(|button| button.popover())
            .is_some_and(|popover| popover.is_visible())
    };
    let (mut by_click, mut by_key) = (false, false);
    if let (Some(row), Some(button)) = (&gina_row, &gina_button)
        && h.input()
    {
        h.focus(&window).await;
        // Focus scrolls the row into view: the roster sits below the console's sections.
        row.grab_focus();
        h.sleep(Duration::from_millis(400)).await;
        let (w, hgt) = (f64::from(row.width()), f64::from(row.height()));
        if let Some((x, y)) = h.screen_point(&window, row, w / 3.0, hgt / 2.0).await {
            let (x, y) = (x.to_string(), y.to_string());
            h.xdotool(&["mousemove", "--sync", &x, &y, "click", "3"])
                .await;
            by_click = h.wait_until(Duration::from_secs(3), &menu_shown).await;
        }
        h.screenshot("member-menu").await;
        button.popdown();
        h.sleep(Duration::from_millis(300)).await;
        row.grab_focus();
        h.key("shift+F10").await;
        by_key = h.wait_until(Duration::from_secs(3), &menu_shown).await;
        button.popdown();
        h.sleep(Duration::from_millis(300)).await;
    }
    h.check(
        "member_row_opens_its_menu",
        named.as_deref() == Some("Member actions") && (!h.input() || (by_click && by_key)),
        format!("button {named:?}; secondary click {by_click}, Shift+F10 {by_key}"),
    );

    // ---- a redraw keeps the focus, and waits for an open menu (#260, l22) -----------------------------
    // Every session update redraws the dialog: the focus goes back to the same member's NEW row, and
    // a menu open in the dialog holds the redraw until it closes.
    let gina_now = || {
        open.member_rows
            .borrow()
            .iter()
            .find(|(id, _)| *id == gina)
            .map(|(_, row)| row.clone())
    };
    let (mut refocused, mut held, mut after_menu, mut had) = (false, false, false, false);
    let mut landed = String::new();
    if let Some(row) = gina_now() {
        row.grab_focus();
        had = open.dialog.focus().as_ref() == Some(row.upcast_ref::<gtk::Widget>());
        open.rebuild();
        let new_row = gina_now();
        let on_it = || {
            new_row.as_ref().is_some_and(|new_row| {
                open.dialog.focus().as_ref() == Some(new_row.upcast_ref::<gtk::Widget>())
            })
        };
        let _ = h.wait_until(Duration::from_secs(2), on_it).await;
        let focus = open.dialog.focus();
        let named =
            |widget: &gtk::Widget| format!("{} {}", widget.type_().name(), widget.widget_name());
        landed = format!(
            "dialog's {:?}, window's {:?}",
            focus.as_ref().map(named),
            new_row
                .as_ref()
                .and_then(|row| row.root())
                .and_then(|root| root.focus())
                .as_ref()
                .map(named)
        );
        refocused = new_row.as_ref().is_some_and(|new_row| {
            new_row != &row && focus.as_ref() == Some(new_row.upcast_ref::<gtk::Widget>())
        });
        if let Some(button) = new_row
            .as_ref()
            .and_then(|row| find::<gtk::MenuButton>(row, |_| true))
        {
            button.popup();
            h.sleep(Duration::from_millis(300)).await;
            open.rebuild();
            held = gina_now() == new_row;
            button.popdown();
            after_menu = h
                .wait_until(Duration::from_secs(3), || gina_now() != new_row)
                .await;
        }
    }
    h.check(
        "redraw_keeps_focus",
        had && refocused && held && after_menu,
        format!(
            "focused before {had}, on the new row after {refocused} ({landed}); held while the menu was open {held}, drawn after {after_menu}"
        ),
    );

    // ---- Invite…: the other family's members, one invited -------------------------------------------
    let picker = open.invite_picker();
    h.sleep(Duration::from_millis(300)).await;
    let jack_row = picker
        .as_ref()
        .and_then(|picker| find::<adw::ActionRow>(picker, |row| row.title() == "Jack"));
    let ivy_offered = picker
        .as_ref()
        .and_then(|picker| find::<adw::ActionRow>(picker, |row| row.title() == "Ivy"))
        .is_some();
    h.screenshot("invite").await;
    if let Some(invite) = jack_row
        .as_ref()
        .and_then(|row| find::<gtk::Button>(row, |_| true))
    {
        invite.emit_clicked();
    }
    let invited = h
        .wait_until(WAIT, || {
            world()
                .borrow()
                .invitations
                .iter()
                .any(|invitation| invitation.user.id == jack && invitation.family_id == own)
        })
        .await;
    let pending_drawn = h
        .wait_until(Duration::from_secs(5), || {
            button(&open.dialog, "Withdraw Invitation").is_some()
        })
        .await;
    h.check(
        "invite",
        jack_row.is_some() && ivy_offered && invited && pending_drawn,
        format!(
            "offered jack {}, ivy {ivy_offered}; invited {invited}; pending drawn {pending_drawn}",
            jack_row.is_some()
        ),
    );
    if let Some(picker) = picker {
        picker.close();
    }

    // ---- a join request approved --------------------------------------------------------------------
    if let Some(approve) = button(&open.dialog, "Approve") {
        approve.emit_clicked();
    }
    let approved = h
        .wait_until(WAIT, || {
            open.member_rows.borrow().iter().any(|(id, _)| *id == kim)
        })
        .await;
    h.check(
        "join_request_approved",
        approved,
        "Kim joins Frank's Family",
    );

    // ---- a member's birthday in the roster ---------------------------------------------------------------
    let saved = connection
        .api
        .set_member_birthday(gina, 5, 9)
        .await
        .into_result()
        .is_ok();
    open.reload();
    let drawn = h
        .wait_until(WAIT, || {
            open.member_rows
                .borrow()
                .iter()
                .find(|(id, _)| *id == gina)
                .and_then(|(_, row)| row.subtitle())
                .is_some_and(|subtitle| subtitle.contains('·'))
        })
        .await;
    if let Some((_, row)) = open.member_rows.borrow().iter().find(|(id, _)| *id == gina) {
        let _ = WidgetExt::activate_action(row, "member.birthday", None);
    }
    h.sleep(Duration::from_millis(300)).await;
    h.screenshot("birthday").await;
    if let Some(dialog) = main.window().visible_dialog()
        && dialog.title() != open.dialog.title()
    {
        dialog.close();
    }
    h.check(
        "member_birthday",
        saved && drawn,
        "the owner's birthday for Gina, day and month in the roster",
    );

    // ---- remove a member (asked first) -------------------------------------------------------------------
    if let Some((_, row)) = open.member_rows.borrow().iter().find(|(id, _)| *id == hank) {
        let _ = WidgetExt::activate_action(row, "member.remove", None);
    }
    h.sleep(Duration::from_millis(300)).await;
    let alert = main
        .window()
        .visible_dialog()
        .and_downcast::<adw::AlertDialog>();
    let question = alert
        .as_ref()
        .and_then(|a| a.heading())
        .map(|t| t.to_string());
    h.screenshot("remove").await;
    if let Some(alert) = &alert {
        // What a click on its button does: the response, and the alert goes.
        alert.emit_by_name::<()>("response", &[&crate::settings::ui::CONFIRM]);
        alert.close();
    }
    let removed = h
        .wait_until(WAIT, || {
            !open.member_rows.borrow().iter().any(|(id, _)| *id == hank)
                && fake
                    .state()
                    .user(hank)
                    .is_some_and(|user| user.families.iter().all(|(f, _)| *f != own))
        })
        .await;
    h.check(
        "remove_member",
        question.as_deref() == Some("Remove Hank from the family?") && removed,
        format!("asked {question:?}"),
    );

    // ---- P2 in P4's dialog: Gina's picture in her row; "Family Stickers" → Manage… opens the pack ----
    let gina_row = open
        .member_rows
        .borrow()
        .iter()
        .find(|(id, _)| *id == gina)
        .map(|(_, row)| row.clone());
    let pictured = h
        .wait_until(WAIT, || {
            gina_row.as_ref().is_some_and(|row| {
                descendants(row)
                    .into_iter()
                    .filter_map(|widget| widget.downcast::<adw::Avatar>().ok())
                    .any(|avatar| avatar.custom_image().is_some())
            })
        })
        .await;
    h.check(
        "member_row_shows_the_picture",
        pictured,
        "Gina's face (avatar version 2) over her initials",
    );
    let manage = h
        .wait_until(WAIT, || {
            descendants(&open.dialog)
                .iter()
                .any(|row| row.has_css_class("fc-family-stickers"))
        })
        .await;
    if let Some(row) = descendants(&open.dialog)
        .into_iter()
        .filter_map(|widget| widget.downcast::<adw::ButtonRow>().ok())
        .find(|row| row.has_css_class("fc-family-stickers"))
    {
        row.emit_by_name::<()>("activated", &[]);
    }
    let pack = h
        .wait_until(WAIT, || {
            main.window()
                .visible_dialog()
                .is_some_and(|dialog| dialog.title() == shell.say.get("Family Stickers"))
        })
        .await;
    h.sleep(Duration::from_millis(500)).await;
    h.screenshot("family-stickers").await;
    if let Some(dialog) = main.window().visible_dialog()
        && dialog.title() != open.dialog.title()
    {
        dialog.close();
    }
    h.check(
        "family_stickers_opens_the_pack",
        manage && pack,
        format!("Manage… drawn {manage}; the pack dialog came up {pack}"),
    );
    let _ = h
        .wait_until(WAIT, || {
            main.window()
                .visible_dialog()
                .is_some_and(|dialog| dialog.title() == open.dialog.title())
        })
        .await;

    // ---- Statistics… ---------------------------------------------------------------------------------------
    crate::settings::dialogs::statistics(&open.dialog);
    let counted = h
        .wait_until(WAIT, || {
            main.window().visible_dialog().is_some_and(|dialog| {
                find::<adw::PreferencesGroup>(&dialog, |group| group.title() == "Who sends what")
                    .is_some()
            })
        })
        .await;
    h.screenshot("statistics").await;
    if let Some(dialog) = main.window().visible_dialog()
        && dialog.title() != open.dialog.title()
    {
        dialog.close();
    }
    h.check(
        "statistics",
        counted,
        "totals, attachments and who sends what",
    );

    // ---- dark, narrow ------------------------------------------------------------------------------------
    let styles = adw::StyleManager::default();
    styles.set_color_scheme(adw::ColorScheme::ForceDark);
    h.sleep(Duration::from_millis(300)).await;
    h.screenshot("dialog-dark").await;
    styles.set_color_scheme(adw::ColorScheme::Default);
    if h.input() {
        h.resize(&window, 440, 600).await;
        h.screenshot("dialog-narrow").await;
        h.resize(&window, 1000, 680).await;
    }
    open.dialog.close();

    // ---- New Group, then its info --------------------------------------------------------------------------
    gio::prelude::ActionGroupExt::activate_action(
        main.window(),
        crate::seams::actions::NEW_GROUP.name,
        None,
    );
    h.sleep(Duration::from_millis(400)).await;
    let new_group = main.window().visible_dialog();
    let named = new_group
        .as_ref()
        .and_then(|dialog| find::<adw::EntryRow>(dialog, |_| true));
    if let Some(entry) = &named {
        entry.set_text("Weekend plans");
    }
    if let Some(dialog) = &new_group {
        for check in descendants(dialog)
            .into_iter()
            .filter_map(|w| w.downcast::<gtk::CheckButton>().ok())
            .take(1)
        {
            check.set_active(true);
        }
    }
    h.screenshot("new-group").await;
    if let Some(create) = new_group
        .as_ref()
        .and_then(|dialog| button(dialog, "Create"))
    {
        create.emit_clicked();
    }
    let created = h
        .wait_until(WAIT, || {
            world()
                .borrow()
                .groups
                .iter()
                .any(|chat| chat.title == "Weekend plans")
        })
        .await;
    let group_id = world()
        .borrow()
        .groups
        .iter()
        .find(|chat| chat.title == "Weekend plans")
        .map(|chat| chat.id);
    let cached = group_id.is_some_and(|id| connection.chats.chat(id).ok().flatten().is_some());
    let info = group_id.and_then(|id| family::groups::group_info(main.window(), id));
    h.sleep(Duration::from_millis(300)).await;
    let admin_drawn = info.as_ref().is_some_and(|dialog| {
        find::<gtk::Label>(dialog, |label| label.text() == "Admin").is_some()
            && find::<adw::ActionRow>(dialog, |row| row.title() == "You").is_some()
    });
    h.screenshot("group-info").await;
    if let Some(info) = info {
        info.close();
    }
    h.check(
        "create_group",
        named.is_some() && created && cached && admin_drawn,
        format!("created {created}, in the cache {cached}, info drawn {admin_drawn}"),
    );

    // ---- the dialog follows a switch to another family ---------------------------------------------------------
    family::open();
    let _ = connection.session.switch_family(other).await;
    let switched = h
        .wait_until(WAIT, || {
            family::current().is_some_and(|open| {
                open.title.text() == "Ivy's Family"
                    && open.member_rows.borrow().iter().any(|(id, _)| *id == jack)
                    && button(&open.dialog, "Rotate").is_none()
            })
        })
        .await;
    h.screenshot("switched").await;
    h.check(
        "switch_family",
        switched,
        "the dialog redraws for Ivy's Family, a member's view (no console)",
    );
    if let Some(open) = family::current() {
        open.dialog.close();
    }

    // ---- leave that family ---------------------------------------------------------------------------------------
    let toasts = adw::ToastOverlay::new();
    crate::settings::dialogs::leave_family(main.window(), &toasts);
    let asked = h
        .wait_until(Duration::from_secs(5), || {
            main.window()
                .visible_dialog()
                .and_downcast::<adw::AlertDialog>()
                .is_some()
        })
        .await;
    let alert = main
        .window()
        .visible_dialog()
        .and_downcast::<adw::AlertDialog>();
    let heading = alert
        .as_ref()
        .and_then(|a| a.heading())
        .map(|t| t.to_string());
    h.screenshot("leave").await;
    if let Some(alert) = &alert {
        // What a click on its button does: the response, and the alert goes.
        alert.emit_by_name::<()>("response", &[&crate::settings::ui::CONFIRM]);
        alert.close();
    }
    let left = h
        .wait_until(WAIT, || {
            let state = connection.session.state();
            state.all_families().iter().all(|f| f.id != other)
                && state.current_family_id == Some(own)
        })
        .await;
    h.check(
        "leave_family",
        asked && heading.as_deref() == Some("Leave “Ivy's Family”?") && left,
        format!(
            "asked {heading:?}, families {:?}",
            connection
                .session
                .state()
                .all_families()
                .iter()
                .map(|f| f.id)
                .collect::<Vec<_>>()
        ),
    );
    h.check(
        "still_in_the_chats",
        main.page() == GatePage::Chats,
        format!("{:?}", main.page()),
    );
    facts(h, &main, &connection, own, gina).await;

    let unhandled = fake.unhandled();
    h.check(
        "fake_server_knew_every_request",
        unhandled.is_empty(),
        format!("{unhandled:?}"),
    );
    // The pack was this group's: the groups after it meet a server that keeps none.
    fake.state().pack_limits = None;
}

/// The family's own assistant, as the owner of `own` sees it — on a server that offers both the
/// instructions and the facts, with one fact Gina added.
async fn facts(
    h: &Harness,
    main: &Rc<crate::windows::main_window::MainWindow>,
    connection: &Rc<crate::shell::Connection>,
    own: i64,
    gina: i64,
) {
    let say = Rc::clone(&h.shell().say);
    {
        let world = world();
        let mut world = world.borrow_mut();
        world.assistant = Some(AssistantDto {
            user_id: 999_999,
            display_name: "Assistant".into(),
            mention: "@ai".into(),
            instructions: true,
            facts: true,
            ..AssistantDto::default()
        });
        let id = world.next_id();
        world.facts.push((
            own,
            AssistantFactDto {
                id,
                text: "Gina is allergic to peanuts.".into(),
                added_by: gina,
                created_at: Some("2026-12-11T09:30:00Z".into()),
            },
        ));
    }
    let _ = connection.session.refresh_family().await;
    family::open();
    let drawn = h
        .wait_until(WAIT, || {
            family::current().is_some_and(|open| {
                find::<adw::ActionRow>(&open.dialog, |row| {
                    row.has_css_class("fc-fact") && row.title() == "Gina is allergic to peanuts."
                })
                .is_some()
            })
        })
        .await;
    let Some(open) = family::current() else {
        h.check("facts_drawn", false, "no Family dialog");
        return;
    };
    let gina_row = find::<adw::ActionRow>(&open.dialog, |row| row.has_css_class("fc-fact"));
    let byline = gina_row
        .as_ref()
        .and_then(|row| row.subtitle())
        .map(|subtitle| subtitle.to_string());
    let off_note = find::<gtk::Label>(&open.dialog, |label| label.has_css_class("fc-facts-off"))
        .is_some_and(|label| label.is_visible());
    let has = |class: &str| {
        descendants(&open.dialog)
            .iter()
            .any(|widget| widget.has_css_class(class))
    };
    h.check(
        "facts_drawn",
        drawn
            && byline
                .as_deref()
                .is_some_and(|b| b.starts_with("Added by Gina · "))
            && off_note
            && has("fc-instructions")
            && has("fc-add-fact")
            && has("fc-remove-all-facts"),
        format!("list {drawn}, byline {byline:?}, off note {off_note}"),
    );

    // ---- the owner's instructions: typed, counted, saved whole --------------------------------------
    let field =
        find::<adw::PreferencesGroup>(&open.dialog, |group| group.has_css_class("fc-instructions"))
            .and_then(|group| find::<gtk::TextView>(&group, |_| true));
    if let Some(field) = &field {
        field.buffer().set_text("  Answer briefly, in English.\n");
    }
    h.sleep(Duration::from_millis(200)).await;
    let counted = find::<gtk::Label>(&open.dialog, |label| label.text() == "27 / 2000").is_some();
    if let Some(save) =
        find::<gtk::Button>(&open.dialog, |b| b.has_css_class("fc-save-instructions"))
    {
        save.emit_clicked();
    }
    let saved = h
        .wait_until(WAIT, || {
            world().borrow().instructions.get(&own).map(String::as_str)
                == Some("Answer briefly, in English.")
        })
        .await;
    h.check(
        "instructions_saved",
        field.is_some() && counted && saved,
        format!(
            "field {}, counter {counted}, saved {saved}",
            field.is_some()
        ),
    );

    // ---- the facts' switch and who may add ----------------------------------------------------------------
    // Each control holds still while a change is on its way: wait for it to be free.
    let switch = || {
        find::<adw::SwitchRow>(&open.dialog, |row| {
            row.title() == say.get("Use the family's facts") && row.is_sensitive()
        })
    };
    let _ = h.wait_until(WAIT, || switch().is_some()).await;
    if let Some(switch) = switch() {
        switch.set_active(true);
    }
    let on = h
        .wait_until(WAIT, || world().borrow().facts_on.get(&own) == Some(&true))
        .await;
    let who = || {
        find::<adw::ComboRow>(&open.dialog, |row| {
            row.title() == say.get("Who can add facts") && row.is_sensitive()
        })
    };
    let _ = h.wait_until(WAIT, || who().is_some()).await;
    if let Some(who) = who() {
        who.set_selected(1);
    }
    let members = h
        .wait_until(WAIT, || {
            world().borrow().editors.get(&own).map(String::as_str) == Some("members")
        })
        .await;
    let note_gone = h
        .wait_until(WAIT, || {
            find::<gtk::Label>(&open.dialog, |label| label.has_css_class("fc-facts-off")).is_none()
        })
        .await;
    h.check(
        "facts_settings",
        on && members && note_gone,
        format!("switched on {on}, every member {members}, the off note gone {note_gone}"),
    );

    // ---- Add a fact ---------------------------------------------------------------------------------------------
    if let Some(add) = find::<gtk::Button>(&open.dialog, |b| b.has_css_class("fc-add-fact")) {
        add.emit_clicked();
    }
    let adding = h
        .wait_until(Duration::from_secs(5), || {
            main.window()
                .visible_dialog()
                .is_some_and(|dialog| dialog.has_css_class("fc-add-fact-dialog"))
        })
        .await;
    let dialog = main.window().visible_dialog();
    let add_button = dialog.as_ref().and_then(|dialog| button(dialog, "Add"));
    let empty_refused = add_button.as_ref().is_some_and(|b| !b.is_sensitive());
    if let Some(text) = dialog
        .as_ref()
        .and_then(|dialog| find::<gtk::TextView>(dialog, |_| true))
    {
        text.buffer().set_text("The gate code is 4711.");
    }
    h.sleep(Duration::from_millis(200)).await;
    h.screenshot("add-fact").await;
    if let Some(add) = &add_button {
        add.emit_clicked();
    }
    let added = h
        .wait_until(WAIT, || {
            world()
                .borrow()
                .facts
                .iter()
                .any(|(f, fact)| *f == own && fact.text == "The gate code is 4711.")
                && find::<adw::ActionRow>(&open.dialog, |row| {
                    row.has_css_class("fc-fact") && row.title() == "The gate code is 4711."
                })
                .is_some()
                && !main
                    .window()
                    .visible_dialog()
                    .is_some_and(|dialog| dialog.has_css_class("fc-add-fact-dialog"))
        })
        .await;
    h.check(
        "fact_added",
        adding && empty_refused && added,
        format!("dialog {adding}, Add held while empty {empty_refused}, added and listed {added}"),
    );
    h.sleep(Duration::from_millis(400)).await;
    // The dialog's own scroller, moved so a group stands at the top: the owner's two groups, then
    // the family's facts.
    let scroll_to = |class: &str| {
        let scroller = find::<gtk::ScrolledWindow>(&open.dialog, |_| true);
        let group = find::<adw::PreferencesGroup>(&open.dialog, |g| g.has_css_class(class));
        if let (Some(scroller), Some(group)) = (scroller, group) {
            let adjustment = scroller.vadjustment();
            if let Some(point) =
                group.compute_point(&scroller, &gtk::graphene::Point::new(0.0, 0.0))
            {
                adjustment.set_value(f64::from(point.y()) + adjustment.value() - 12.0);
            }
        }
    };
    scroll_to("fc-instructions");
    h.sleep(Duration::from_millis(200)).await;
    h.screenshot("assistant-settings").await;
    scroll_to("fc-family-facts");
    h.sleep(Duration::from_millis(200)).await;
    h.screenshot("facts").await;

    // ---- remove Gina's (asked first) ----------------------------------------------------------------------
    if let Some(remove) = find::<adw::ActionRow>(&open.dialog, |row| {
        row.has_css_class("fc-fact") && row.title() == "Gina is allergic to peanuts."
    })
    .and_then(|row| find::<gtk::Button>(&row, |_| true))
    {
        remove.emit_clicked();
    }
    h.sleep(Duration::from_millis(300)).await;
    let alert = main
        .window()
        .visible_dialog()
        .and_downcast::<adw::AlertDialog>();
    let question = alert
        .as_ref()
        .and_then(|a| a.heading())
        .map(|t| t.to_string());
    if let Some(alert) = &alert {
        alert.emit_by_name::<()>("response", &[&crate::settings::ui::CONFIRM]);
        alert.close();
    }
    let removed = h
        .wait_until(WAIT, || {
            !world()
                .borrow()
                .facts
                .iter()
                .any(|(_, fact)| fact.text == "Gina is allergic to peanuts.")
                && find::<adw::ActionRow>(&open.dialog, |row| {
                    row.title() == "Gina is allergic to peanuts."
                })
                .is_none()
        })
        .await;
    h.check(
        "fact_removed",
        question.as_deref() == Some("Remove this fact?") && removed,
        format!("asked {question:?}, removed {removed}"),
    );

    // ---- a message's words, cut at 500 and said so ----------------------------------------------------------
    let long = format!("{} and more", "a".repeat(495));
    crate::family::facts::add(&open.dialog, connection, fc_text::facts::prefill(&long));
    h.sleep(Duration::from_millis(400)).await;
    let cut = main
        .window()
        .visible_dialog()
        .filter(|d| d.has_css_class("fc-add-fact-dialog"));
    let kept = cut
        .as_ref()
        .and_then(|dialog| find::<gtk::TextView>(dialog, |_| true))
        .map(|view| crate::family::facts::buffer_text(&view));
    let said = cut.as_ref().is_some_and(|dialog| {
        find::<gtk::Label>(dialog, |label| {
            label.text() == "The message was cut to 500 characters, the most one fact can hold."
        })
        .is_some()
    });
    h.check(
        "message_words_cut",
        kept.as_deref()
            .is_some_and(|text| text.chars().count() <= 500 && text.starts_with("aaa"))
            && said,
        format!(
            "kept {:?} characters, said {said}",
            kept.map(|t| t.chars().count())
        ),
    );
    if let Some(dialog) = cut {
        dialog.close();
    }
    open.dialog.close();
    world().borrow_mut().assistant = None;
    let _ = connection.session.refresh_family().await;
}
