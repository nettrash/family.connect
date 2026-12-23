//! The family's own assistant (docs/protocol.md, "The family's own
//! assistant"; ios Models/FamilyFacts.swift): the owner's instructions, and
//! the facts the family saved for the assistant to know.
//!
//! Nothing here is trained. The server keeps the facts, and with each
//! question it sends the few closest to it as background — so what a client
//! owes is the list, the add and the remove, held to the server's own rules
//! before anything is sent:
//!
//! - a fact is at most [`MAX_FACT_CHARS`] characters, the instructions at
//!   most [`MAX_INSTRUCTIONS_CHARS`] — counted as the server counts them,
//!   in Unicode scalar values, AFTER its normalisation ([`normalize`]): a
//!   `\r\n` or a lone `\r` is one `\n`, and white space at either end goes;
//! - a line break and a tab may be in either, and no other control
//!   character ([`check`]);
//! - an empty fact is refused, and empty instructions are a clear.
//!
//! Who may do what is the protocol's: the owner adds, or every member while
//! `ai_facts_editors` is `"members"` ([`may_add`]); whoever added a fact
//! removes it, and the owner removes any, or all ([`may_remove`],
//! [`may_remove_all`]).

use crate::i18n::{t, t1};
use unicode_segmentation::UnicodeSegmentation;

/// The most characters one fact may hold (protocol limits).
pub const MAX_FACT_CHARS: usize = 500;

/// The most characters the family's instructions may hold.
pub const MAX_INSTRUCTIONS_CHARS: usize = 2000;

/// `ai_facts_editors` for "Every member"; anything else is the owner alone.
pub const EVERY_MEMBER: &str = "members";

/// `ai_facts_editors` for "Only me", the default.
pub const OWNER_ONLY: &str = "owner";

/// The text the server would keep: every `\r\n` and lone `\r` folded to
/// `\n`, then the White_Space at both ends trimmed. Nothing inside is
/// touched — a fact keeps its own line breaks and spacing.
pub fn normalize(raw: &str) -> String {
    let folded = raw.replace("\r\n", "\n").replace('\r', "\n");
    folded.trim_matches(char::is_whitespace).to_string()
}

/// How long the server counts a text: Unicode scalar values.
pub fn length(text: &str) -> usize {
    text.chars().count()
}

/// A control character the server refuses: every Cc but a line break and a
/// tab. A `\r` never reaches this test — [`normalize`] folded it.
fn is_refused(c: char) -> bool {
    c.is_control() && c != '\n' && c != '\t'
}

/// What a typed text is, as the server would judge it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Check {
    /// Nothing once trimmed.
    Empty,
    /// Within the limit; the count is the server's.
    Fits(usize),
    /// Over the limit, by the server's count.
    TooLong(usize),
    /// A control character the server refuses.
    ControlCharacter,
}

/// Judge `raw` against `limit`, after the server's normalisation.
pub fn check(raw: &str, limit: usize) -> Check {
    let text = normalize(raw);
    if text.chars().any(is_refused) {
        return Check::ControlCharacter;
    }
    match length(&text) {
        0 => Check::Empty,
        count if count > limit => Check::TooLong(count),
        count => Check::Fits(count),
    }
}

/// Whether "Add" may be pressed: a fact the server will keep.
pub fn can_add(raw: &str) -> bool {
    matches!(check(raw, MAX_FACT_CHARS), Check::Fits(_))
}

/// Whether the instructions as typed may be saved: within the limit or
/// empty — empty is a clear — and different from what the server holds.
/// `stored` is the server's text, already normalised by it.
pub fn can_save_instructions(draft: &str, stored: &str) -> bool {
    match check(draft, MAX_INSTRUCTIONS_CHARS) {
        Check::TooLong(_) | Check::ControlCharacter => false,
        Check::Empty | Check::Fits(_) => normalize(draft) != stored,
    }
}

