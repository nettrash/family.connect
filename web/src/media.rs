//! Attachment bytes, in this tab's memory.
//!
//! An `<img>` cannot send the session's token and a token in a URL is
//! refused, so every picture, poster, recording and file is fetched with
//! `fetch` and drawn from an object URL (docs/protocol.md, "A browser is a
//! client too"). This is where those URLs live: one per attachment and
//! variant, fetched once however many bubbles ask, bounded so a long
//! session does not hold every photo it ever scrolled past, and all of them
//! let go at sign-out.
//!
//! Two kinds of id are never fetched. A PROVISIONAL id (negative) is an
//! attachment still in the outbox, drawn from the bytes the store holds for
//! it; and a server id this device uploaded is drawn from the same bytes
//! through `Store::aliases`, rather than fetching back what it just sent.

use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use fc_text::i18n::t;
use wasm_bindgen::closure::Closure;
use wasm_bindgen::JsCast;
use wasm_bindgen_futures::spawn_local;
use web_sys::{Blob, Url};
use yew::prelude::*;

use crate::api;
use crate::live::Live;

/// Which bytes of an attachment — or which of a person's profile pictures.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Variant {
    /// The small JPEG: a photo's preview, a video's poster.
    Preview,
    /// The file itself.
    Original,
    /// A USER's profile picture at this `avatar_version`, under the user's
    /// id. The version is part of the key because it is the cache key the
    /// protocol offers: a version is never reused for another picture, so a
    /// new one is simply a new entry (docs/protocol.md, `avatar_version`).
    Avatar(i64),
    /// A STICKER's bytes — a pack item's picture, or the one attachment of
    /// a sticker message. The same bytes `Original` would fetch, and ALWAYS
    /// those: a sticker is never drawn from a preview, whatever
    /// `has_preview` says, because a preview is a JPEG and a JPEG has no
    /// transparency and one frame (docs/protocol.md, "And it has no
    /// preview"). Its own variant because it needs its own bound: a panel
    /// draws the whole pack at once, and `ORIGINAL_CAP` is sixteen.
    Sticker,
    /// An ANIMATION's video, downloaded by its TILE to play by itself
    /// (docs/protocol.md, "Animations") — the one exception to "a tile
    /// never downloads a video", bounded at 8 MiB each by
    /// `fc_text::animation_source::plays_in_tile`. The same bytes `Original`
    /// would fetch; its own variant because it needs its own bound: a chat
    /// scrolled through a run of them must not push out the handful of
    /// originals just opened, nor they the tiles on screen.
    Animation,
}

impl Variant {
    /// Which of the four bounds this counts against.
    fn kind(self) -> u8 {
        match self {
            Variant::Preview => 0,
            Variant::Original => 1,
            Variant::Avatar(_) => 2,
            Variant::Sticker => 3,
            Variant::Animation => 4,
        }
    }

    /// The variant that is the very same bytes under another bound, if any:
    /// an animation's tile and its viewer (or Save) share one download.
    fn same_bytes(self) -> Option<Variant> {
        match self {
            Variant::Original => Some(Variant::Animation),
            Variant::Animation => Some(Variant::Original),
            _ => None,
        }
    }

    /// The bytes of a queued attachment this variant draws from, if any.
    fn staged(self, bytes: &crate::staged::StagedBytes) -> Option<Blob> {
        match self {
            Variant::Preview => bytes.preview.clone(),
            Variant::Original | Variant::Sticker | Variant::Animation => bytes.file.clone(),
            // A profile picture is never an outbox attachment.
            Variant::Avatar(_) => None,
        }
    }
}

/// How many previews are held. A preview is a few tens of kilobytes, so
/// this is a few megabytes — and far more than one screen of a chat.
pub const PREVIEW_CAP: usize = 400;

/// How many originals are held. An original may be a hundred-megabyte
/// video, so only the handful just looked at.
pub const ORIGINAL_CAP: usize = 16;

/// How many animations' videos are held for their tiles: more than one
/// screen of them, each at most 8 MiB and in practice a few hundred
/// kilobytes.
pub const ANIMATION_CAP: usize = 24;

/// How many profile pictures are held: a family's faces, many times over.
pub const AVATAR_CAP: usize = 200;

