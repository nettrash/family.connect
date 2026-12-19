//! Family Connect's message-text rules, ported from the Apple app so that a
//! message reads the same on iPhone, Mac, Android and the web.
//!
//! Each module is a port of one Swift file, checked against that file's own
//! Swift tests (and, where noted, against the Swift code itself run over
//! generated inputs). They are independent of each other: the web client
//! composes them, and the order it composes them in is the Apple app's.
//!
//! - [`markdown`] — the markdown subset people type, as styled runs (only a
//!   table splits a body), exactly as Apple's Foundation renders it.
//! - [`emoji`] — which messages are "emoji only" and how big they draw, the
//!   quick reaction set, and the "More Reactions…" catalogue.
//! - [`emoji_typing`] — emoji as you type (#101): `:-)` and Telegram's other
//!   emoticons, and `:name:` shortcodes, become emoji the moment they are
//!   typed; a Backspace straight after takes one back.
//! - [`emoji_search`] — localized reaction names, keyword and shortcode ranking,
//!   and recent reaction choices (#116).
//! - [`reactions`] — a message's reactions as chips and as "See Who Reacted".
//! - [`mentions`] — `@Name`: the composer's trigger and suggestions, who a
//!   text names at send, and which tokens an incoming body highlights.
//! - [`assistant`] — `@ai` and `/draw`, by the server's own grammar.
//! - [`assistant_pictures`] — what a composer says before a photograph goes
//!   to the assistant, and the four-photo, 5 MiB, JPEG-or-PNG bounds.
//! - [`attach_menu`] — the paperclip's menu (#78): which items, in which
//!   order and groups, and the label and icon of each — the same menu on
//!   every client.
//! - [`composer`] — the 4,000-character body limit and where a cut may land.
//! - [`call_record`] — how a call record reads.
//! - [`excerpt`] — the server's 120-character quote cut.
//! - [`media`] — attachments: which kind a picked file goes as, its name and
//!   type, the server's magic-number check, and how a bubble lays one out.
//! - [`media_plan`] — what a picked video or sound file becomes before it is
//!   uploaded: kept, or transcoded to the protocol's profile and to exactly
//!   which numbers — the rules every port is held to by the oracle's vectors.
//! - [`animation`] — an animated GIF, WebP or PNG sent as a silent looping
//!   video (#96): which frame shows when on the 30-a-second grid, the size
//!   and the bitrate, held to the oracle's vectors like `media_plan`.
//! - [`animation_source`] — what an animated GIF, WebP or PNG states about
//!   itself (its canvas, each frame's delay), read from its bytes for the
//!   plan; and the test for which message is drawn as an animation.
//! - [`wav`] — a voice note as WAV, for browsers that cannot record MP4.
//! - [`account`] — usernames, passwords, names, invite codes, birthdays, the
//!   family's languages and the owner's member cap, by the server's rules.
//! - [`avatar`] — the initials a profile circle draws with no picture.
//! - [`board`] — the family board: what a note may say, the names its size,
//!   colour, face and kind travel under, where it sits, how its text is
//!   fitted, and what the badge counts.
//! - [`links`] — web links, email addresses and phone numbers in a text run,
//!   and the markdown label/destination precedence. Only http, https,
//!   `mailto:` and `tel:` ever link — in a browser, anything else is a way
//!   to run script.
//! - [`i18n`] — the nine languages, and how a string is found in them: the
//!   KEY is the apps' own English source string, so the modules above say
//!   the same words the phone says. Every other module here reads the
//!   reader's language through it (docs/protocol.md, "A browser is a client
//!   too").
//! - [`notify`] — what a browser's own notification says, and the unread
//!   count in the page's title.
//! - [`pack`] — the family's sticker pack: which bytes are a sticker as they
//!   stand, the 512 × 512 box one is made to fit, who may remove one, and
//!   the order a panel shows them in. (Everywhere else here "sticker" is a
//!   board note; in that module it is the picture sent in a chat.)
//! - [`transcript`] — the text of a recording on request: whether "Show
//!   text" is offered, what each refusal means, and what the device keeps.
//! - [`transcript_sound`] — the sound a device sends for that text when the
//!   server's stored copy will not do (a video, Ogg, an oversized file):
//!   AAC copied where it fits, re-encoded to 64 kbit/s mono where not.
//! - [`sound_mix`] — a video's sound tracks mixed into one for its
//!   transcode (#98, Rule E): summed and clamped, each at its own place in
//!   time, resampled to the highest rate among them.
//! - [`lookups`] — the assistant looking things up (#72): which providers a
//!   client names and how, what the consent screen asks, and where the
//!   server's sources footer starts under an answer.
//! - [`groups`] — groups inside a family (#107): what a chat of each kind
//!   offers (a group is the family chat less calls and "seen"), who in a
//!   group may rename, add, remove, delete and leave, the name's bounds, and
//!   what each refusal is told as.
//! - [`families`] — one account in several families (#88): which family
//!   is shown, which chats are listed in it, when the switcher is drawn,
//!   when "New Family…" and "Join Another Family…" are offered, and what
//!   each new refusal is told as.
//! - [`paid`] — families a server hosts for a subscription (#89): whether
//!   this account may start one here, the banner over a family that will be
//!   deleted, Family Statistics' allowance rows, and what each new refusal is
//!   told as, for a client that cannot sell the subscription.
//! - [`greeting_places`] — the places the owner names for today's weather
//!   in the daily greeting (#72): when the field is offered, and what a name
//!   may be, by the server's own rules.
//! - [`record`] — voice and video messages from the Send button (#79): which
//!   control the composer's trailing slot is, when the video button shows,
//!   what a press, a hold, a slide and a release do to a voice recording, and
//!   a round video's length and size — the rules every port is held to by the
//!   oracle's vectors.
//! - [`saving`] — saving a chat's attachments (#138, #187): what can be
//!   downloaded or shared, what a menu lists for several, and the saved
//!   file's name — the rule and the vectors every client shares.
//! - [`waveform`] — a voice note's waveform (#79): 48 levels the sender
//!   computes from its metered peaks and uploads as 48 hex digits, how they
//!   are parsed, the placeholder for audio without one, and how a bubble
//!   draws them as bars — held to every port by the oracle's vectors.

pub mod account;
pub mod animation;
pub mod animation_source;
pub mod assistant;
pub mod assistant_consent;
pub mod assistant_pictures;
pub mod attach_menu;
pub mod avatar;
pub mod board;
pub mod calendar;
pub mod call_record;
pub mod composer;
pub mod emoji;
pub mod emoji_search;
pub mod emoji_typing;
pub mod excerpt;
pub mod facts;
pub mod families;
pub mod greeting_places;
pub mod groups;
pub mod i18n;
pub mod links;
pub mod lookups;
pub mod markdown;
pub mod media;
pub mod media_plan;
pub mod media_probe;
pub mod mentions;
pub mod mp4;
pub mod mp4_read;
pub mod notify;
pub mod pack;
pub mod paid;
pub mod reactions;
pub mod record;
pub mod saving;
pub mod sound_mix;
pub mod transcode;
pub mod transcript;
pub mod transcript_sound;
pub mod wav;
pub mod waveform;