/// Whether this member may add a fact: the server keeps facts at all
/// (`assistant.facts`), and the member is the owner or the owner let every
/// member add.
pub fn may_add(server_facts: bool, owner: bool, editors: &str) -> bool {
    server_facts && (owner || editors == EVERY_MEMBER)
}

/// Whether this member may remove the fact `added_by` added: their own, or
/// any for the owner.
pub fn may_remove(added_by: i64, me: i64, owner: bool) -> bool {
    owner || added_by == me
}

/// Whether "Remove All Facts…" is offered: the owner's, with something to
/// remove.
pub fn may_remove_all(owner: bool, count: usize) -> bool {
    owner && count > 0
}

/// Who added a fact, in a byline: "you", their name, or — once they are
/// gone from the roster — "a former member", never a number.
pub fn added_by_line(added_by: i64, me: i64, name: Option<&str>) -> String {
    if added_by == me {
        return t("Added by you").to_string();
    }
    match name.map(str::trim).filter(|name| !name.is_empty()) {
        Some(name) => t1("Added by %@", name),
        None => t("Added by a former member").to_string(),
    }
}

/// Whether a message's menu offers "Add to Family Facts": for somebody who
/// may add, on their OWN message (#262) — somebody else's words, maybe from
/// a chat the rest of the family cannot see, are not theirs to hand to the
/// family and its assistant, and a fact about anyone can still be typed on
/// Family Facts — and on words: never a recording, whose body is empty, or a
/// call's record, whose body is a placeholder.
pub fn offers_from_message(
    body: &str,
    is_mine: bool,
    is_recording: bool,
    is_call: bool,
    may_add: bool,
) -> bool {
    may_add && is_mine && !is_recording && !is_call && !normalize(body).is_empty()
}

/// What "Add to Family Facts" puts in the field.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Prefill {
    pub text: String,
    /// The message was longer than a fact may be, and was cut.
    pub was_cut: bool,
}

/// A message's words, as a fact to edit before it is saved: normalised,
/// and cut to [`MAX_FACT_CHARS`] scalars at a whole character — never
/// halfway through an emoji or before its accent.
pub fn prefill(body: &str) -> Prefill {
    let text = normalize(body);
    if length(&text) <= MAX_FACT_CHARS {
        return Prefill {
            text,
            was_cut: false,
        };
    }
    let mut kept = String::new();
    let mut count = 0;
    for grapheme in text.graphemes(true) {
        let scalars = grapheme.chars().count();
        if count + scalars > MAX_FACT_CHARS {
            break;
        }
        kept.push_str(grapheme);
        count += scalars;
    }
    Prefill {
        text: normalize(&kept),
        was_cut: true,
    }
}

/// What was being done when the server refused it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Load,
    Add,
    Remove,
    RemoveAll,
}

/// A refusal, as the facts screen acts on it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Failure {
    /// `assistant_consent_required`: ask the consent the app already asks.
    ConsentRequired,
    /// `fact_not_found`: somebody else removed it first — read the list
    /// again, and say nothing.
    AlreadyGone,
    /// Anything else, in words.
    Message(String),
}