/// How many stickers are held AT LEAST: a whole pack at the server's
/// default of two hundred, and the ones in the chat on screen beside it.
/// Each is at most the pack's per-item ceiling, and in practice a few tens
/// of kilobytes — this is the client's cache of the pack's bytes, "for the
/// tab and no longer" (docs/protocol.md, "A client keeps the pack").
pub const STICKER_CAP: usize = 280;

/// How many stickers are held beside the pack's own: the ones sent in the
/// chat on screen, which are copies under ids of their own.
pub const STICKER_MARGIN: usize = 80;

/// The stickers' bound for THIS family. `max_pack_items` is the operator's
/// to set, and a pack may hold more than it (a ceiling lowered under a
/// family freezes its pack, it does not trim it), so the bound is whichever
/// is larger — what the pack may hold or what it does — and the margin on
/// top. A bound below the pack would let a panel evict its own cells while
/// it draws them: every reopen fetching again what the last one let go,
/// and a cell left holding a URL that has been revoked under it.
pub fn sticker_cap(max_items: Option<i64>, held: usize) -> usize {
    let allowed = max_items.map_or(0, |items| items.max(0) as usize);
    STICKER_CAP.max(allowed.max(held).saturating_add(STICKER_MARGIN))
}

struct Entry {
    url: String,
    /// Kept so a second key for the same bytes — an upload's server id —
    /// can have a URL of its own, and so Save has the bytes.
    blob: Blob,
    used: u64,
}

#[derive(Default)]
struct Cache {
    /// The session the entries belong to.
    session: u64,
    entries: HashMap<(i64, Variant), Entry>,
    tick: u64,
    /// Fetches in flight, and who is waiting for each.
    waiting: HashMap<(i64, Variant), Vec<Callback<Option<String>>>>,
    /// Profile pictures the server said it does not have — a member with
    /// none at that version, or somebody this reader may not see — settled
    /// for the session rather than asked for again on every draw. Never a
    /// failure that was only a bad minute: that is tried again.
    missing: std::collections::HashSet<(i64, Variant)>,
    /// The stickers' bound as the loader last worked it out from the
    /// family's pack ([`sticker_cap`]); never below [`STICKER_CAP`].
    sticker_cap: usize,
}

impl Cache {
    fn revoke_all(&mut self) {
        for (_, entry) in self.entries.drain() {
            let _ = Url::revoke_object_url(&entry.url);
        }
        self.waiting.clear();
        self.missing.clear();
    }

    fn touch(&mut self, key: (i64, Variant)) -> Option<String> {
        self.tick += 1;
        let tick = self.tick;
        self.entries.get_mut(&key).map(|entry| {
            entry.used = tick;
            entry.url.clone()
        })
    }

    fn insert(&mut self, key: (i64, Variant), blob: Blob) -> Option<String> {
        let url = Url::create_object_url_with_blob(&blob).ok()?;
        self.tick += 1;
        if let Some(old) = self.entries.insert(
            key,
            Entry {
                url: url.clone(),
                blob,
                used: self.tick,
            },
        ) {
            let _ = Url::revoke_object_url(&old.url);
        }
        let cap = match key.1 {
            Variant::Preview => PREVIEW_CAP,
            Variant::Original => ORIGINAL_CAP,
            Variant::Avatar(_) => AVATAR_CAP,
            Variant::Sticker => self.sticker_cap.max(STICKER_CAP),
            Variant::Animation => ANIMATION_CAP,
        };
        let kind = key.1.kind();
        while self
            .entries
            .keys()
            .filter(|held| held.1.kind() == kind)
            .count()
            > cap
        {
            let Some(oldest) = self
                .entries
                .iter()
                .filter(|(held, _)| held.1.kind() == kind && **held != key)
                .min_by_key(|(_, entry)| entry.used)
                .map(|(held, _)| *held)
            else {
                break;
            };
            if let Some(entry) = self.entries.remove(&oldest) {
                let _ = Url::revoke_object_url(&entry.url);
            }
        }
        Some(url)
    }
}

/// The app's one media cache, handed to the views as a context.
#[derive(Clone)]
pub struct MediaLoader {
    live: Live,
    cache: Rc<RefCell<Cache>>,
}

