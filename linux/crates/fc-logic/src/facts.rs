//! The family's facts (docs/protocol.md, "The family's own assistant"; `Facts.cs`): the list, the
//! add and the removes, each answering what the server said ([`FactsModel`]); a fact's byline in
//! the reader's own date ([`byline`]); and one Add, from the field to a saved fact, with the consent
//! question where it is needed ([`save`]).
//!
//! Facts take no frame, so whoever shows them reads them again — on every opening and after every
//! change — and nothing here caches them. The rules are `fc_text::facts`' and the words
//! `fc_core::text::family_facts`'.
//!
//! ONE ADD, TWO DOORS: the Family dialog's "Add a Fact" and a message's "Add to Family Facts" open
//! the same dialog and save through the same [`save`], so the two cannot differ. Unlike Windows —
//! whose window shows one dialog at a time, so its Add closed for the question and opened again —
//! a libadwaita dialog takes the consent question OVER it: the field stays where it is, with the
//! words the member typed, and a refusal is said under them.

use std::cell::Cell;
use std::future::Future;
use std::rc::Rc;

use fc_core::protocol::{ApiClient, ApiError, AssistantFactDto, error_codes};
use fc_core::text::family_facts;
use fc_core::text::string_catalog::StringCatalog;
use fc_text::facts::{self, Action};
use time::format_description::well_known::Rfc3339;
use time::{OffsetDateTime, PrimitiveDateTime};

use crate::date_culture::{self, DateCulture, TimeZone};
use crate::{backdrop_consent, consented_ask};

/// The family's facts, over the client (`FactsModel`).
pub struct FactsModel {
    api: Rc<ApiClient>,
}

impl std::fmt::Debug for FactsModel {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("FactsModel").finish_non_exhaustive()
    }
}

impl FactsModel {
    pub fn new(api: Rc<ApiClient>) -> Self {
        FactsModel { api }
    }

    /// Every fact, oldest first.
    pub async fn list(&self) -> Result<Vec<AssistantFactDto>, ApiError> {
        self.api
            .assistant_facts()
            .await
            .into_result()
            .map(|answer| answer.facts.unwrap_or_default())
    }

    /// Save a fact, normalised as the server will keep it. One the server would refuse is never
    /// sent: it is answered here as the `validation` the server would have answered.
    pub async fn add(&self, raw: &str) -> Result<AssistantFactDto, ApiError> {
        if !facts::can_add(raw) {
            return Err(ApiError::new(
                error_codes::VALIDATION,
                "not sent: the server would refuse it",
                400,
            ));
        }
        self.api
            .add_assistant_fact(&facts::normalize(raw))
            .await
            .into_result()
            .map(|answer| answer.fact)
    }

    /// Remove one: whoever added it, or the owner.
    pub async fn remove(&self, fact_id: i64) -> Result<(), ApiError> {
        self.api
            .remove_assistant_fact(fact_id)
            .await
            .into_result()
            .map(|_| ())
    }

    /// Remove every fact at once — the owner's.
    pub async fn remove_all(&self) -> Result<(), ApiError> {
        self.api
            .remove_all_assistant_facts()
            .await
            .into_result()
            .map(|_| ())
    }
}

/// The byline under a fact: who added it, then the day, where the server said when — "Added by
/// Anna · 12/14/2026" in the reader's own date format and zone. `name` is the member's name while
/// they are still in the family, else `None`.
pub fn byline(
    fact: &AssistantFactDto,
    me: i64,
    name: Option<&str>,
    say: &dyn StringCatalog,
    culture: &DateCulture,
    zone: &dyn TimeZone,
) -> String {
    let who = family_facts::added_by(fact.added_by, me, name, say);
    let when = fact
        .created_at
        .as_deref()
        .and_then(|at| OffsetDateTime::parse(at.trim(), &Rfc3339).ok());
    match when {
        Some(at) => {
            let local = date_culture::local(at, zone);
            let wall = PrimitiveDateTime::new(local.date(), local.time());
            format!("{who} · {}", culture.format(wall, "d"))
        }
        None => who,
    }
}

/// Must the member be asked before a fact is sent? Only where there is somebody named to agree to
/// — the board's backdrop's rule (`backdrop_consent::asks_first`).
pub fn asks_first(processor: Option<&str>, agreed_at: Option<&str>) -> bool {
    backdrop_consent::asks_first(processor, agreed_at)
}

/// How the consent question ended, as Add acts on it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Agreement {
    /// A yes the session now holds.
    Agreed,
    /// Not Now, or the question closed: nothing is sent, and nothing is said.
    NotNow,
    /// A yes the server would not keep.
    NotSaved,
    /// The server names nobody to agree to, so nothing can be asked — and nothing is sent.
    NobodyNamed,
}

/// How one press of Add ended.
#[derive(Debug, Clone, PartialEq)]
pub enum Saved {
    /// The fact as the server kept it: the dialog closes, and the list is read again.
    Fact(AssistantFactDto),
    /// The member said Not Now: nothing went anywhere, and the dialog stays as it was.
    Declined,
    /// Nothing was saved, and this says why — under the words, which stay.
    Problem(String),
}

/// One press of Add, from the typed text to a saved fact (`FactAdding.RunAsync`, one round of it):
/// the consent question first for a member who has not agreed, and once more after the server's
/// own `assistant_consent_required` (`consented_ask::run`), then the request.
///
/// - `asks_first`: read when Add is pressed, from the session as it is then ([`asks_first`]).
/// - `ask`: the consent question, and the answer recorded on the server. Called at most once.
/// - `add`: the request ([`FactsModel::add`]). Called at most twice.
pub async fn save<AskFirst, Ask, Asked, Add, Added>(
    asks_first: AskFirst,
    mut ask: Ask,
    add: Add,
    say: &dyn StringCatalog,
) -> Saved
where
    AskFirst: FnOnce() -> bool,
    Ask: FnMut() -> Asked,
    Asked: Future<Output = Agreement>,
    Add: FnMut() -> Added,
    Added: Future<Output = Result<AssistantFactDto, ApiError>>,
{
    let last = Rc::new(Cell::new(None));
    let answered = Rc::clone(&last);
    let outcome = consented_ask::run(
        asks_first,
        move || {
            let asked = ask();
            let answered = Rc::clone(&answered);
            async move {
                let agreement = asked.await;
                answered.set(Some(agreement));
                agreement == Agreement::Agreed
            }
        },
        add,
    )
    .await;
    if let Some(fact) = outcome.value {
        return Saved::Fact(fact);
    }
    if outcome.declined {
        return match last.get() {
            // A yes that did not stick is said, never swallowed: Add pressed again asks again.
            Some(Agreement::NotSaved) => {
                Saved::Problem(say.get("Couldn't save your answer. Try again.").to_string())
            }
            Some(Agreement::NobodyNamed) => {
                Saved::Problem(say.get("The server refused it.").to_string())
            }
            _ => Saved::Declined,
        };
    }
    let error = outcome
        .error
        .unwrap_or_else(|| ApiError::transport("no answer"));
    Saved::Problem(family_facts::failure_words(
        &family_facts::failure(&error, Action::Add, say),
        say,
    ))
}