/// The protocol's error `code` for `action`, in this client's words. An
/// unknown code reads as a refusal, or as a list that did not load.
pub fn failure(code: &str, action: Action) -> Failure {
    let words = match code {
        "assistant_consent_required" => return Failure::ConsentRequired,
        "fact_not_found" => return Failure::AlreadyGone,
        "facts_full" => {
            t("The family has as many facts as this server keeps. Remove one to make room.")
        }
        "facts_allowance_used" => {
            t("This family has used its allowance of facts. Remove one to make room.")
        }
        "facts_unavailable" => t("This server can't keep new facts for the assistant right now."),
        "not_fact_author" => t("Only whoever added a fact, or the family owner, can remove it."),
        "not_family_owner" if action == Action::RemoveAll => {
            t("Only the family owner can remove every fact.")
        }
        "not_family_owner" => t("Only the family owner can add facts now."),
        "validation" => t("A fact can't be empty, and can be at most 500 characters."),
        _ if action == Action::Load => t("Couldn't load the family's facts."),
        _ => t("The server refused it."),
    };
    Failure::Message(words.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_text_is_normalised_as_the_server_normalises_it() {
        assert_eq!(normalize("  one\r\ntwo\rthree \n"), "one\ntwo\nthree");
        // Unicode White_Space at the ends, not only ASCII: a no-break space
        // and an ideographic space go; inner spacing stays as typed.
        assert_eq!(normalize("\u{00A0}a  b\u{3000}"), "a  b");
        assert_eq!(normalize("\t\n "), "");
    }

    #[test]
    fn characters_are_counted_as_the_server_counts_them() {
        // Scalars, not bytes and not UTF-16 units: an emoji outside the
        // BMP is one, and a family emoji is its seven scalars.
        assert_eq!(length("ж"), 1);
        assert_eq!(length("🙂"), 1);
        assert_eq!(length("👨‍👩‍👧‍👦"), 7);
    }

    #[test]
    fn a_fact_fits_up_to_500_and_not_one_more() {
        let at = "a".repeat(MAX_FACT_CHARS);
        let over = "a".repeat(MAX_FACT_CHARS + 1);
        assert_eq!(check(&at, MAX_FACT_CHARS), Check::Fits(500));
        assert_eq!(check(&over, MAX_FACT_CHARS), Check::TooLong(501));
        // Trimmed first: white space at the ends costs nothing.
        assert_eq!(
            check(&format!("  {at}\n"), MAX_FACT_CHARS),
            Check::Fits(500)
        );
        // A CRLF is one character once folded.
        let crlf = format!("{}\r\nb", "a".repeat(MAX_FACT_CHARS - 2));
        assert_eq!(check(&crlf, MAX_FACT_CHARS), Check::Fits(500));
        assert!(can_add(&at));
        assert!(!can_add(&over));
        assert!(!can_add("   "));
        assert_eq!(check(" \n ", MAX_FACT_CHARS), Check::Empty);
    }

    #[test]
    fn a_line_break_and_a_tab_may_be_in_it_and_no_other_control() {
        assert_eq!(check("a\tb\nc", MAX_FACT_CHARS), Check::Fits(5));
        assert_eq!(check("a\u{0007}b", MAX_FACT_CHARS), Check::ControlCharacter);
        assert_eq!(check("a\u{0000}", MAX_FACT_CHARS), Check::ControlCharacter);
        assert!(!can_add("bell\u{0007}"));
    }

    #[test]
    fn instructions_save_when_changed_and_empty_is_a_clear() {
        assert!(can_save_instructions("Answer briefly.", ""));
        assert!(!can_save_instructions(
            "  Answer briefly.\n",
            "Answer briefly."
        ));
        assert!(can_save_instructions("", "Answer briefly."));
        assert!(!can_save_instructions("   ", ""));
        let at = "a".repeat(MAX_INSTRUCTIONS_CHARS);
        assert!(can_save_instructions(&at, ""));
        assert!(!can_save_instructions(&format!("{at}a"), ""));
        assert!(!can_save_instructions("a\u{0001}", ""));
    }

    #[test]
    fn who_may_add() {
        assert!(may_add(true, true, OWNER_ONLY));
        assert!(!may_add(true, false, OWNER_ONLY));
        assert!(may_add(true, false, EVERY_MEMBER));
        // A server that keeps no facts offers nobody an Add.
        assert!(!may_add(false, true, EVERY_MEMBER));
        // Anything but "members" is the owner alone.
        assert!(!may_add(true, false, "everyone"));
    }

    #[test]
    fn who_may_remove() {
        assert!(may_remove(7, 7, false));
        assert!(!may_remove(7, 8, false));
        assert!(may_remove(7, 8, true));
        assert!(may_remove_all(true, 1));
        assert!(!may_remove_all(true, 0));
        assert!(!may_remove_all(false, 3));
    }

    #[test]
    fn the_byline_names_who_added_it() {
        assert_eq!(added_by_line(7, 7, Some("Mia")), "Added by you");
        assert_eq!(added_by_line(8, 7, Some("Mia")), "Added by Mia");
        assert_eq!(added_by_line(8, 7, None), "Added by a former member");
        assert_eq!(added_by_line(8, 7, Some("  ")), "Added by a former member");
    }

    #[test]
    fn a_message_offers_it_only_with_words_to_keep() {
        assert!(offers_from_message(
            "Mia is allergic to peanuts.",
            true,
            false,
            false,
            true
        ));
        assert!(!offers_from_message(
            "Mia is allergic to peanuts.",
            true,
            false,
            false,
            false
        ));
        assert!(!offers_from_message("", true, true, false, true));
        assert!(!offers_from_message("Voice call", true, false, true, true));
        assert!(!offers_from_message(" \n ", true, false, false, true));
    }

    /// Only on the reader's own message (#262): somebody else's words are
    /// not theirs to hand to the family and its assistant.
    #[test]
    fn a_message_offers_it_only_to_whoever_wrote_it() {
        assert!(!offers_from_message(
            "Mia is allergic to peanuts.",
            false,
            false,
            false,
            true
        ));
    }

    #[test]
    fn a_short_message_goes_in_whole_trimmed() {
        let filled = prefill("  The gate code is 4711.\r\n");
        assert_eq!(filled.text, "The gate code is 4711.");
        assert!(!filled.was_cut);
    }

    #[test]
    fn a_long_message_is_cut_at_a_whole_character() {
        let filled = prefill(&"a".repeat(600));
        assert_eq!(length(&filled.text), MAX_FACT_CHARS);
        assert!(filled.was_cut);
        // A family emoji (seven scalars) straddling 500 is left out whole,
        // never cut into a man and a woman.
        let body = format!("{}👨‍👩‍👧‍👦 and more", "a".repeat(495));
        let filled = prefill(&body);
        assert_eq!(filled.text, "a".repeat(495));
        assert!(filled.was_cut);
        // The cut is trimmed again: no trailing space left behind.
        let spaced = format!("{} {}", "a".repeat(499), "b".repeat(10));
        let filled = prefill(&spaced);
        assert_eq!(filled.text, "a".repeat(499));
        assert!(can_add(&filled.text));
    }

    #[test]
    fn each_refusal_is_said_in_words() {
        assert_eq!(
            failure("assistant_consent_required", Action::Add),
            Failure::ConsentRequired
        );
        assert_eq!(
            failure("fact_not_found", Action::Remove),
            Failure::AlreadyGone
        );
        let said = |code: &str, action: Action| match failure(code, action) {
            Failure::Message(words) => words,
            other => panic!("{code}: {other:?}"),
        };
        assert_eq!(
            said("facts_full", Action::Add),
            "The family has as many facts as this server keeps. Remove one to make room."
        );
        assert_eq!(
            said("facts_allowance_used", Action::Add),
            "This family has used its allowance of facts. Remove one to make room."
        );
        assert_eq!(
            said("facts_unavailable", Action::Add),
            "This server can't keep new facts for the assistant right now."
        );
        assert_eq!(
            said("not_fact_author", Action::Remove),
            "Only whoever added a fact, or the family owner, can remove it."
        );
        assert_eq!(
            said("not_family_owner", Action::RemoveAll),
            "Only the family owner can remove every fact."
        );
        assert_eq!(
            said("not_family_owner", Action::Add),
            "Only the family owner can add facts now."
        );
        assert_eq!(
            said("validation", Action::Add),
            "A fact can't be empty, and can be at most 500 characters."
        );
        assert_eq!(
            said("not_in_family", Action::Load),
            "Couldn't load the family's facts."
        );
        assert_eq!(said("not_in_family", Action::Add), "The server refused it.");
    }
}