impl PartialEq for MediaLoader {
    fn eq(&self, other: &Self) -> bool {
        Rc::ptr_eq(&self.cache, &other.cache)
    }
}

impl MediaLoader {
    pub fn new(live: Live) -> Self {
        let session = live.session();
        MediaLoader {
            live,
            cache: Rc::new(RefCell::new(Cache {
                session,
                ..Cache::default()
            })),
        }
    }

    /// Everything held belongs to the session in front of the reader, or
    /// goes: one person's photos never draw in the next person's tab.
    fn fresh(&self) {
        let session = self.live.session();
        let mut cache = self.cache.borrow_mut();
        if cache.session != session {
            cache.revoke_all();
            cache.session = session;
        }
        cache.sticker_cap = self.sticker_room();
    }

    /// How many stickers this family's pack needs held ([`sticker_cap`]),
    /// from the pack as the tab holds it now.
    fn sticker_room(&self) -> usize {
        self.live.read(|state| {
            let pack = &state.store.pack;
            sticker_cap(pack.limits.map(|limits| limits.items), pack.items.len())
        })
    }

    /// Let go of everything — at sign-out.
    pub fn clear(&self) {
        self.cache.borrow_mut().revoke_all();
    }

    /// The URL for these bytes, if this tab already has them — from the
    /// cache, from an upload this device made, or from the outbox.
    pub fn get(&self, id: i64, variant: Variant) -> Option<String> {
        self.fresh();
        if let Some(url) = self.cache.borrow_mut().touch((id, variant)) {
            return Some(url);
        }
        // The same bytes, already here under the other bound: a URL of its
        // own, and no second download.
        let twin = variant.same_bytes().and_then(|twin| {
            self.cache
                .borrow()
                .entries
                .get(&(id, twin))
                .map(|entry| entry.blob.clone())
        });
        if let Some(blob) = twin {
            return self.cache.borrow_mut().insert((id, variant), blob);
        }
        // A profile picture's id is a USER's: nothing below — an upload's
        // alias, an outbox id — is about one.
        if matches!(variant, Variant::Avatar(_)) {
            return None;
        }
        // A server id this device uploaded: the bytes its bubble drew from.
        let provisional = self
            .live
            .read(|state| state.store.aliases.get(&id).copied());
        if let Some(provisional) = provisional {
            if let Some(blob) = self.held(provisional, variant) {
                return self.cache.borrow_mut().insert((id, variant), blob);
            }
        }
        if id < 0 {
            let blob = self.live.read(|state| {
                state
                    .store
                    .bytes
                    .get(&id)
                    .and_then(|bytes| variant.staged(bytes))
            });
            return blob.and_then(|blob| self.cache.borrow_mut().insert((id, variant), blob));
        }
        None
    }

    /// Bytes this tab already has under a server id — a picture it has just
    /// pinned itself — so drawing it does not fetch back what was sent.
    /// Never over bytes already held: their URL may be on screen.
    pub fn seed(&self, id: i64, variant: Variant, blob: Blob) {
        self.fresh();
        let mut cache = self.cache.borrow_mut();
        if !cache.entries.contains_key(&(id, variant)) {
            let _ = cache.insert((id, variant), blob);
        }
    }

    /// The bytes behind a cached entry, or behind a provisional id — what
    /// a sticker is SENT from: the pack's own bytes, as cached, uploaded
    /// again untouched (docs/protocol.md, "Sending one").
    pub fn held(&self, id: i64, variant: Variant) -> Option<Blob> {
        {
            let cache = self.cache.borrow();
            if cache.session != self.live.session() {
                return None;
            }
            if let Some(entry) = cache.entries.get(&(id, variant)) {
                return Some(entry.blob.clone());
            }
        }
        self.live.read(|state| {
            state
                .store
                .bytes
                .get(&id)
                .and_then(|bytes| variant.staged(bytes))
        })
    }

    /// The bytes themselves, fetched through the same cache when this tab
    /// has none — a recording whose sound is taken out for its text is the
    /// file a player already fetched, or the one it would fetch. None when
    /// they could not be had.
    pub async fn bytes(&self, id: i64, variant: Variant) -> Option<Blob> {
        if self.get(id, variant).is_none() {
            let (sent, heard) = futures::channel::oneshot::channel();
            let sent = RefCell::new(Some(sent));
            self.load(
                id,
                variant,
                Callback::from(move |url: Option<String>| {
                    if let Some(sent) = sent.borrow_mut().take() {
                        let _ = sent.send(url);
                    }
                }),
            );
            heard.await.ok()??;
        }
        self.held(id, variant)
    }

    /// The URL for these bytes, fetching them if this tab has none; `done`
    /// hears once, with None when they could not be had. Fetches of the
    /// same bytes are shared.
    pub fn load(&self, id: i64, variant: Variant, done: Callback<Option<String>>) {
        if let Some(url) = self.get(id, variant) {
            done.emit(Some(url));
            return;
        }
        // An outbox id whose bytes are gone — the message was sent, and
        // they went with its row: fetched under the id the server gave it.
        if id < 0 {
            let landed = self.live.read(|state| {
                state
                    .store
                    .aliases
                    .iter()
                    .find(|(_, provisional)| **provisional == id)
                    .map(|(real, _)| *real)
            });
            match landed {
                Some(real) => self.load(real, variant, done),
                None => done.emit(None),
            }
            return;
        }
        let key = (id, variant);
        if id == 0 || self.cache.borrow().missing.contains(&key) {
            done.emit(None);
            return;
        }
        let first = {
            let mut cache = self.cache.borrow_mut();
            let waiting = cache.waiting.entry(key).or_default();
            waiting.push(done);
            waiting.len() == 1
        };
        if !first {
            return;
        }
        let (session, token) = self.live.read(|state| (state.session, state.token.clone()));
        let live = self.live.clone();
        let cache = self.cache.clone();
        let this = self.clone();
        spawn_local(async move {
            let fetched = match (token, variant) {
                (Some(token), Variant::Avatar(_)) => match api::avatar_bytes(&token, id).await {
                    Ok(blob) => Some(blob),
                    // The one answer for "no picture" and "not yours to
                    // see" alike (docs/protocol.md, `GET /users/{id}/avatar`).
                    Err(error) => {
                        if error.code() == Some("user_not_found") && live.is_live(session) {
                            cache.borrow_mut().missing.insert(key);
                        }
                        None
                    }
                },
                (Some(token), _) => api::attachment_bytes(&token, id, variant == Variant::Preview)
                    .await
                    .ok(),
                (None, _) => None,
            };
            // The bound as the pack stands NOW: the limits may have
            // arrived, or the pack grown, while these bytes were on their
            // way.
            cache.borrow_mut().sticker_cap = this.sticker_room();
            let url = fetched
                .filter(|_| live.is_live(session))
                .and_then(|blob| cache.borrow_mut().insert(key, blob));
            let waiters = cache.borrow_mut().waiting.remove(&key).unwrap_or_default();
            for waiter in waiters {
                waiter.emit(url.clone());
            }
        });
    }
}

/// How long after a failed fetch the next try waits, by try — then no more
/// tries until the bubble is drawn again, or the reader asks for one
/// (`Media::retry`). A flaky network gets a few chances; a server that has
/// lost the bytes does not get hammered.
pub const RETRY_MS: [u32; 3] = [2_000, 8_000, 30_000];

#[cfg(test)]
thread_local! {
    /// A test's own waits between tries, short enough to wait out
    /// (`testing::QuickRetries`).
    static TEST_RETRY_MS: RefCell<Option<Vec<u32>>> = const { RefCell::new(None) };
}

/// The wait before try `attempt + 1`, or None when the tries are spent.
fn retry_wait(attempt: usize) -> Option<u32> {
    #[cfg(test)]
    if let Some(waits) = TEST_RETRY_MS.with(|waits| waits.borrow().clone()) {
        return waits.get(attempt).copied();
    }
    RETRY_MS.get(attempt).copied()
}

/// Some bytes as a bubble draws them: here, on their way, or given up on.
#[derive(Clone, PartialEq)]
pub struct Media {
    /// The URL to draw them from, once they are here.
    pub url: Option<String>,
    /// The tries ran out with nothing (#254). A missing URL alone does not
    /// say this: it is also the ordinary "on their way".
    pub failed: bool,
    /// One more try, at once: what "Tap to try again" does. Asked by a
    /// person, so it does not wait out the backoff again; if it fails too,
    /// `failed` comes straight back. Every other drawing of the same bytes
    /// tries with it (`retry_event`).
    pub retry: Callback<()>,
}

impl Media {
    /// What a failed picture says, and what tapping it does.
    pub fn failure_words() -> &'static str {
        // What the hand does: a tap on a phone, a click on a computer (#221).
        if crate::views::attach::phone_like() {
            t("Couldn't load. Tap to try again.")
        } else {
            t("Couldn't load. Click to try again.")
        }
    }
}

/// The window event a retry is told by, one per attachment and variant.
/// Every bubble and button drawing the same bytes tries again together:
/// the viewer's picture and its Download and Copy Image all come back from
/// the one tap, in one request, since the loader shares a fetch in flight.
fn retry_event(id: i64, variant: Variant) -> String {
    format!("fc-media-retry:{id}:{variant:?}")
}

/// The URL to draw these bytes from — at once when this tab has them,
/// and once they have been fetched otherwise. `wanted` false asks for
/// nothing: a hidden row, a video whose tile has no poster. A failed fetch
/// is tried again, a few times, while the bubble is on screen.
#[hook]
pub fn use_media(id: i64, variant: Variant, wanted: bool) -> Option<String> {
    use_media_state(id, variant, wanted).url
}

/// The current URL and whether its bounded fetch/retry sequence ended without
/// one. A missing URL alone is not enough: it is also the ordinary loading state.
#[hook]
pub fn use_media_result(id: i64, variant: Variant, wanted: bool) -> (Option<String>, bool) {
    let media = use_media_state(id, variant, wanted);
    (media.url, media.failed)
}

/// `use_media`, with what a picture needs to stop spinning when it will not
/// come: whether the tries ran out, and the way to ask again (#254).
#[hook]
pub fn use_media_state(id: i64, variant: Variant, wanted: bool) -> Media {
    let loader = use_context::<MediaLoader>();
    let fetched = use_state(|| Option::<(i64, Variant, String)>::None);
    let failed = use_state(|| Option::<(i64, Variant)>::None);
    let tries = use_state(|| 0usize);
    // Moved on by each try the reader asks for. The try count stays where
    // it ran out, so that one fails straight back to `failed`.
    let asked = use_state(|| 0u32);
    let asks = use_mut_ref(|| 0u32);
    {
        let failed = failed.clone();
        let asked = asked.clone();
        use_effect_with((id, variant), move |(id, variant)| {
            let heard = Closure::<dyn Fn()>::new(move || {
                *asks.borrow_mut() += 1;
                failed.set(None);
                asked.set(*asks.borrow());
            });
            let name = retry_event(*id, *variant);
            let window = web_sys::window();
            if let Some(window) = &window {
                let _ =
                    window.add_event_listener_with_callback(&name, heard.as_ref().unchecked_ref());
            }
            move || {
                if let Some(window) = &window {
                    let _ = window
                        .remove_event_listener_with_callback(&name, heard.as_ref().unchecked_ref());
                }
            }
        });
    }
    let current = (*fetched)
        .clone()
        .filter(|(held, kind, _)| *held == id && *kind == variant)
        .map(|(_, _, url)| url)
        .or_else(|| {
            loader
                .as_ref()
                .filter(|_| wanted)
                .and_then(|loader| loader.get(id, variant))
        });
    {
        let fetched = fetched.clone();
        let failed = failed.clone();
        let tries = tries.clone();
        let have = current.is_some();
        let attempt = *tries;
        use_effect_with(
            (id, variant, wanted, have, attempt, *asked),
            move |(id, variant, wanted, have, attempt, _)| {
                // The try waiting to happen, dropped (and so cancelled) with
                // the bubble.
                let pending: Rc<RefCell<Option<gloo_timers::callback::Timeout>>> =
                    Rc::new(RefCell::new(None));
                if *wanted && !*have {
                    if let Some(loader) = loader {
                        let (id, variant, attempt) = (*id, *variant, *attempt);
                        let later = pending.clone();
                        loader.load(
                            id,
                            variant,
                            Callback::from(move |url: Option<String>| match url {
                                Some(url) => {
                                    failed.set(None);
                                    fetched.set(Some((id, variant, url)));
                                }
                                None => {
                                    if let Some(wait) = retry_wait(attempt) {
                                        let tries = tries.clone();
                                        *later.borrow_mut() = Some(
                                            gloo_timers::callback::Timeout::new(wait, move || {
                                                tries.set(attempt + 1)
                                            }),
                                        );
                                    } else {
                                        failed.set(Some((id, variant)));
                                    }
                                }
                            }),
                        );
                    }
                }
                move || {
                    pending.borrow_mut().take();
                }
            },
        );
    }
    let retry = Callback::from(move |()| {
        if let (Some(window), Ok(event)) = (
            web_sys::window(),
            web_sys::Event::new(&retry_event(id, variant)),
        ) {
            let _ = window.dispatch_event(&event);
        }
    });
    let failed = current.is_none() && *failed == Some((id, variant));
    Media {
        url: current,
        failed,
        retry,
    }
}

/// Hand the browser a download of `url` under `name` — Save, and a file
/// row's click.
pub fn download(url: &str, name: &str) {
    let Some(document) = web_sys::window().and_then(|window| window.document()) else {
        return;
    };
    let Ok(anchor) = document.create_element("a") else {
        return;
    };
    let _ = anchor.set_attribute("href", url);
    let _ = anchor.set_attribute("download", name);
    let _ = anchor.set_attribute("rel", "noopener");
    if let Some(body) = document.body() {
        let _ = body.append_child(&anchor);
        if let Ok(anchor) = wasm_bindgen::JsCast::dyn_into::<web_sys::HtmlElement>(anchor) {
            anchor.click();
            anchor.remove();
        }
    }
}

/// For other modules' tests.
#[cfg(test)]
pub mod testing {
    use super::TEST_RETRY_MS;

    /// Waits between tries short enough for a test to see a picture give up,
    /// for as long as this is held. The real ones are 40 s in all.
    pub struct QuickRetries;

    impl QuickRetries {
        pub fn new(waits: &[u32]) -> Self {
            TEST_RETRY_MS.with(|held| *held.borrow_mut() = Some(waits.to_vec()));
            QuickRetries
        }
    }

    impl Drop for QuickRetries {
        fn drop(&mut self) {
            TEST_RETRY_MS.with(|held| *held.borrow_mut() = None);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::live::AppState;
    use crate::staged::StagedBytes;

    fn blob(text: &str) -> Blob {
        let parts = js_sys::Array::of1(&wasm_bindgen::JsValue::from_str(text));
        Blob::new_with_str_sequence(&parts).expect("a blob")
    }

    fn loader() -> MediaLoader {
        MediaLoader::new(Live::new(
            AppState {
                token: Some("t".into()),
                ..AppState::default()
            },
            Rc::new(|| {}),
        ))
    }

    /// An attachment still in the outbox draws from the bytes the store
    /// holds — and after it lands, its server id draws from the same
    /// bytes, under a URL of its own.
    #[wasm_bindgen_test::wasm_bindgen_test]
    fn an_upload_draws_from_this_devices_own_bytes() {
        let loader = loader();
        let session = loader.live.session();
        loader.live.update(session, |state| {
            state.store.bytes.insert(
                -1,
                StagedBytes {
                    file: Some(blob("full")),
                    preview: Some(blob("small")),
                },
            );
        });
        let provisional = loader
            .get(-1, Variant::Preview)
            .expect("drawn from the outbox");
        assert!(provisional.starts_with("blob:"));
        assert_eq!(
            loader.get(-2, Variant::Preview),
            None,
            "nothing held, nothing fetched"
        );

        loader.live.update(session, |state| {
            state.store.aliases.insert(501, -1);
            state.store.bytes.clear();
        });
        let real = loader
            .get(501, Variant::Preview)
            .expect("drawn from the same bytes");
        assert_ne!(real, provisional, "a URL of its own");
        assert!(loader.held(501, Variant::Preview).is_some());
    }

    /// Bounded: past the cap the least recently used goes, and never the
    /// one just added.
    #[wasm_bindgen_test::wasm_bindgen_test]
    fn the_cache_lets_go_of_the_least_recently_used() {
        let loader = loader();
        for id in 1..=(ORIGINAL_CAP as i64 + 1) {
            loader
                .cache
                .borrow_mut()
                .insert((id, Variant::Original), blob("x"));
            if id == 1 {
                continue;
            }
            // Keep the first one warm.
            loader.get(1, Variant::Original);
        }
        let held: Vec<i64> = {
            let cache = loader.cache.borrow();
            let mut ids: Vec<i64> = cache.entries.keys().map(|key| key.0).collect();
            ids.sort();
            ids
        };
        assert_eq!(held.len(), ORIGINAL_CAP);
        assert!(held.contains(&1), "used recently");
        assert!(!held.contains(&2), "the least recently used went");
        assert!(held.contains(&(ORIGINAL_CAP as i64 + 1)));
    }

    /// A sticker draws from the file itself — in the outbox and after —
    /// and is bounded on its own, so a panel of the whole pack does not
    /// push the photos just looked at out of the cache, nor they it.
    #[wasm_bindgen_test::wasm_bindgen_test]
    fn a_sticker_draws_from_the_file_and_has_its_own_bound() {
        let loader = loader();
        let session = loader.live.session();
        loader.live.update(session, |state| {
            state.store.bytes.insert(
                -1,
                StagedBytes {
                    file: Some(blob("the sticker")),
                    preview: None,
                },
            );
        });
        assert!(
            loader.get(-1, Variant::Sticker).is_some(),
            "a pending sticker draws from the bytes being sent"
        );
        assert!(loader.held(-1, Variant::Sticker).is_some());
        assert_eq!(loader.get(-1, Variant::Preview), None, "it has no preview");
        for id in 1..=(ORIGINAL_CAP as i64 + 8) {
            loader
                .cache
                .borrow_mut()
                .insert((id, Variant::Sticker), blob("x"));
        }
        let cache = loader.cache.borrow();
        let stickers = cache
            .entries
            .keys()
            .filter(|key| key.1 == Variant::Sticker)
            .count();
        assert_eq!(
            stickers,
            ORIGINAL_CAP + 9,
            "not held to the originals' sixteen"
        );
    }

    /// AN ANIMATION'S VIDEO, downloaded by its tile, is bounded on its own
    /// — a run of them scrolled past pushes out neither the originals just
    /// opened nor the stickers — and the viewer (or Save) of the same
    /// animation draws from the bytes the tile already has, under a URL of
    /// its own, with no second download.
    #[wasm_bindgen_test::wasm_bindgen_test]
    fn an_animations_video_has_its_own_bound_and_one_download() {
        let loader = loader();
        loader
            .cache
            .borrow_mut()
            .insert((7, Variant::Original), blob("opened"));
        for id in 100..(100 + ANIMATION_CAP as i64 + 5) {
            loader
                .cache
                .borrow_mut()
                .insert((id, Variant::Animation), blob("moving"));
        }
        {
            let cache = loader.cache.borrow();
            let count = |variant| cache.entries.keys().filter(|key| key.1 == variant).count();
            assert_eq!(count(Variant::Animation), ANIMATION_CAP);
            assert_eq!(count(Variant::Original), 1, "the original stayed");
        }
        let tile = loader.get(120, Variant::Animation).expect("held");
        let viewer = loader
            .get(120, Variant::Original)
            .expect("the same bytes, already here");
        assert_ne!(tile, viewer, "a URL of its own");
        assert_eq!(
            loader
                .get(7, Variant::Animation)
                .as_deref()
                .map(|url| url.starts_with("blob:")),
            Some(true),
            "and the other way round"
        );
        assert_eq!(loader.get(999, Variant::Animation), None);
    }

    /// THE BOUND FOLLOWS THE PACK: an operator may allow more stickers
    /// than the default, and a panel of that whole pack must not evict its
    /// own cells — each eviction revokes a URL a cell may still be drawing
    /// from, and every reopen would fetch again what the last let go.
    #[wasm_bindgen_test::wasm_bindgen_test]
    fn the_sticker_bound_is_at_least_the_whole_pack() {
        assert_eq!(sticker_cap(None, 0), STICKER_CAP);
        assert_eq!(sticker_cap(Some(200), 12), STICKER_CAP, "the default");
        assert_eq!(sticker_cap(Some(500), 0), 500 + STICKER_MARGIN);
        assert_eq!(
            sticker_cap(Some(100), 450),
            450 + STICKER_MARGIN,
            "a pack frozen over a lowered ceiling is still drawn whole"
        );
        assert_eq!(sticker_cap(Some(-3), 0), STICKER_CAP, "nonsense is none");

        let loader = loader();
        let session = loader.live.session();
        loader.live.update(session, |state| {
            state.store.pack.limits = Some(crate::pack::Limits {
                items: 500,
                bytes: 524_288,
            });
        });
        let first = {
            loader.seed(1, Variant::Sticker, blob("x"));
            loader.get(1, Variant::Sticker).expect("held")
        };
        for id in 2..=500 {
            loader.seed(id, Variant::Sticker, blob("x"));
        }
        assert_eq!(
            loader.cache.borrow().entries.len(),
            500,
            "every cell of a 500-sticker panel is held at once"
        );
        assert_eq!(
            loader.get(1, Variant::Sticker),
            Some(first),
            "and the first one's URL was never revoked under it"
        );
        // Still a bound: past the pack and its margin the oldest goes.
        for id in 501..=(500 + STICKER_MARGIN as i64 + 5) {
            loader.seed(id, Variant::Sticker, blob("x"));
        }
        assert_eq!(loader.cache.borrow().entries.len(), 500 + STICKER_MARGIN);
    }

    /// A new session starts with nothing of the last one's.
    #[wasm_bindgen_test::wasm_bindgen_test]
    fn a_new_session_holds_nothing_of_the_last() {
        let loader = loader();
        loader
            .cache
            .borrow_mut()
            .insert((7, Variant::Preview), blob("theirs"));
        assert!(loader.get(7, Variant::Preview).is_some());
        loader.live.end_session();
        assert_eq!(loader.get(7, Variant::Preview), None);
    }

    /// A pending album's viewer outlives the bytes: once the message is
    /// sent they go with its row, and an item not yet drawn is fetched
    /// under the id the server gave it.
    #[wasm_bindgen_test::wasm_bindgen_test]
    async fn a_sent_items_provisional_id_is_fetched_by_its_real_one() {
        let loader = loader();
        let session = loader.live.session();
        loader.live.update(session, |state| {
            state.store.aliases.insert(501, -1);
        });
        let (heard, done) = futures::channel::oneshot::channel::<()>();
        let heard = RefCell::new(Some(heard));
        loader.load(
            -1,
            Variant::Original,
            Callback::from(move |_: Option<String>| {
                if let Some(heard) = heard.borrow_mut().take() {
                    let _ = heard.send(());
                }
            }),
        );
        assert!(
            loader
                .cache
                .borrow()
                .waiting
                .contains_key(&(501, Variant::Original)),
            "fetching 501"
        );
        loader.load(-2, Variant::Original, Callback::noop());
        assert!(
            !loader
                .cache
                .borrow()
                .waiting
                .keys()
                .any(|key| key.0 == -2 || key.0 == 0),
            "nothing on the wire for an id with no server id"
        );
        // The fetch is let finish HERE, wherever it ends: left in flight it
        // lands in whatever fake server the next test has put up, and fails
        // a test that never asked for it.
        let _ =
            futures::future::select(done, gloo_timers::future::TimeoutFuture::new(10_000)).await;
    }

    /// A picture the server said it does not have is settled for the tab:
    /// asked for again it answers at once, and nothing is fetched.
    #[wasm_bindgen_test::wasm_bindgen_test]
    fn a_missing_picture_is_not_asked_for_again() {
        let loader = loader();
        let key = (9, Variant::Avatar(3));
        loader.cache.borrow_mut().missing.insert(key);
        let heard = Rc::new(RefCell::new(Vec::new()));
        let into = heard.clone();
        loader.load(
            9,
            Variant::Avatar(3),
            Callback::from(move |url: Option<String>| into.borrow_mut().push(url)),
        );
        assert_eq!(*heard.borrow(), vec![None], "answered at once");
        assert!(loader.cache.borrow().waiting.is_empty(), "nothing fetched");
        // Another version is another picture, and is asked for.
        loader.load(9, Variant::Avatar(4), Callback::noop());
        assert!(loader
            .cache
            .borrow()
            .waiting
            .contains_key(&(9, Variant::Avatar(4))));
        // A new session forgets what the last one settled.
        loader.clear();
        assert!(loader.cache.borrow().missing.is_empty());
    }
}
