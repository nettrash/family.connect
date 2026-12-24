# App Store Connect — Family Connect

Every text the App Store listing needs, written against the shipped feature set — 1.4 since
2026-12-22 — and checked
line by line against the code. Fill every `[PLACEHOLDER]` before submission — they mark the demo
accounts and support address, which live on the server and not in this repository.

**1.4 goes out on three platforms: iPhone, iPad and Mac.** iPhone and iPad share this listing
and one binary — the iPad screenshots ARE uploaded (the earlier decision to hold iPad was
reversed, see the checklist) — and the Mac ships from the same target and bundle id with its own
copy, screenshots and review notes in the macOS section at the end. Nothing in the iOS listing
copy or the iOS review notes is written to be true of the Mac, and the Mac's own notes carry the
`com.apple.security.network.server` explanation the 2026-09-04 automated query asked for.

Character limits are stated in each heading and were measured, not estimated — by
`ios/docs/count-appstore.py`, which measures every field TWICE: as written, and with each
`[PLACEHOLDER]` at the length its real value has. **The second number is the one App Store
Connect counts.** Both review-notes blocks were written to within a dozen characters of the limit
and both went OVER once filled (4,004 and 4,027), because `[AI_PROCESSOR]` alone is 27 characters
longer than its placeholder; what falls off the end of notes App Store Connect truncates without
saying so is the AI-consent paragraph and the privacy-policy URL — the two things guideline
5.1.1(i) asks for. They are trimmed to fit filled, and the script guards them.

## Subtitle (29/30 chars)

Private chat, your own server

*The subtitle sits under the name on the product page and is indexed for search, and App Store
Connect will not save more than 30 characters. This one is deliberately name-independent — it
repeats neither "Family" nor "Connect" — so it stands whichever way the naming decision in the
checklist lands, and it spends all 29 characters on the single claim no other messenger's
subtitle can make: the server is yours.*

*Two alternates, checked against the same rules. "Chat on a server you choose" (27) is the
strictest reading of the truth, since most customers will start on our server and never leave
it; "One family, one server, no ads" (30) leads with containment instead and picks up the
no-advertising point the Description makes. Any of the three can ship.*

*What must never appear here: "secure", "encrypted", "end-to-end", "safe" — messages are stored
readable on the server and the Description says so in as many words, so a subtitle implying
otherwise contradicts the listing it sits above and is the kind of claim a reviewer checks. Nor
"free", a price, an emoji, a superlative, or another app's name.*

*One consequence for the field below: the App Store indexes the name, the subtitle and the
keyword field as a single bag of terms, and repeating a term buys nothing. Filing this subtitle
puts "private", "chat" and "server" in twice, so drop those three from Keywords when it is
entered — the list becomes `messenger,self-hosted,calls,video,voice,photos,relatives,grandparents,group`
at 75 characters, and the 25 freed are better spent on terms the listing carries nowhere else
(album, poll, location, notes, open source). The same applies to the macOS list.*

## Promotional Text (168/170 chars)

A private messenger for one family. Messages, photos, voice notes and calls. Start on our server, move to your own whenever you like. No ads, no analytics, no tracking.

## What's New in 1.4 (2026/4000 chars)

YOUR FAMILY'S OWN ASSISTANT. Where your server offers it, the family's owner can now give the assistant instructions — its tone, what it is for, what it should not do — in Settings, under Manage Family, and every member can read them. The family can also keep facts for it to know. They are off until the owner turns on Use the family's facts, and the owner chooses who may add them. Family Facts lists each one with who added it and when; add one there, or with Add to Family Facts on a message of your own. Whoever added a fact, or the owner, can remove it.

SAVE ANY ATTACHMENT. Every photo, video, recording and file can now be saved, from the viewer or the message's menu: Save to Photos for a photo or a video, Save to Files for anything. A file keeps its name, and anything else is named by its kind and when it was sent.

REACTIONS. Choosing a reaction now has a search, by the emoji's names in every language the app speaks. The quick row adds the emoji you used last and up to three you use most, counted on your device.

SHORTCUTS. The Shortcuts app now has Send a Message and Send an Attachment, to a member or the family chat, so a shortcut can send on a schedule. A send that fails shows in the chat with Retry.

COPY IMAGE. In the photo viewer, Copy Image copies a received photo without downloading it again.

WHEN A CALL DROPS. A voice call that drops, rather than one somebody ends, now plays three short falling notes once, so you hear that the call is gone even when you are not looking at the screen.

SCREENS THAT SAY WHAT HAPPENED. A refused edit, block, report, vote or reaction now says why, in your language, and keeps what you typed. A board note that fails to save keeps its text, a reply in a thread that fails can be retried, and a chat or a board that could not be read says so, with Retry, instead of looking empty. With VoiceOver, a message's menu can now be reached. On iPad, a right-click with a trackpad opens a message's menu, and a message you long-press stays bright while the rest dims.

*Per-platform in App Store Connect, so the Mac has its own further down. Written on 2026-12-22
against what the `ios/` tree gained since the v1.3 tag, with #262 folded in — #166 the family's own
assistant (`AssistantInstructionsSection`, the "Facts for the assistant" section of
`FamilyAssistantSettings`, `FamilyFactsView`; Add to Family Facts on one's own messages only since
#262), #182 `AttachmentViewer`'s Save menu and the message menu's Save to Photos / Save to Files,
#120/#121 the reaction search and #135 the quick row, `Core/Shortcuts/MessageIntents.swift`,
#139/#140 Copy Image, #232 the dropped-call cue (`CallInterruptionCue`), and the #137 rounds (#211,
#221, #238, #252, and the iPad right-click and the long-press scrim from #256). The assistant is
named for the first time, as "where your server offers it", because instructions and facts are what
1.4 is about; the consent and what goes where stay in the review notes and the privacy policy. The
cue joined on 2026-12-24; the review notes, 17 characters from full, leave it out, as a reviewer
cannot make a call fail. Assumes 1.3 is what the App Store carries; if it never went out, paste the
1.3 text below this one as well.*

## What's New in 1.3 (2295/4000 chars)

*History: the 1.3 field, superseded by 1.4 above and kept as written — paste it only where the 1.4 note says to.*

GROUPS. Start a chat for part of your family: New Chat, then New Group, give it a name and choose who is in it. Only its members see it, and it does what the family chat does — photos, polls, threads, stickers, voice and video messages. Whoever started it can rename it, add or remove people, or delete it; anyone can leave.

SEVERAL FAMILIES. One account can now belong to more than one family — your parents' and your own, say. Start a family of your own or join another with its invite code from Settings, and switch between them with the family's name at the top of your chats. An owner can invite members of their other families, who accept or decline.

FAMILY HOSTING. On our server, starting a new family now takes its owner's Family Hosting subscription, monthly or yearly. Families already here stay free, members never pay, and a family on your own server needs none.

FORMULAS, DIAGRAMS AND GRAPHS. Write maths between $ signs, or put a diagram or a graph in a code block tagged math, mermaid, dot or plot, and it is drawn right in the message, for everyone.

EMOJI AS YOU TYPE. :) becomes 😊 and :fire: becomes 🔥 as you type; Backspace straight after puts back what you typed.

ANIMATIONS. A GIF or animated WebP you send plays in the chat as a short silent loop, and animated stickers now move in the sticker panel and the family's pack too. With Reduce Motion on, they hold still.

MORE ROOM TO TYPE. The sticker button now sits inside the message box, so fewer buttons stand before it. On iPad a conversation uses more of the screen, and with a keyboard attached, Return sends.

CALLS IN RECENTS. A call from a member you have linked to a contact is listed under that contact in Recents, not under Unknown Callers — and, like a phone call from them, follows that contact's settings, such as Focus.

VIDEOS WITH SOUND. A video plays its sound with the phone set to silent, as in other video apps, and a video you send keeps its sound when it is made smaller.

QUICKER. A chat with many new messages opens faster, and animated stickers scroll smoothly.

STORED ENCRYPTED. On our server, what your family sends is now stored encrypted, so a backup or a copy of its disk opens nothing without the server's key. It is still not end-to-end encryption: the server can read what it stores.

*Per-platform in App Store Connect, so the Mac has its own further down. Written on 2026-11-04
against what the `ios/` tree gained since the v1.2 tag — #107 groups (`NewChatView` → New Group,
`GroupViews`), #88 several families (`FamilySwitcher`, the Family section's New Family… / Join
Another Family…), #89 Family Hosting, #97 rich blocks, #101 `EmojiTyping` (`:)` is U+1F60A), #96
animations, #106 the message row and the iPad's wide column, #92 `CallKitController` naming a
linked member's call by the contact's handle, #98 `AttachmentViewer` taking the playback session,
the October performance pass — and #59, which is the SERVER's: true of fc.nettrash.me since its
1.3 deploy on 2026-11-04. Left out as before, because it exists only where an operator configures
it: the assistant, and with it everything 1.3 gave it — `@ai` in groups, "Show text" in direct
chats and groups, the monthly allowance of a paid family. Assumes 1.2 is what the App Store
carries; if it never went out, paste the 1.2 text below this one as well.*

## What's New in 1.2 (1883/4000 chars)

*History: the 1.2 field, superseded by 1.3 above and kept as written — paste it only where the 1.3 note says to.*

VOICE AND VIDEO MESSAGES. With nothing typed, the Send button is a microphone: tap it to record a voice message hands-free, stop to listen back, then send or delete it. Voice messages show their waveform, play at 1×, 1.5× or 2×, and mark the ones you have not heard yet. Video messages are short round videos recorded in the app — tap the video button in an empty message box — and play right in the chat. Nothing recorded is lost to a call or an interruption: it waits for you as "not sent".

FAMILY STICKERS. Your family now has a sticker pack of its own. Anyone in the family can add a picture to it from Photos or Files, and the sticker button in every chat sends one with a single tap. Stickers are drawn without a bubble, and animated ones move. Find the pack in Settings, under Manage Family (Family Members if you are not the owner); whoever added a sticker, or the family owner, can remove it.

A TIDIER PAPERCLIP. The attachment menu now lists the same things in the same order as on every other Family Connect app, top to bottom in three groups: Photo or Video, Camera, File and Paste; recording a voice or video message; Location and Poll. An animated GIF from your library now arrives animated.

NOTIFICATIONS IN YOUR LANGUAGE. Notifications that arrive while the app is closed are now written in the language you use the app in.

SMALLER VIDEOS. A video you send is brought down to 720p at 30 frames a second before it goes up, so it uploads sooner and is quicker for everyone to download. HDR video is converted to standard range. A video is never made larger than it was, and if one cannot be prepared, the original goes instead. Preparing can now be cancelled from the message box.

SOUND FILES THAT PLAY. AIFF and FLAC files now arrive as audio that plays in the chat rather than as a file, and WAV files and high-bitrate MP3s are made smaller before they are sent.

*Per-platform in App Store Connect, so the Mac has its own further down. Rewritten on 2026-10-08
for everything the `ios/` tree gained since the v1.1 tag — issues #58, #74, #79, #82 and #78 (written first on
2026-10-02 for #58 and #74 alone)
— the sticker panel, pack screen and viewer (`StickerPanel`, `StickerPackView`, `StickerViewer`,
reached from `FamilyManageView`), media preparation (`MediaPrep`, `MediaTranscoder`, the Cancel in
`ConversationView`) — and the CHANGELOG v1.2.0 entry comes from the same reading. Stickers depend
on the SERVER'S VERSION rather than its configuration: the button and the pack screen appear only
when `GET /families/mine` carries the pack limits, so fc.nettrash.me must run the 1.2 server
before this is filed, or the first paragraph describes a button the reviewer never sees.*

*The assistant is left out again, for the reason the 1.1 note gives — it exists only where a
server's operator configures it — and that takes all of its 1.2 work with it: the provider-refused
sentence, the `/draw` hint and the consent now asked before an event backdrop. Also left out:
Ogg (Apple cannot decode it, so it still goes as a file), CAF (too obscure to name) and the voice
note's explicit 64 kbit/s, which nobody hears. Nothing in this repository shows 1.1 was ever filed
for iOS — 1.0 (119) is the last build this file records as reviewed — so if 1.1 never went out,
paste the 1.1 text below this one: the two together are 1791 characters.*

## What's New in 1.1 (840/4000 chars)

*History: the 1.1 field, superseded by 1.2 above and kept as written — paste it only where the 1.2 note says to.*

THREADS. A reply chain opens on a screen of its own, so a side conversation stops burying the family chat.

MENTIONS. Type @ and pick a member: their name lands in the message, and they are told whether or not they had the chat open.

THE BOARD, PROPERLY. Pin photos as notes. Add an event, see who is going, and put it in your calendar. Keep a task list the whole family ticks off. And scroll the board once it fills up.

OPEN POLLS, IN ONE PLACE. Every poll still waiting for an answer, without hunting back through the chat for it.

UPLOADS THAT FINISH THEMSELVES. A photo or a long video keeps uploading after you leave the screen, and carries on while the app is in the background.

UNREAD COUNTS THAT AGREE. What you have read on one device is read on the others.

FIXES. A photo on the board is no longer cut off at the wrong height.

*Per-platform in App Store Connect, so the Mac has its own further down. Written against what
the `ios/` tree actually gained since the v1.0 tag — threads (`ThreadView`), member mentions
(`MemberMentions`), the board's photo notes, events and task lists, the open-polls screen
(`OpenPollsView`), background uploads (`BackgroundUploads`) — and NOT against CHANGELOG, which
held only the v1.0.0 entry when this was written; the v1.1.0 entry added on 2026-09-16 comes from the
same reading of the tree, so the two agree by construction rather than by copying. The assistant's daily greeting is deliberately absent, for
the reason the Description leaves the assistant out altogether: whether it is configured on the
live server is not known in this repository, and naming a feature the customer cannot see is
worse than never mentioning it.*

## Description (3996/4000 chars)

Family Connect is a private messenger for one family and nobody else — no feed, no discovery, no directory of users. The only people who can reach you are the ones your family's owner let in.

It works out of the box: install, pick a username — no email, no phone number — then start your family and become its owner, or join one free with an invite code. The owner decides whether that code admits people instantly, needs approval, or admits nobody, and can rotate it, cap the membership, or remove someone.

What makes Family Connect different is where your messages live. No vendor cloud: every installation talks to one Family Connect server. Out of the box that is our default server — and on it, we hold your family's messages and files. But the server software is free and open source (MIT, Rust), and "Change server" on the sign-in screen points the app at any other. Put it on your own hardware and your conversations exist in exactly two places: your server and your family's devices.

On our server, a new family needs its owner's Family Hosting subscription, monthly or yearly, renewing until cancelled in your App Store account. Members never pay, and your own server needs none. Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/

Day to day it works like any modern messenger:

- One shared chat for the whole family, groups for part of it, and a one-to-one chat with any member
- One account in several families — your parents' and your own
- Photos, videos, voice notes and files — up to ten on a message, one album you swipe and zoom; uploads carry on in the background
- Take a photo or video without leaving the chat, or send one in from another app
- Your location sent once, drawn on a map, only when you choose — never continuously, never in the background
- Polls in the family chat, with every open one a tap away; a board anyone can move of notes, photos, events with who is going, and task lists
- Replies, threads, @mentions, editing, reactions from hundreds of emoji, and formulas, diagrams and graphs drawn in the message
- One-to-one voice and video calls that ring on the lock screen and land in the Phone app's Recents; link a member to a contact and call from their card — that link never leaves your device
- Typing indicators, one-to-one read receipts, and unread counts that agree on every device
- Notifications while the app is closed — and none for the chat you are reading
- History kept on the device, readable with no signal
- Report a message or a member to your family's owner, who can remove them — a report about the owner goes to whoever runs the server
- Block anyone: their messages fold behind a row you can tap, their chat leaves your list, their calls never ring you
- Eight languages, Serbian in both alphabets

No ads, analytics, tracking or crash reporting. Third-party code is open source only: WebRTC for calls, and KaTeX, Mermaid and Graphviz for formulas and diagrams.

And the honest limits. This is not end-to-end encryption, and we will not imply it is: messages and attachments travel encrypted to the server your family chose — plain http only for a server on your own network — and whoever runs it can read them. Calls are different: picture and sound go straight between the two devices wherever the network allows; where it does not, the call connects only if your server's operator runs a relay, which forwards it encrypted and cannot read it. Some things reach past your server: the map under a shared location and link previews, both switchable in Settings; a public STUN server, asked for your address when you place a call; and Apple's push service, which carries the message text into a notification unless your server's operator turns that off. There is no message search yet, and how long old messages are kept is the server operator's setting.

If you want your family's conversations off big-tech servers — and, when you are ready, on hardware you own — this is what Family Connect is for.

*1.4, 2026-12-22: one sentence changed. "Its one piece of third-party code, Google's open-source
WebRTC library (BSD), carries calls and nothing else" had been untrue since 1.3, which bundles
KaTeX (with mhchem), Mermaid and Viz.js in `ios/FamilyConnect/Rich/` to draw formulas and
diagrams offline; the sentence now names them. The assistant stays out of the Description: only a
server's operator can turn it on.*

*1.3, 2026-11-04: groups, several families and the formulas, diagrams and graphs went into the
list, paid for in wording only — "There is no vendor cloud" became "No vendor cloud", "the default
server we operate" became "our default server", and the album and reply lines lost their asides.
No guideline answer was touched.*

## Keywords (95/100 chars)

chat,messenger,private,self-hosted,server,calls,video,voice,photos,relatives,grandparents,group

*("family" and "connect" are left out on purpose — the app name is meant to carry them. Confirm the App Store Connect name first: the icon and the app itself are called "Family", and if the store listing is named that too, "connect" is indexed nowhere and should take "group"'s place here; the five free characters are held for exactly that. "kids" is dropped deliberately — a keyword implying a child audience invites a Guideline 1.3 and age-rating question this app cannot answer.)*

## In-App Subscription — Family Hosting

*Monetization → Subscriptions. Paid families (#89) sell one thing: an auto-renewable subscription
in one group, bought only in this app — iPhone, iPad and Mac, one purchase
(`docs/paid-families-2026-10-30.md`, D1). The rest of the console work — the Paid Applications
Agreement, Family Sharing OFF, the grace period, the notification URL, App Privacy, and WHEN the
server's switch goes on — is `docs/operations.md` §9; this section is only the words. App Store
Connect allows a display name of 2 to 30 characters and a description of at most 45. The counts
in brackets were measured in characters, not bytes; `count-appstore.py` skips tables, so measure
again by hand after changing one.*

| Product ID | Reference name | Duration | Level |
| --- | --- | --- | --- |
| `me.nettrash.FamilyConnect.family.yearly` | Family hosting (yearly) | 1 year | 1 |
| `me.nettrash.FamilyConnect.family.monthly` | Family hosting (monthly) | 1 month | 2 |

The group: reference name `Family hosting` (seen only in App Store Connect), and App Name Display
Options → **Use App Name**, so Manage Subscriptions shows the app's name above the group's.

| Language | Group display name | Monthly display name | Yearly display name | Description (both products) |
| --- | --- | --- | --- | --- |
| English (U.S.) — primary | Family Hosting (14) | Family Hosting, Monthly (23) | Family Hosting, Yearly (22) | Hosts your family's chat on our server. (39) |
| German | Familien-Hosting (16) | Familien-Hosting, monatlich (27) | Familien-Hosting, jährlich (26) | Hostet den Familienchat auf unserem Server. (43) |
| Spanish (Spain), Spanish (Mexico) | Alojamiento familiar (20) | Alojamiento familiar, mensual (29) | Alojamiento familiar, anual (27) | Aloja el chat familiar en nuestro servidor. (43) |
| French, French (Canada) | Hébergement familial (20) | Hébergement familial, mensuel (29) | Hébergement familial, annuel (28) | Héberge le chat familial sur notre serveur. (43) |
| Japanese | ファミリーホスティング (11) | ファミリーホスティング（月額） (15) | ファミリーホスティング（年額） (15) | ファミリーのチャットを当社サーバーでホスト。 (22) |
| Russian | Хостинг семьи (13) | Хостинг семьи на месяц (22) | Хостинг семьи на год (20) | Семейный чат на нашем сервере. (30) |
| Chinese (Simplified) | 家庭托管 (4) | 家庭托管（月度） (8) | 家庭托管（年度） (8) | 在我们的服务器上托管家庭聊天。 (15) |

*Why the words are these. The in-app screen is Apple's `SubscriptionStoreView` under the app's
own heading, "Host Your Family", and lists the products by these display names; the translations
follow that heading and its sentence in `Localizable.xcstrings`, informal "du" in German included.
No limit appears — 25 members, 10 GiB, the assistant allowance — because each is a server setting
and the screen already shows the live values from `paid_family_limits`; a number typed here goes
stale the first time an operator changes one. No price or period either: Apple's sheet shows both.
That includes the word FREE in any language: App Review rejected 1.3 (178) for the Mac on
2026-11-16 (guideline 2.3.2, submission b8dc6960) because the old description, "Hosts your
family. Members join for free.", counts as a price reference in a promoted purchase's metadata.
That members never pay belongs in the app's Description and the review notes, not here. And never
"family plan" or "share with your family": it reads as Family Sharing, which is off for these
products and cannot be turned off again once on.*

*App Store Connect has no Serbian, so `sr` and `sr-Latn` devices, like any language without a row
here, see the primary language. Each product also needs a review screenshot of that screen, from a
TestFlight or development build against a server with the switch on. `ios/FamilyConnect.storekit`
carries the English row, so a local test purchase reads the same; it pins its own `_locale` to
`en_US`, which is why the other languages are not copied into it.*

### Review Information, both subscriptions

*App Store Connect → the subscription → Review Information. The SCREENSHOT is one file for both:
`ios/docs/subscription/review-screenshot.png`, 1320x2868, the subscription screen as App Review
reaches it, shot by `StoreScreenshotUITests.testCaptureSubscriptionReviewScreenshot` against the
store fixture (see that test for the run). The products in it are App Store Connect's own — a
test run attaches no StoreKit configuration, so the simulator loads them from the sandbox — which
is how the first 2026-11-04 shot caught the YEARLY product's English display name reading
"Family Hosting, Monthly". Fixed in App Store Connect the same evening; the shot in the repo was
taken after, and shows Monthly at $10.00/month and Yearly at $100.00/year. Re-shoot it after any
change to a name, a description or a price. The REVIEW NOTES below are one per product, pasted
into each.*

#### Subscription Review Notes — Monthly

FAMILY HOSTING, MONTHLY (me.nettrash.FamilyConnect.family.monthly). Keeps a family on our server, fc.nettrash.me, for as long as its owner's subscription lasts, billed monthly. One subscription covers every family its owner owns. Members never pay, and every family that existed before subscriptions did stays free — the review family in the version's notes included.

WHERE TO BUY IT. Sign in as the expired-subscription account in the version's review notes: Renew, on the banner above the chat list or in Settings, opens the subscription screen with both plans. A NEW family needs one too: Log Out → Register (any username and password, no email) → "Create a family" → type a name → Create Family. Buy either plan in Sandbox; the family is renewed, or created, as soon as the server has checked Apple's signature on the purchase.

AFTERWARDS. Settings shows the subscription, with Manage Subscription (Apple's own management). Restore Purchases is on the subscription screen. If the subscription ends, every member is told, and the family is deleted 14 days later unless its owner renews; Delete Account warns about a live subscription.

ONE PURCHASE, THREE PLATFORMS. The same app sells it on iPhone, iPad and Mac.

#### Subscription Review Notes — Yearly

FAMILY HOSTING, YEARLY (me.nettrash.FamilyConnect.family.yearly). Keeps a family on our server, fc.nettrash.me, for as long as its owner's subscription lasts, billed yearly. One subscription covers every family its owner owns. Members never pay, and every family that existed before subscriptions did stays free — the review family in the version's notes included.

WHERE TO BUY IT. Sign in as the expired-subscription account in the version's review notes: Renew, on the banner above the chat list or in Settings, opens the subscription screen with both plans. A NEW family needs one too: Log Out → Register (any username and password, no email) → "Create a family" → type a name → Create Family. Buy either plan in Sandbox; the family is renewed, or created, as soon as the server has checked Apple's signature on the purchase.

AFTERWARDS. Settings shows the subscription, with Manage Subscription (Apple's own management). Restore Purchases is on the subscription screen. If the subscription ends, every member is told, and the family is deleted 14 days later unless its owner renews; Delete Account warns about a live subscription.

ONE PURCHASE, THREE PLATFORMS. The same app sells it on iPhone, iPad and Mac.

*Both checked against the code on 2026-11-04: the path is `FamilyGateView` → `CreateFamilyView`,
whose Create Family presents `SubscriptionSheet` when `needsSubscriptionToCreate`; the family is
made after `PUT /me/subscription` (`SubscriptionScreen.complete`); the Settings rows are
`SubscriptionSettingsSection`; "14 days" is `[subscriptions] unpaid_days` at its default — change
it here if fc.nettrash.me's config does.*

*THE EXPIRED-SUBSCRIPTION ACCOUNT, `[EXPIRED_USER]` (asked for by App Review on 2026-11-06,
guideline 2.1, submission 366fe018). Its family must be PAID and uncovered, which is what the
reviewer renews: `families list` shows it as `paid … (subscription ended <date>) — DELETED ON
<date>`. The deadline is real: the hourly sweep deletes the family 14 days after it noticed, and
the familyless account goes 7 days after that. Park it between reviews with `families plan <id>
free` (the next sweep clears the deadline); before a submission, `families plan <id> paid` re-arms
it with a fresh 14 days at the next sweep, provided no subscription covers the account. A
reviewer's Sandbox purchase does cover it, until that Sandbox subscription stops renewing. Never
sign in as it on a device whose Apple ID holds a live Family Hosting subscription: the app hands
the newest entitlement to the server at every launch.*

### App Store Promotion images

*`ios/docs/subscription/promo-monthly.png` and `promo-yearly.png`, 1024x1024, RGB with no alpha,
drawn by `ios/scripts/make-subscription-images.py` (re-run it after a change; it needs Pillow):
the icon's blue, a house holding the icon's family, and a calendar of one month or twelve — no
words, no price, since App Store Connect shows the name and price beside the image in the
customer's language. ONE CAUTION: the image is what lets a subscription be promoted on the
product page, and a purchase started THERE opens the app with a purchase intent, which this app
does not handle (there is no `PurchaseIntent` listener). Upload the images if you like, but keep
both subscriptions out of the product page's promoted purchases until the app handles one — a
promoted purchase that does nothing is a guideline 2.1 rejection waiting to happen.*

## Notes for App Review (paste verbatim — 3954 as written, 3983 with the placeholders filled / 4000)

DEMO SERVER: https://fc.nettrash.me — compiled in, online throughout.

DEMO ACCOUNTS.
- Owner: [DEMO_USER] / [DEMO_PASS]. Owns the reviewer family; history seeded: photos, video, voice note, open poll, location, board notes, a thread, a 1:1 chat.
- Second: [DEMO_USER_2] / [DEMO_PASS_2], same family — on a second device for typing, read receipts and a call.
- Expired subscription: [EXPIRED_USER] / [EXPIRED_PASS]. Its family's subscription has ended.
- Invite code [INVITE_CODE]. Support [SUPPORT_EMAIL].

NEW IN 1.4. Settings → Family → Manage Family: the assistant's instructions and facts. A photo's viewer or menu: Save to Photos or Files.

SUBSCRIPTION (3.1.2). As [EXPIRED_USER], Renew (banner above the chats, or Settings) opens the purchase screen; buy either plan in Sandbox.

WHAT IT IS. A client for an open-source (MIT, Rust) chat server, named Family on the device; "Change server…" is for a self-hosted one.

CONTACT IS CONTAINED (guideline 1.2). No public feed, discovery, directory or user search. Registration is open (username, name, password; no email or phone), but an account in no family can start nothing: one-to-one chats, reports, blocks and calls are refused server-side unless both share a family. The only ways in are creating a family or an 8-character invite code; a new family defaults to "Need approval", so the owner admits each member, may rotate the code, cap it, close joining or remove anyone.

REPORT AND BLOCK. Long-press a message → "Safety" → "Report…" or "Block", or "Safety" on a member's row in Manage Family. Four fixed reasons. The moderator is the family owner: reports arrive in Manage Family → Reports, and push them. A report naming the owner is never listed to them: the Report sheet shows [SUPPORT_EMAIL], which we monitor.

DELETE ACCOUNT (5.1.1(v)). Settings → last section, beside Log Out. It asks for the password and a confirmation, then runs at once, irreversibly, erasing the username, display name, password, avatar, birthday and every token. It also flags a live subscription. One-to-one chats go for both people; family-chat messages, notes and reactions stay as "Deleted account". Ownership passes to the longest-standing member.

NOT END-TO-END ENCRYPTED, and the app does not claim to be. Message text, photos, files and locations are readable by the chosen server's operator — on the default server, the developer. Call media (DTLS-SRTP) is peer to peer, or relayed by our server still encrypted.

AI ASSISTANT — CONSENT (5.1.1(i), 5.1.2(i)). The optional assistant is the only feature sending anything to third parties: [AI_PROCESSOR], and the lookup services its screen names (web search, Open-Meteo, Wikipedia). Before a member's first message reaches it, that screen names each recipient and all that travels — the message; in the family chat or a group only an @ai message, with the last 30 days / 200 messages (others' words, names, times) while history is on; a photo only when attached and allowed; a recording's sound only when its text is asked for (another member's only with the owner's switch and their consent); to lookups only the short query the assistant writes, after a second agreement. Every question also carries the owner's instructions. The screen now adds: "While the family owner has Use the family's facts turned on, the facts your family saved are also sent to [AI_PROCESSOR], and the ones closest to your question go with it." Off by default; each fact is embedded there once, each question too, and the 5 closest go with it. Nothing is sent until "I Agree", the server refuses (403) until then, and Settings → Assistant withdraws it, for the facts they added too. [DEMO_USER] has NOT agreed, so the screen appears on its first message; [DEMO_USER_2] has. Policy: nettrash.me/appstore/familyconnect/privacy.html

LOCAL NETWORK PROMPT. On one Wi-Fi, iOS asks for Local Network access as a call connects; please allow it. Please test calls on two real devices.

*DONE 2026-12-22 for 1.4 — NEW IN 1.3 became NEW IN 1.4, and the AI paragraph now says what 1.4
sends: the owner's instructions with every question and, with the facts switch on, the facts —
quoting the consent screen's line (#262) verbatim. Paid for in 1.3-only text and wording, never a
guideline answer: SUBSCRIPTION lost "the banner goes" and the new-family sentence; WHAT IT IS lost
the store-record sentence ("online throughout" moved to DEMO SERVER); CONTACT IS CONTAINED, REPORT
AND BLOCK and DELETE ACCOUNT took the Mac block's shorter wording; LOCAL NETWORK PROMPT lost its
reason, which the walkthrough keeps. `[AI_PROCESSOR]` now appears TWICE, so every character the
real value has beyond the counter's 41-character stand-in costs two: re-run the counter with it.*

*Before 1.1 is filed, rebuild the DEMO ACCOUNTS block above from master's copy. The 2.1(a)
rejection of 1.0 build 121 (2026-09-21) was caused by demo DATA, not by a build: the member
account had blocked the owner, which hides that pair's one-to-one chat from the blocker — and
calls, read receipts and typing indicators live only there — while the family held test junk
instead of the content these notes promised. master's block now says what each account is FOR,
which one meets the consent screen, and that the one-to-one chat is where calls are placed.
`server/scripts/seed-review-family.py` is what puts a live family into that state.*

*DONE 2026-10-08 for 1.2 — the review server HAS `[ai.lookups]` configured, so the AI ASSISTANT
paragraph above (and the macOS one) now names the lookup services and what they receive, and the
recording a Show text request sends to the processor (#62); NEW IN 1.1 became NEW IN 1.2, paid for
by trimming wording elsewhere in both fields. Still open: re-check the App Privacy answers for the
added recipient.*

*The original note: before a build with assistant lookups (#72, 1.2) is filed, the AI ASSISTANT paragraph above stops
being true as written wherever the review server has `[ai.lookups]` configured: "the only feature
sending anything to a third party: [AI_PROCESSOR]" must then also name the lookup providers
(`assistant.lookups` on `GET /families/mine` — Brave Search or SearXNG, Open-Meteo, Wikipedia),
what they receive (only the short query or place name the assistant wrote, 200 characters by
default, never the conversation, a name, a photo or a location), and the three locks (the
operator's config, the owner's `ai_lookups` switch, the member's second consent on the same
screen). The paragraph is at 3977 of 4000 characters, so that sentence has to be paid for
elsewhere in the field; the macOS paragraph below needs the same change. Re-check the App Privacy
answers at the same time: a lookup adds a recipient (docs/information-streams-2026-10-03.md,
"Phases").*

## Reviewer walkthrough (supporting detail — not pasted into App Store Connect)

These notes are for the reviewer's own use and for the developer's records. Do not paste this
part into App Store Connect; the field above is the whole submission.

### Registration, and what "open registration" does and does not mean

"Register" takes a username, a display name and a password — no invite, no email address, no
phone number — so a reviewer can create a fresh account instead of using ours. Open registration
means anyone may create an *empty account of their own*. It does not open contact: a brand-new
account is in no family, and the server has no directory, no search and no family discovery, so
there is nobody for it to reach. Leaving a family, or being removed from one, also drops that member from their one-to-one chats
on the server, so they can no longer send or call there. One narrow residue we would rather state
than have found: a member who stayed can still ring a peer who left, and that peer can answer,
because answering is keyed to the ringing call rather than to membership. Everything *new* — a
first one-to-one chat, a report, a block — still requires a shared family.

### Step by step

1. **Launch.** The app is already pointed at the default server, so the sign-in screen appears
   immediately. Sign in as `[DEMO_USER]`, or register and join the reviewer family with
   `[INVITE_CODE]`. A new account can equally create its own family and own it.
2. **Notifications prompt.** The standard alert/sound/badge request is not shown at launch or on
   the sign-in screen. It appears once, at the end of the first successful sync — signed in and
   in a family, so it has context. A refusal is remembered and never re-asked.
3. **The chat list.** The family chat is pinned first, one-to-one chats follow. The toolbar has
   exactly three buttons: New Chat, Settings (gear, top left) and Board. Owner tools are not on
   this toolbar — they live at **Settings → Family → Manage Family** (the same row reads "Family
   Members" for a non-owner, who sees only the roster). Manage Family holds join requests, the
   invite code (shown as selectable text, with **Rotate Code** — there is no copy button; the
   Family section of Settings shows the code too and adds **Share Invite**), the join policy, the
   member cap, per-member birthday, password reset, remove from family, and the Reports inbox.
4. **Photos and video.** Composer attach menu → "Photo or Video". This opens the system photo
   picker and raises **no** permission prompt by design: the picker runs out of process and hands
   over only what you select, so the app declares no photo-library *read* permission at all.
   "Camera" in the same menu opens in-chat capture and raises the camera prompt, verbatim:
   *"Video calls show you to your family while you are in one, and taking a photo or video in a
   chat sends it there, and nowhere else. Family never opens the camera outside a call or a
   capture you start."* (The Camera item is hidden on a device with no camera, including the
   Simulator.) Up to ten attachments per message, 100 MB each; several photos draw as one stacked
   album card. Tapping it opens a full-screen viewer — swipe between items, pinch to zoom. Video
   is streamed rather than downloaded, so a long clip starts almost at once. Since 1.4 the viewer
   has a Save button of its own, and a message's menu the same two items: **Save to Photos** (a
   photo or a video) and **Save to Files** (any attachment with a file). Save to Photos asks for
   *add-only* photo-library access (`PHPhotoLibrary.requestAuthorization(for: .addOnly)`), which
   raises the prompt: *"Saving a photo or video from a chat puts it in your library. Family never
   reads your library — the picker hands over only what you choose."* Save to Files opens the
   system's folder picker. The viewer's Share button hands off to the system share sheet, and
   **Copy Image** copies a received photo from what the app already has.
5. **Voice message.** Attach menu → "Record Voice Message". First use raises the microphone prompt:
   *"Voice calls and voice messages use the microphone, and a video you shoot in a chat records
   sound with it. Family never listens outside a call, a recording or the camera."* A strip in the
   composer shows elapsed time with Cancel and Stop; the sent note plays and scrubs inside the
   bubble.
6. **Poll.** Attach menu → the poll item, **in the family chat only**. The server refuses a poll
   in a one-to-one chat on purpose (`invalid_poll`), so its absence there is not a bug. Two to ten
   options, fixed once sent; anyone may vote and retract; the author may close it once, one way.
7. **Location.** Attach menu → "Location" raises the when-in-use prompt: *"Sharing your location
   sends where you are to your family, once, when you choose to. Family never follows you and
   never sends your location on its own."* The app takes a single fix (20 s timeout) and stops —
   there is no live, continuous or background location anywhere in the app, and no Always
   authorisation is declared. The result draws as a map pin; map previews can be switched off in
   Settings, after which the bubble shows pin and label and hands off to the Maps app.
8. **Share Extension.** From Photos or Files, tap Share and choose Family. It accepts up to ten
   images, movies or arbitrary files, stages them in the app group and opens the app, which asks
   which chat they belong in and puts them in that chat's composer. Nothing is sent until you
   press Send. The extension requests no permissions of its own.
9. **Two devices.** Sign the second account in on a second device. Typing indicators appear in
   both kinds of chat. Read receipts — clock, single tick, tinted double tick — are drawn **only
   in one-to-one chats, never in the family chat**; that is deliberate, so please do not test
   receipts there. A chat is marked read conservatively: only when it is open, its newest message
   is on screen, and the app is frontmost.
10. **A call, on two real devices.** Please do not test calls in the Simulator: it has no APNs, so
    a backgrounded callee is never woken to ring, and no camera, so video is unavailable. Open the
    one-to-one chat between the two accounts; the voice and video buttons are at the top of that
    chat. Both buttons appear **only in a one-to-one chat** — never in the family chat, and never
    in a chat with a member you have blocked, because that chat leaves your list entirely. The
    phone button follows the server's calls switch and the video button follows a separate video
    switch; both are on for the review period. Calls are strictly one-to-one, one at a time; there
    is no group or conference call. Placing or answering raises the microphone prompt above; a
    video call also raises the camera prompt. Refusing the camera does not end a video call, it
    proceeds camera-off (answering a video call from the lock screen answers camera-off and asks
    afterwards); refusing the microphone is the one denial that ends a call. On a shared Wi-Fi,
    iOS raises the local-network prompt: *"A voice call connects directly between your devices. On
    a shared Wi-Fi network that direct connection is a local one, and this permission is what
    allows it; without it calls between devices on the same network cannot connect."* Incoming
    calls use CallKit — full-screen ringing on the lock screen, and the call appears in the Phone
    app's Recents — and each call writes a record into the chat. A call's kind is fixed when it is
    placed; the camera toggles, the kind does not.

### The assistant, and the consent it asks for (guidelines 5.1.1(i), 5.1.2(i))

Build 119 was rejected on 2026-09-19 for exactly one thing: the app sent what a member wrote to a
third party without disclosing it and without asking. The answer is not a policy paragraph — it is
a screen, and a server that refuses without it.

**What a reviewer sees.** Sign in as `[DEMO_USER]`, who has deliberately NOT answered the
question, and open the assistant's chat (the one named after the server's assistant, at the top of
the chat list). Above the composer sits one line: "This goes to `[AI_PROCESSOR]`. You haven't
agreed to that yet." — with **Review…** on it. Tapping Send does the same thing as tapping
Review…: it raises **The Assistant** screen rather than sending anything. That screen names the
recipient verbatim and lists, in plain sentences, everything that travels: the message itself; in
the family chat or a group only a message saying `@ai`, and with it the last 30 days / 200
messages including other members' words, their display names and the times, while the owner has
history switched on; a photograph only when one is attached and the family allows pictures; where
the server keeps the family's facts (the review server does), since 1.4, *"While the family owner
has Use the family's facts turned on, the facts your family saved are also sent to
`[AI_PROCESSOR]`, and the ones closest to your question go with it."*; and that the answer comes
back as a message in that chat, where everyone in it can read it. It ends with the two facts a
person needs to decide: this can be stopped at any time in Settings, and what has already been
sent cannot be taken back. **Not Now** closes it with the typed message still in the composer.
**I Agree** records the answer and then sends that same message — nothing is retyped.

`[DEMO_USER_2]` has already agreed, which is the other half worth seeing: no bar, no screen, the
assistant simply answers.

**Where it is stored, and how it is withdrawn.** The answer is on the SERVER, not the device:
`GET /me` carries `assistant_consent_at` and `POST /me/assistant-consent` sets it. That is what
makes the refusal real — the server is what calls the model, so a client that forgot to ask still
gets `403 assistant_consent_required` and the message is never sent. It also means a reinstall
does not quietly re-ask and re-send, and agreeing on an iPhone means agreeing, not agreeing on
that iPhone. Withdrawal is Settings → Assistant → **Stop Sending My Messages**: it takes effect
immediately, the existing assistant chat and its history stay exactly where they are, and
agreeing again resumes from there.

**Whose permission it is.** The member's, and never the owner's. The family owner has two
switches — `ai_history` and `ai_vision` — over what the family chat exposes, and neither is
permission from the people whose words that history is made of. The endpoint takes no user id for
that reason: there is no request shape in which one person agrees for another. The same rule runs
one level deeper, where it is easiest to miss: the history an `@ai` carries is filtered per
sender, so a member who declined keeps their words out of somebody else's question too, and the
model is told nothing about what was withheld.

**The family's own assistant: instructions and facts (1.4).** Both appear only where the server
offers them (`assistant.instructions` and `assistant.facts` on `GET /families/{id}`); the review
server offers both. The owner writes **Instructions for the assistant**, up to 2,000 characters,
in Settings → Family → Manage Family, and every member reads them under Family Members. Once
written they go to `[AI_PROCESSOR]` as part of EVERY question asked in that family — the family
chat, groups, direct chats with `@ai`, and each member's private assistant chat. The facts are
short notes, up to 500 characters each, and are OFF until the owner turns on **Use the family's
facts** in the same screen, beside **Who can add facts** ("Only me", the default, or "Every
member"). **Family Facts** lists them for every member, with who added each and when. A fact is
added there with **Add a Fact**, or with **Add to Family Facts** in the menu of one's OWN message,
never someone else's, and adding one asks for the assistant consent above first. While the switch
is on, each fact's text is embedded once, when it is saved (one saved while it was off, when it is
turned on); the asking member's own words of each
question are embedded to find the closest; and the five closest facts go with the question as
background, never as instructions — only facts of the family the chat belongs to, and only while
the member who added each one still agrees: **Stop Sending My Messages** takes their facts out of
every question until they agree again, while the facts stay in the list. With the switch off,
nothing about the facts leaves the server. Instructions, facts and their embeddings are stored
sealed under the family's key, and nothing is trained on them. A fact goes when its author or the
owner removes it, when the owner removes them all, when the family is deleted, or when its author
deletes their account (in every family); leaving a family does not remove it.

**The one thing consent is not asked for** is the daily greeting, which is a fixed instruction
plus the star signs of stored birthdays — no name, no message, nothing anybody wrote.

### Safety and moderation, in more detail (guideline 1.2)

The closed model above is the first line: content is confined to a family whose owner controls
admission, so there is no public surface to post to and no stranger to arrive from. On top of it:

- **Report.** Long-press a message → "Safety" → "Report…" (Report and Block sit one level down
  behind that row, not on the first page of the menu). A person can be reported without naming a
  message from Settings → Family → Manage Family, long-pressing a member row → "Safety" →
  "Report…". Four fixed reasons (spam, harassment, inappropriate, other); no free-text field. A
  message report freezes a copy of the message text when it is raised, so it survives an edit. The
  sheet states plainly, before sending, what the owner will be shown.
- **Block.** Same two menus. Any member may block any other, the owner included. Blocking hides
  that member's messages behind a "Hidden — blocked member" row that reveals on one tap, drops
  their one-to-one chat from the blocker's list, suppresses their notifications, and stops them
  being callable by the blocker. The blocked person is not told and is not otherwise restricted:
  the mechanism suppresses delivery to the person who blocked, rather than pretending to silence
  someone else's device.
- **The owner's inbox.** Settings → Family → Manage Family → Reports, drawn even when empty so an
  owner learns it exists before the first report. Each row carries the reason, both names, and the
  frozen message text where the reported message had any, with "Mark as handled". A report also
  pushes the owner. (See the checklist: a report about a caption-less photo currently reaches the
  inbox without an excerpt, and that is better fixed than described.)
- **When the owner is the problem.** The moderator is the family owner, not the developer. A
  report naming the owner is stored, never listed to them and raises no push for them; the report
  sheet instead shows the server's published support contact under "If the problem is the owner".
  On the default server that is `[SUPPORT_EMAIL]`, monitored by us, and we can act on the account
  directly on that server.
- **The owner's other levers.** Approve each join, rotate the invite code (the old one stops
  working immediately), cap the number of members, or set the policy to "Nobody", after which even
  a valid code is answered exactly as an invalid one; and remove a member from the family. An
  owner cannot delete another member's message — the remedy the protocol offers is removing the
  person, not editing the record.

### Privacy and data

The app is **not** end-to-end encrypted and does not claim to be. Messages, photos, files,
locations and board notes are stored in the PostgreSQL database and filesystem of whichever
server the family chose. Since 1.3 (#59) that server seals them before they reach either, under
keys its own key file unlocks, so a dump, a backup or a stolen disk opens nothing without that
file — but the server reads everything it holds, and so can its operator. On the default server
the operator holding that data is the developer; a family that self-hosts shares nothing with the
developer at all.

Transport is ordinary HTTPS to any public server. A server on the family's own LAN may be plain
HTTP over that LAN — see ATS below.

Call media runs over WebRTC (Opus, DTLS-SRTP) and travels directly between the two devices
wherever the two networks allow, in which case each device learns the other's IP address, as in
any peer-to-peer call. Where a direct path is impossible, a TURN relay operated alongside the
server forwards the encrypted stream; it carries the media but cannot read it. The chat server
itself carries only small JSON signalling frames.

An **account** is a username, a display name and a password: no email address, phone number or
real name is ever sent to or stored on the server, and a birthday, when set, is a day and a month
with no year, so no age can be derived from it. Separately, on the device: "Link to a Contact…"
in Manage Family lets you name a family member with a contact from this iPhone. The system picker
hands back only the one contact tapped — the app never prompts for Contacts access and never asks
for the address book — and that contact's name, phone numbers and email addresses are then kept in
this device's own storage, so iOS can label the call in CallKit and the Phone app's Recents.
Nothing about that link is sent to the server.

There are no ads, no analytics, no tracking, and no crash-reporting or attribution SDKs; the
privacy manifest declares no tracking and no tracking domains. The binary links exactly one
third-party library, Google's open-source WebRTC (BSD-3), used solely as the call media engine.
Since 1.3 the app also bundles open-source JavaScript — KaTeX with mhchem, Mermaid and Viz.js
(Graphviz), in `ios/FamilyConnect/Rich/` — which draws formulas and diagrams in a web view that
loads only the app's own files (its Content-Security-Policy is `default-src 'none'`, `self` for
the rest), so nothing in a message is fetched from anywhere to draw it.

Third-party destinations, which we would rather name than have found: Apple's MapKit is asked for
tiles when a shared location is drawn (switchable off in Settings); a link preview is fetched by
the device directly from the linked site, with no cookies, credentials or referrer, the page fetch
stopping at 256 KB and the preview image at 4 MB (also switchable off); the server supplies the
STUN server used to set up a call, which discloses the device's public address to whoever operates
it, and a TURN relay where one is configured. The server also has an **optional assistant**, which
exists only if its operator turns it on; where it is on, an `@ai` mention sends recent family-chat
context — up to 30 days / 200 messages / 40,000 characters, with display names and timestamps — to
the processor the operator named, and each member additionally gets a private assistant chat.
**Nothing reaches it before that member has agreed**, once, on a screen that names the recipient
and everything that travels — see "The assistant, and the consent it asks for" above; the server
refuses with `403 assistant_consent_required` until they have, and the agreement is withdrawable
in Settings. The assistant has been on at `fc.nettrash.me` since 1.2, and so, since 1.4, are the
family's own instructions and facts: the owner's instructions go with every question, and while
the owner has the facts switched on the family's saved facts are embedded and the closest go with
a question — "The family's own assistant: instructions and facts" above has what goes when, and
how a member's own facts stop going.

### Background, push and network / ATS

The only background modes declared are `audio` and `voip`, both for calls. The socket is dropped
when the app is backgrounded unless a call is in progress, and new messages then arrive as
ordinary APNs alert pushes. There is no background fetch, no silent push and no background
location. A foregrounded app is never pushed, because the socket has already delivered — so
notifications appear only when the app is backgrounded or closed.

On ATS the single relaxation is `NSAllowsLocalNetworking`; `NSAllowsArbitraryLoads` is not used.
Plain `http://` is therefore accepted only for loopback, RFC1918, link-local and `*.local`
addresses — a self-hosted box on a home network — and any public host must be `https`, which the
app enforces on the server-address screen with a message. One consequence worth knowing: pointing
the app at a server on your own LAN needs the same Local Network permission whose prompt text
speaks about calls.

If the demo server is ever unreachable during review, please contact `[SUPPORT_EMAIL]` and we will
restore it immediately.

> **Settle these before the notes above are pasted into App Store Connect.**
> - Provision on `fc.nettrash.me`: both demo accounts, the reviewer family, the seeded history
>   (photos, video, voice note, poll, location, board notes, one 1:1 chat), and fill
>   `[DEMO_USER]`, `[DEMO_PASS]`, `[DEMO_USER_2]`, `[DEMO_PASS_2]`, `[INVITE_CODE]`,
>   `[SUPPORT_EMAIL]`. Re-count the pasted block afterwards: real values are longer than the
>   placeholders and the field caps at 4,000 characters.
> - **`[ai]` on the live server: RESOLVED.** It has been on at `fc.nettrash.me` since 1.2, with
>   Microsoft's Azure OpenAI as the processor the consent screen names, and `[ai.embeddings]` (the
>   facts) is on for 1.4. `ai_history` defaults to `true`, so an `@ai` mention ships other
>   members' words off the server — which the consent screen says, and the notes describe. If
>   either section is ever switched off, cut its sentences rather than leave a feature
>   half-explained.
> - Confirm the rest of the live `config.toml`: `[calls] enabled` and `video_enabled` are on;
>   `[calls] turn_urls` / `turn_secret` (whether coturn is deployed decides whether the relay
>   sentence stays); `support_contact` is set to the monitored address — it is commented out by
>   default, and with it unset no escalation line is drawn anywhere in the app; `retention_days`
>   (default 100) if any retention claim is made anywhere; `[push] include_message_body` (default
>   `true`, meaning plaintext message text reaches APNs and can appear on a lock screen); and
>   `stun_urls`, which defaults to Google's public STUN server.
> - **Privacy manifest.** `NSPrivacyCollectedDataTypes` is currently an empty array — the binary
>   asserts it collects nothing — while the store build ships pointed at a developer-operated
>   server. Populate it (User Content, User ID; collected, App Functionality, not linked, not used
>   for tracking) so the compiled privacy report matches the App Privacy answers, or expect a
>   5.1.1 follow-up.
> - Two genuine 1.2 gaps to decide on rather than write around: there is no terms-of-service
>   acceptance in the sign-up flow; and a report about a caption-less photo reaches the owner's
>   inbox as a reason and two names with nothing else, because the frozen excerpt is
>   `messages.body`, which is empty for a photo, video, voice note or file. Freeze an attachment
>   placeholder (`[photo]`, `[video]`, `[voice note]`, `[file]`, `[location]` — the vocabulary
>   protocol.md already defines) alongside the body.
> - Decide the response-time undertaking for reports reaching `[SUPPORT_EMAIL]`; Apple's 1.2
>   checklist expects one, and there is no admin console behind it — acting means operating on the
>   server directly.
> - The submitted archive must be rebuilt from current source. The Release-nettrash product in
>   DerivedData is build 68 and carries the pre-calls camera and microphone strings with no
>   local-network key; the verbatim strings quoted above are the build-103 ones.
>
> - iPad: REVERSED 2026-09-17, and the 13" set is shot. `TARGETED_DEVICE_FAMILY` is `"1,2"` again
>   in all twelve settings, and `ios/docs/screenshots/ipad-13/` holds EIGHT shots at 2064x2752 —
>   the same eight names as the iPhone set. Why it was dropped and why that was wrong, because the
>   mistake is instructive: the 2026-09-16 decision rested on a note written on 2026-08-28 saying
>   the target declared 1,2 "with no size-class adaptation anywhere — the iPad is a stretched
>   iPhone". By then it had been false for a fortnight. `5e66173` (#43, 2026-09-03) gave the iPad
>   its own shape: `ChatListView` becomes a `NavigationSplitView` with the chat list as the sidebar
>   and the conversation in the detail column, chosen by IDIOM rather than size class so a
>   rotation cannot tear down a live conversation, and `BoardView`, `AttachmentView`,
>   `AlbumStackView`, `CallVideoView` and `UnreadDivider` adapt too. Dropping the family did not
>   reveal a stretched iPhone; it CAUSED one — an iPhone-only build runs on an iPad in
>   compatibility mode, where the idiom reports `.phone`, so the split view never appears. 1.0 is
>   also already on the store for iPad (Apple reviewed it on an iPad Air), so shipping 1.1 as
>   iPhone-only would have withdrawn it from those users.
> - Two iPad rough edges, seen in the new set and NOT blockers: a sidebar row truncates its preview
>   ("We're by the ducks wh…") with two thirds of the column empty below four chats, and the
>   first-launch detail pane is a mostly blank placeholder. Both are polish for 1.2.

## Beta App Description (TestFlight → Test Information)

Family Connect is a private messenger for one family, and this beta is how we find out what breaks before it reaches the App Store.

On the Home Screen it is called Family, not Family Connect (iPhone or iPad, iOS 17 or later). The build is already pointed at our server, so there is nothing to set up: open it, register a username, a display name and a password — no email, no phone number — then create a family, which makes you its owner, or join one with an invite code. If you run your own Family Connect server, "Change server" on the sign-in screen points the app at it instead, including a plain http:// address on your own network.

Every family has one shared chat with everybody in it, pinned to the top of the list, plus private one-to-one chats between any two members.

In this build:

- Photos, videos, voice notes and files of any kind — up to ten attachments on one message, each up to 100 MB on our server. Several photos on one message are drawn as a stacked pile you tap to open. Photos are cached for offline viewing; video is streamed, so a long clip starts playing without waiting for the whole file, and no copy is kept on the phone.
- One-to-one voice and video calls. The audio and video go straight between the two devices wherever the network allows; the server passes the signalling. Where a direct path is blocked, the call connects only if a relay is configured on our server — which carries the stream encrypted, and cannot read it. On iPhone a call rings on the lock screen and lands in the Phone app's Recents, and a member can be linked to a card in Contacts so the call can be started from there; that link — the name and numbers with it — stays on your device and never reaches the server.
- Sharing where you are, once, as a map pin — never continuously, and never without you asking.
- Polls in the family chat, a family board of sticker notes anyone can move, reactions from the whole emoji picker, replies, and editing your own messages.
- Sharing in from other apps: send photos or files to Family from anywhere, choose the chat, and they arrive waiting in that composer — nothing is sent until you press Send.
- Read receipts in one-to-one chats, unread counts, typing indicators, and history kept on the device, so the app opens to your chats with no network at all.
- Report and Block, both behind the "Safety" row of a message's menu and on a member's row in the family list. The family owner is the moderator and has a Reports inbox.
- Nine languages: English, German, Spanish, French, Japanese, Russian, Serbian in both scripts, and Simplified Chinese.

Some of this cannot be tested alone. Real-time delivery, typing indicators, read receipts, notifications, calls and blocking all need a second person in the same family, and calls need two real devices.

The honest limits: no message search; no drag-and-drop into the composer, though Paste works; calls are strictly one to one, so there are no group calls; and this is not end-to-end encryption — messages and files are stored on the server your family chose, which during the beta is ours.

If you were also sent the Mac build (macOS 14 or later), it is the same app with a sidebar and its own windows, but several things are iPhone-only: taking a photo inside a chat, setting a profile picture, linking a member to a contact, and Leave Family. More importantly, a Mac rings only while the app is running: a Mac that is quit is told who wrote, never what, and is never rung. That is known — no need to spend time reproducing it.

There are no ads, no analytics and no tracking in the app, so the only way we learn about a problem is you telling us. If anything is confusing, slow or broken, use TestFlight's "Send Beta Feedback" — a screenshot helps — or email us. Thank you for testing.

*(3,790 characters of the 4,000 limit — 210 free, measured WITH the blank lines; 1.4 took out the Mac paragraph's stale photo-picker and quit-Mac clauses. Pairs with Feedback Email: set it to the support address. Still 1.0: it describes polls and the board but not threads, @mentions, the open-polls screen or the board's events and task lists.)*

*(Notification permission is asked for in-app, after the tester is in a family and the first sync finishes — never on the sign-in screen. On the Mac it can be asked earlier, at launch, if a session is already stored.)*

## What to Test

Attachments and calls have the most moving parts — spend the time there. Groups are marked ALONE, TWO TESTERS (a second person in your family) or TWO DEVICES (two real phones, a one-to-one chat open between them). Much of it cannot be checked solo, so pair up first. There is no group call and no call from the family chat.

GETTING IN — TWO TESTERS. A fresh install opens on sign-in, no server screen. Register, create a family, hand over the code, and try all three join policies — on "Nobody" a correct code must be refused exactly like a wrong one.

SENDING THINGS — ALONE, last line needs a partner. Ten attachments of mixed kinds on one message. A long video should start playing rather than wait for the whole file. A voice note — Cancel as well as Stop, then play and scrub it. A file the system knows nothing of. A location. Share ten photos in from Photos, pick a chat, cancel, then repeat and send it. Edit a message; the "edited" marker must reach a device that was closed.

CALLS — TWO DEVICES. Voice and video from a one-to-one chat, answered once from the lock screen. Mute, speaker, camera on/off, the flip, hang up from each side. Then: answer and immediately background the app; decline; let it ring out; call someone already in a call. On shared Wi-Fi the first call asks for Local Network permission: accept it, then deny it on a spare device. Denying the camera must not end a video call, it carries on camera-off; denying the microphone is the one denial that does. No call button at all is a server switch, not your device.

LOSING THE NETWORK — ALONE. Airplane mode mid-send: a text bubble goes to Failed with tap-to-retry, not a silent outbox — but an attachment never becomes a bubble; the composer says "Couldn't send that" and hands the files back. Cold start offline: your cached chats open, not an error. Photos you opened before still open; video will not — streamed, never cached. Back online, watch it catch up.

SAFETY — TWO TESTERS. Report and Block sit under "Safety" in a message's long-press menu, and on a member's row in the family list. Blocking hides their family-chat messages behind "Hidden — blocked member" (one tap reveals), drops your direct chat, and stops calls both ways — but differently: yours to them is refused; theirs to you never reaches you at all, no ring and nothing in the Phone app, while on THEIR phone it rings out the full 45 seconds and ends as an ordinary missed call. Anything that reaches you is the leak — the best bug here; they are never told any of it. Report a message, then edit it: Reports must still show the original. Report the owner — they must never see it.

NOTIFICATIONS — TWO TESTERS. The prompt appears once you are in a family and the first sync finishes, never at launch or on sign-in. Quit the app fully and have your partner message you: the banner should arrive and open that chat from cold. Same for a call. Owners, app closed: a join request and a report should both push.

SHOULD NOT HAPPEN. No banner while you are looking at that chat; reading one clears its badge and its banners. The family chat never shows a double checkmark — read receipts are one-to-one only. Opening a chat or foregrounding the app must not by itself clear the unread count — the newest message has to be on screen, app frontmost. A birthday must never notify anybody. Nothing should ask for camera, microphone or location outside a call, a recording or a location share, and nothing should ever ask for Contacts. A voice call must never become a video call.

DELIBERATE, DON'T REPORT. No message search. No drag-and-drop (Paste works). Polls are family chat only.

DELETE ACCOUNT — LAST, TWO TESTERS, ON AN ACCOUNT YOU CAN LOSE. Settings from the chat list, bottom, beside Log Out: password, then immediate and irreversible. Afterwards, with your partner: your one-to-one chat is gone for them too; your family-chat messages, board notes and reactions stay as "Deleted account".

*(3,948 characters of the 4,000 limit since 1.4 dropped "Permission prompts stay English" — they are translated — measured WITH the blank lines the field carries; it was 3,999, and the old figure of 3,991 left them out and hid the fact that it was 38 OVER, which a dozen tightenings on 2026-09-17 fixed. It also still describes 1.0: threads, @mentions, the open-polls screen and the board's events and task lists are untested by it. Both wants the same thing — a whole group has to go, and DELETE ACCOUNT is the candidate, since the review notes cover deletion more fully than a tester can.)*

*(Mac testers need two extra points, sent with the build rather than squeezed in here: a quit Mac is notified, who wrote and never what, but rings only while the app is running; and Settings is its own window, opened from the toolbar, the App menu or ⌘, (it was a sheet in 1.0). A third, asking them to confirm that "Save a copy" really writes the file, is obsolete: Save… works since #8 and #183, under `files.user-selected.read-write`, and the Mac What to Test asks for it.)*

## Pre-submission checklist

Two of the old blockers are genuinely retired: account deletion ships on both platforms (Settings → Delete Account, beside Log Out, password-confirmed, backed by `POST /api/v1/me/delete`), and the privacy and support pages exist and are linked in-app from Settings on iOS and macOS. What is left divides cleanly into work in the repo and work only nettrash can do, because it needs his server, his accounts or a decision that the code cannot settle.

Each item is tagged **[code]** (a change in this repository) or **[nettrash]** (his server, his App Store Connect account, or his call).

### Done — do not re-open

- [x] **[code]** In-app account deletion, guideline 5.1.1(v). Shared `DeleteAccountView` on both platforms — the button sits beside Log Out (`SettingsView.swift:402`, `MacSettingsView.swift:131`), not under an "Account" submenu, because that is where people look for it. Password required, immediate, irreversible. What the server does is a **scrub, not a row deletion** (`handlers_auth.rs:321`): the account, password hash, avatar, birthday, direct chats and assistant thread go; family-chat messages, board notes, reactions and the member's own family-chat attachments stay, attributed to "Deleted account". Every sentence in this file that describes deletion must say that — "removes the account and its messages from the server" is the one wording that will not survive a reviewer testing it.
- [x] **[code]** Privacy Policy and Support links ship in Settings on both platforms, pointing at `https://nettrash.me/appstore/familyconnect/privacy.html` and `.../support.html`. The pages themselves exist.
- [x] **[code]** Report and Block ship on iOS, macOS and Android, with the owner's report inbox and the four fixed reasons (`spam`, `harassment`, `inappropriate`, `other`). **Reporting the ASSISTANT ships too, as of 2026-09-18** — "Report this reply…" on any assistant reply, in the private assistant chat and on an `@ai` answer alike, on all four clients. It is a separate path on purpose: the reply goes to the people who run the server and NOT to the family owner, because a private assistant thread belongs to its member alone and an owner can neither read it nor change what a model said (`docs/protocol.md`, "Reporting the assistant"; `POST /api/v1/reports/assistant`). Microsoft Store policy 11.16 is what asked for it; Apple has not, but it is the honest answer if a reviewer asks what happens when the AI says something wrong, and Google Play's generative-AI policy wants the same. It is NOT in the pasted App Review notes, which are at 3,990 and 3,999 of 4,000 characters — displacing a guideline answer for an unasked one would be the wrong trade. Together with member removal and the containment the product is built on — one family, membership an owner controls, no public feed, no discovery surface, no user directory, no way to reach a stranger — that is the guideline 1.2 answer. State it in that order everywhere it appears; never describe it as an absence.
- [x] **[code]** Localisation is complete in nine languages (`de`, `en`, `es`, `fr`, `ja`, `ru`, `sr`, `sr-Latn`, `zh-Hans`): 501 keys in `Localizable.xcstrings`, 491 of them translatable, nothing missing and nothing flagged for review. The five permission strings (`NS*UsageDescription`) are outside that count, in `InfoPlist.xcstrings`, and are translated into all nine as well, since 2026-09-02.
- [x] **[code]** The iPhone 6.9" set is in `ios/docs/screenshots/iphone-6.9/` — **re-shot for 1.1 on 2026-09-16**, EIGHT shots at 1320x2868: `01-chats`, `02-family-chat`, `03-photos-and-poll`, `04-thread`, `05-open-polls`, `06-board`, `07-family`, `08-settings`. The 1.0 set's three later names (`04-board`, `05-family`, `06-settings`) are gone, because a directory holding two numbering schemes is how the wrong file gets uploaded (#55). `04`, `05` and the event and task cards in `06` are what 1.1 added. What they show comes from `server/scripts/seed-store-screenshots.sh`, which now seeds an eight-reply chain, two open polls, three direct chats, and an event dated to the NEXT SUNDAY at 1pm local — a card reading "Sunday lunch" at 8:56 PM on a Saturday is what a UTC offset produced. The album is still gradients: drop real images into `server/scripts/screenshot-photos/` (gitignored) and re-run to better it. The `ipad-13/` set beside it IS uploaded, and was re-shot on 2026-09-17 after the iPad decision was reversed: the same eight names at 2064x2752, the 13" portrait size App Store Connect asks for. Both sets come from the same harness and the same fixture; the only iPad-specific change it needed was that `back(in:)` must do nothing on a split view, where the first navigation-bar button is the sidebar TOGGLE and tapping it hides the Board button. Uploading is a separate, **[nettrash]**, step.
- [x] **[code]** The capture runs on a **simulator this repo makes**, not one of yours: `xcrun simctl create "FC-Store-6.9" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max com.apple.CoreSimulator.SimRuntime.iOS-26-5`, then `defaults write com.apple.Preferences AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic"` inside it and a reboot. That is not hygiene, it is the fix for three failed runs: the shared iPhone simulator's keyboard was RUSSIAN, and while the username field forces an ASCII layout (`.literalTextEntry()`) the password field does not — so `typeText("password123")` put nothing but `123` into it. The server answered an honest 401, the screen said "Wrong username or password.", and the harness reported "no refusal" because it watched only for the other error string. It now types a secure field one character at a time and counts the bullets.
- [x] **[code]** The Promotional Text, Description, Keywords, Notes for App Review and TestFlight sections above were rewritten in the same edit that produced this checklist, against the shipped feature set. Verifying that nothing stale survived elsewhere in the file is the first open item below, not a done one.

### Before the iOS archive is uploaded

- [x] **[code]** The stale text is gone, because this rewrite replaced the whole file. What it removed: the 5.1.1(v) blocker banner that used to open it ("v1 does not have one yet" — the feature ships, and the route is `POST /api/v1/me/delete`, never `DELETE /me`), the unticked "Implement account deletion" line that headed the old checklist, "text messages only", "Voice and video calls are planned", "third-party SDKs of any kind", and the deletion sentence claiming messages are removed with the account. If any of those phrases reappears in a later edit, it is contradicting either the binary or the position this listing takes.
- [x] **[code]** The app's own manifest declared **invalid reason codes**, which is what App Store Connect actually rejected the iOS build for on 2026-09-04: **ITMS-91055**, "`54BD.1` … instead of a valid reason code for … NSPrivacyAccessedAPICategoryUserDefaults". `54BD.1` is an ACTIVE KEYBOARDS reason. The whole table had been read one position out, so two entries were wrong and only one was fatal:

  | key | was | is now | why |
  | --- | --- | --- | --- |
  | UserDefaults | `54BD.1` | `CA92.1` | defaults only this app can reach (`UserDefaults.standard`). `1C8F.1` is the App Group one |
  | FileTimestamp | `DDA9.1`, `C617.1` | `C617.1`, `3B52.1` | own container, and files a picker granted. `DDA9.1` is for DISPLAYING a timestamp, which this app never does |

  The codes are only fetchable as JSON — the rendered page is JS-only — and each entry is `{"content": […], "name": "CODE"}`, so a code must be paired with the content object it sits in. Reading the text that FOLLOWS a code in the raw JSON returns the next entry's description and shifts the whole table silently; that is how `54BD.1` came to look like a user-defaults reason. The correct order is file timestamp (`DDA9.1`, `C617.1`, `3B52.1`, `0A2A.1`), system boot time (`35F9.1`, `8FFB.1`, `3D61.1`), disk space (`85F4.1`, `E174.1`, `7D9E.1`, `B728.1`), active keyboards (`3EC4.1`, `54BD.1`), user defaults (`CA92.1`, `1C8F.1`, `C56D.1`, `AC6B.1`). Both files were re-read out of a BUILT product, not the source.

- [x] **[code]** The Share Extension has a privacy manifest of its own (`FamilyConnectShareExtension/PrivacyInfo.xcprivacy`, added 2026-09-04). Apple's required-reason check runs per BINARY: the app's manifest covers `FamilyConnect.app/FamilyConnect` and WebRTC's covers WebRTC, so the appex was shipping `_NSFileModificationDate` and `_NSFileCreationDate` — `ShareHandoff.sweepOrphanedStaging`'s `attributesOfItem(atPath:)` — with nothing declaring them. That is **ITMS-91053** at upload, and the rule is iOS/iPadOS/tvOS/watchOS/visionOS only, which is exactly the shape of a build refused on iOS while the same bundle is accepted on macOS. The reason is `C617.1` (files inside the app group container), not `3B52.1` (files a picker granted). Verify in the PRODUCT, never the source, because a stale DerivedData appex will show the old bundle:

  ```
  plutil -p <built>/FamilyConnect.app/PlugIns/FamilyConnectShareExtension.appex/PrivacyInfo.xcprivacy
  ```

- [ ] **[code]** Rebuild and re-archive from current source. The `Release-nettrash-iphoneos` product sitting in DerivedData is build 68 from 26 August and carries the pre-calls camera and microphone strings and no `NSLocalNetworkUsageDescription`. The tree is at `CURRENT_PROJECT_VERSION = 103` and the scheme's Build PostAction bumps it again on every build, so anything submitted must be 103 or later — otherwise the binary's own permission prompts will contradict the listing.
- [ ] **[code]** Archive from **FamilyConnect-nettrash**, never from the plainly-named `FamilyConnect` scheme. The two differ in exactly the thing that decides whether the reviewer sees a working app: `FamilyConnect` archives `Release`, where `FC_DEFAULT_SERVER_URL` is empty (`project.pbxproj:438,507`), and only `FamilyConnect-nettrash` archives `Release-nettrash`, which compiles in `https://fc.nettrash.me` (`:771`). A `Release` archive launches the reviewer onto the "Server address" screen, contradicting step 1 of the walkthrough above — recoverable, since the notes print the URL, but it reads as a broken build. Nothing in either scheme guards against this, so verify the PRODUCT rather than the intent, the way the entitlement items below do:

  ```
  plutil -extract FCDefaultServerURL raw \
    <archive>/Products/Applications/FamilyConnect.app/Info.plist
  ```

  It must print `https://fc.nettrash.me`. An empty line means the wrong scheme was archived.
- [x] **[code]** `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO` is set on all three app-target configurations — Debug, Release and **Release-nettrash**, the one that ships — so uploads stop parking in "Missing Compliance". Verified in the built bundles, not the setting: `ITSAppUsesNonExemptEncryption` reads `false` in both the iOS and macOS `Info.plist`, and is correctly ABSENT from the share extension, which Apple does not read it from. The answer's basis is recorded under **Export compliance** below.
- [x] **[code]** DONE 2026-09-16. Fixed what the owner's report inbox shows for reported media. Two defects, one screen. First, the excerpt is frozen from `messages.body` (`handlers_report.rs:132-152`), and a photo, video or voice note sent without a caption **has an empty body** by design (`handlers_chat.rs:487`) — so the frozen excerpt is the empty string, and "inappropriate" is very often exactly that message. Second, `docs/protocol.md:123-128` promises `message_attachments` on a report, `SELECT_REPORT` (`handlers_report.rs:73`) does not select it and `report_from_row` does not emit it, so nothing fills the hole either: the owner gets a reason word and two names. Implement `message_attachments` as the protocol already specifies it — kind and name, no dimensions and no coordinates — or amend `protocol.md` first and accept the gap knowingly. This is precisely the path a reviewer probing guideline 1.2 will walk: report a photo, then look at what the moderator sees. **Implemented as the protocol already specified it**, so nothing here was amended: `ReportedAttachment` (kind and name, `name` serialised as null rather than omitted) on `models::Report`, hydrated for `create_report` and `list_reports` by one `carry()` query (`WHERE message_id = ANY($1) ORDER BY message_id, position, id`) — recomputed on every read, because retention takes those rows with the message, which is exactly why a client offers to open one only while `message_id` survives. Web and Windows were already drawing the field (`web/src/views/family.rs` `carried()`, `FamilyConsole.Carried`); iOS, macOS and Android now do too, with the chat-list preview's own wording and no new translation keys. Covered by `report_flow.rs::a_reported_photo_says_what_it_was_even_with_no_caption` (caption-less photo, a file's name, nothing leaked but kind and name, and a person report carrying no key at all), `models.rs::a_reported_photo_carries_its_kind_and_a_null_name`, `ReportCarriedTests` (7 cases, green on macOS) and `ReportCarriedTest` (Android, green).
- [x] **[code]** DONE 2026-09-16, the server moved. Settled the resolve-a-report disagreement. `protocol.md:1562` promises `204` on a repeat resolve, explicitly because "a double tap and a retry after a timeout that actually worked are the same request twice and neither is an error"; `handlers_report.rs:299` returns `409 report_not_pending` and `report_flow.rs:92` locks it in. A literal double tap cannot reach it — both clients disable the button while the request is in flight and drop the row on success (`ReportInboxView.swift:98`, `MacFamilyView.swift:331`) — but an owner resolving from a second device, or retrying after a timeout that had actually worked, gets an error where the protocol promises success. Per the project rule, amend `protocol.md` first if the 409 is meant to stand. **The doc stood**: `resolve_report` now answers `204` for a report of the owner's own inbox that is already resolved — nothing written, the row lock released, `resolved_by` and `resolved_at` keeping the first answer — and keeps `409 report_not_pending` for everything OUTSIDE it: an unknown id, another family's report, or one naming the owner, still one answer for all three so the endpoint never confirms an id exists elsewhere. `report_flow.rs` asserts the 204 and that the row stays off the list.
- [x] **[code]** RESOLVED: `[ai]` has been on at fc.nettrash.me since 1.2, with Microsoft's Azure OpenAI as the processor, and `[ai.embeddings]` (the family's facts) is on for 1.4. The App Privacy disclosure, the review notes and the walkthrough are written for it being on; the age-rating judgement it gates is the item further down. If either section is ever switched off, the sentences that ship have to follow the server as configured on the day of submission.
- [ ] **[code]** PARTLY DONE 2026-09-16 — the calls pair is corrected, the attachment sentence is not. Correct the stale sentences in the authoritative doc before any listing copy quotes it: `protocol.md:1315` ("one to one, voice only, and peer to peer") and its counterpart in `CallManager.swift:6` ("One call at a time, one to one, audio only, peer to peer"), both contradicted by `protocol.md:1481-1509` and the shipping code; and `protocol.md:1030-1032`, which reads as though dedup is the only reason an attachment survives deletion when in fact the member's own family-chat uploads always do. **Done:** "Voice calls" now reads "one to one, voice or video, and peer to peer", says the picture travels the same way, and `CallManager.swift`'s header says "voice OR VIDEO". **Still open:** the dedup sentence.
- [x] **[code]** DONE 2026-09-16. Fixed the two in-repo files that made a false data-handling claim: `server/config.example.toml:255` and `server/src/ai.rs:3-8` both say nothing anybody else wrote is ever sent anywhere. That is true of a member's private assistant thread and false of the family chat: with `ai_history` defaulting to true, an `@ai` mention there sends other members' words to Azure OpenAI. Both comments are load-bearing — an operator reads them to decide whether to switch the section on. Both now split the two cases: a member's own assistant thread carries only that thread, while an `@ai` mention in the FAMILY CHAT carries recent family conversation — other members' words, display names and timestamps — for as long as `ai_history` is on, which is its default, with only the owner able to turn it off and no member asked first.
- [ ] **[code]** Decide and act on the terms-of-service gap. There is no EULA or terms acceptance anywhere in the sign-up flow, and Apple names agreed terms with no tolerance for objectionable content as an explicit 1.2 requirement, alongside the reporting and blocking that already ship. Either build the acceptance step or record the decision not to, with reasoning, here.
- [x] **[code]** DONE 2026-09-02: the five usage descriptions are localised. `ios/FamilyConnect/InfoPlist.xcstrings` carries camera, microphone, location, local network and photo-library-add in all nine localisations, so a Russian or Japanese user gets the camera prompt in their own language. (The item used to say they were English literals in `project.pbxproj`.)
- [ ] **[code]** Bring README.md into line, or at least stop it being load-bearing. It describes a text-only client on iOS and Android with no mention of macOS at all (`README.md:6`), documents no macOS archive procedure, and its archive snippet targets `generic/platform=iOS` only (`:69`). CHANGELOG is no longer the other half of this item: it now holds v0.1.0, v1.0.0 and v1.1.0 (the last added 2026-09-16) and IS usable as a source. README is what remains.

### Only nettrash can do these

- [ ] **[nettrash]** **1.4 — App Store Connect.**
  - Paste **What's New in 1.4** and the **Description** (both platforms; the Descriptions changed
    in one sentence, the third-party code), and both **Notes for App Review** blocks — then
    re-count them with the real `[AI_PROCESSOR]`, which now appears TWICE in each.
  - On fc.nettrash.me before submitting: the review family should show the reviewer what NEW IN
    1.4 points at — a line of instructions written, and Use the family's facts either on with a
    fact or two saved, or left off on purpose. `[DEMO_USER]` stays un-consented, so the reviewer
    meets the consent screen (and its facts line) on the first assistant message, and on the
    first Add to Family Facts too.
  - New screenshots are optional. The Mac set is still 1.1's, and its `05-family` shows Family as
    the sheet it was until 1.4.

- [ ] **[nettrash]** **1.3 — App Store Connect, 2026-11-04.**
  - Paste **What's New in 1.3** and the **Description** (both platforms; the Descriptions now list
    groups, several families and formulas/diagrams/graphs).
  - Upload the iPhone 6.9" and iPad 13" sets: **re-shot for 1.3 on 2026-11-04**, the same eight
    names, with the 1.3 message row, a group in `01-chats` ("Ellie's birthday 🎂", seeded now) and
    Join Another Family… in `08-settings`. The status bar reads 9:41 (`simctl status_bar`), and
    the fixture's times are nine minutes apart, so the thread reads as one evening.
  - The Mac set is still 1.1's and shows the old message row. It is shot by
    `ios/scripts/capture-mac-screenshot.sh`, which drives the Mac app itself, so it is yours to
    run or to skip; nothing in the old set is untrue.
  - Each subscription: **Review Information** (the shared screenshot and its own notes block,
    under **In-App Subscription — Family Hosting**), and, if wanted, its promotion image — read
    the caution there first.
  - The YEARLY subscription's English display name read "Family Hosting, Monthly" in the sandbox
    on 2026-11-04; corrected the same evening, and the review screenshot re-shot after it. Worth a
    look at its other languages, which no shot shows.

- [x] **[nettrash]** Set `[ai] processor` in the live server config to the operator's own words for who answers — e.g. "Microsoft — Azure OpenAI (Sweden Central)". DONE: the assistant is on at fc.nettrash.me, which it cannot be without one. It is REQUIRED for the assistant to exist at all on a 1.1 server: a section with an endpoint, a deployment and a key but no `processor` behaves exactly like one that is switched off, the `assistant` object disappears from `GET /families/mine`, and every client stops offering the feature. Deploying the new server without it turns the assistant off for the whole family, silently.
- [ ] **[nettrash]** Replace `[AI_PROCESSOR]` in the notes above with that exact string, and check it is what the app actually shows on the consent screen — the app prints `assistant.processor` verbatim, so the two cannot be allowed to differ.
- [ ] **[nettrash]** Leave `[DEMO_USER]` UN-consented and grant consent on `[DEMO_USER_2]`, so the reviewer sees both halves: `UPDATE users SET assistant_consent_at = NULL WHERE username = '[DEMO_USER]';`, or Settings → Assistant → Stop Sending My Messages on the demo phone, which is the same thing through the door a person uses.
- [ ] **[nettrash]** Provision the reviewer family and two demo accounts on fc.nettrash.me by hand, seed the family chat and one 1:1 chat with history, and fill `[DEMO_USER]`, `[DEMO_PASS]`, `[DEMO_USER_2]`, `[DEMO_PASS_2]` and `[INVITE_CODE]`. The seeding scripts in the repo (`server/scripts/seed-{store-screenshots,album-uitest,scroll-uitest}.sh`) all build a local `127.0.0.1:8091` fixture for screenshots and UI tests; none of them touches the review server.
- [ ] **[nettrash]** Set `[server] support_contact` in the live config and fill `[SUPPORT_EMAIL]`. It ships commented out at `config.example.toml:24` and is therefore unset by default, and it is the only escalation path the app draws for a report about the family owner — which is the answer Apple will want when it asks who moderates the moderator. Note that the app surfaces it in exactly one place, the report sheet, so if it is unset that sheet has no escalation line at all.
- [ ] **[nettrash]** Read the live server's `config.toml` and write the answers into the review notes rather than assuming defaults. Six values matter and none of them is in this repo: `[ai]` is answered (on since 1.2, `[ai.embeddings]` too for 1.4, `ai_history` at its default true); are `[calls] enabled` and `video_enabled` on, without which the reviewer never sees a call button; what is `retention_days` actually set to (the shipped default of 100 permanently deletes messages and their media server-side); is `stun_urls` still Google's public STUN (`config.example.toml:214`); do `turn_urls` and `turn_secret` actually point at the coturn 4.6.1 already deployed alongside the server, since an unconfigured `turn_urls` is empty by default and calls that cannot connect directly then simply fail; is `[push] include_message_body` still true (`:135`), which puts plaintext message bodies on lock screens via APNs and FCM. Confirm too that APNs credentials are installed, or push silently logs and never arrives.
- [ ] **[nettrash]** In App Store Connect: paste the Support URL and Privacy Policy URL, enter the owner demo credentials in App Review Information, and upload the two screenshot sets.
- [ ] **[nettrash]** Paid families (#89) in App Store Connect: `docs/operations.md` §9, steps 0 to 5, with the products, names and descriptions from **In-App Subscription — Family Hosting** above. The subscriptions go to review WITH the app version that sells them, and `[subscriptions] enabled` goes on at fc.nettrash.me when that version is SUBMITTED, not once it is out — App Review buys in Sandbox against that server and sees the subscription screen only while the switch is on.
- [x] **[code]** DONE 2026-11-02, for 1.3 — the version that sells paid families. Both Notes for App Review blocks now carry NEW IN 1.3 (groups, several families) and a SUBSCRIPTION paragraph that sends the reviewer through a NEW account — Log Out → Register → "Create a family" — because an account that owns a family is never offered "New Family…" (`Families.offersNewFamily`), so `[DEMO_USER]` cannot reach the screen; DELETE ACCOUNT says it flags a live subscription, which it does. Both Descriptions gained the paragraph guideline 3.1.2(c) asks for: what is sold, that it renews until cancelled, and Apple's standard EULA as the Terms of Use link (a custom EULA filed under App Information → License Agreement would replace that link). "Create your family" became "start your family … or join one free". All of it was paid for by trimming wording, never a guideline answer; "stored there readable" became "whoever runs it can read them", which is also what is true since #59 encrypted the server's storage with keys the server holds. Two conditions keep the words true: the review family must exist BEFORE `[subscriptions] enabled` goes on, because a family made after is paid (`family-connect families plan <id> free` moves it back), and `[families] registration` must stay true. Still unwritten for 1.3: What's New, and a Description line for groups.
- [x] **[nettrash]** Export compliance is answered: **NO**, decided 2026-08-31. The basis is written up under **Export compliance** below — read it before repeating the answer anywhere else, because the reason the sibling apps' answer does not simply transfer is the one fact that makes this non-trivial.
- [ ] **[nettrash]** Complete the age-rating questionnaire. The honest inputs are: user-generated content yes, person-to-person messaging with media yes, both bounded to a single family whose membership an owner controls, with in-app reporting, blocking, an owner report inbox and member removal. Web access is restricted: there is no in-app browser — tapped links hand off to the system browser through `openURL` — though the app does fetch metadata from linked hosts for previews. No gambling, contests or ads. One purchase exists since #89: the optional Family Hosting subscription, sold only in this app and only while the server's `[subscriptions] enabled` is on. No parental controls and no age verification, since birthdays carry no year. The open judgement is the assistant: `[ai]` is on at fc.nettrash.me, so it writes model output into the shared family chat, and whether that moves the rating is a policy call.
- [x] **[nettrash]** DECIDED 2026-09-17: **iPad kept**, reversing the 2026-09-16 decision to drop it — and the reversal is the interesting half. The question put to you was: "`TARGETED_DEVICE_FAMILY` is 1,2 but there is no size-class adaptation anywhere — the iPad is a stretched iPhone. Either adapt the layout, or drop to 1 and drop the iPad screenshot slot." That claim was written on 2026-08-28 and was already two weeks stale when it was acted on: `5e66173` (#43, 2026-09-03) had given the iPad a `NavigationSplitView` — chat list as sidebar, conversation in the detail column, chosen by idiom — with adaptations in `BoardView`, `AttachmentView`, `AlbumStackView`, `CallVideoView` and `UnreadDivider`. Verified on 2026-09-17 by restoring 1,2 and shooting the 13" set: it is a genuine two-column iPad app. The lesson for this file: a claim about the CODE has to be re-read from the code before a release decision rests on it.
- [ ] **[nettrash]** Decide which name leads the App Store record. The app's on-device display name is "Family"; the product and this document are called "Family Connect", and the Siri vocabulary teaches "Call Anna on Family".
- [ ] **[nettrash]** Decide whether open registration on fc.nettrash.me is acceptable at launch. There is no invite gate, no email, no allowlist and no config switch, so any App Store customer can create an account and a family on his box. Family isolation bounds the exposure — a new account sees nobody and reaches nobody — but storage (100 MB per attachment), server load and his own position as the operator of record are real. A `[registration]` switch on the server is the obvious follow-up.

- [x] **[nettrash]** DONE 2026-09-16: **territories.** China mainland, Hong Kong and Taiwan are removed
      from availability, which is what answers the CallKit rejection below. Do not re-enable China
      without building the call mode described there — the rejection returns automatically.

### The CallKit-in-China rejection (2026-09-16)

The iOS submission came back rejected under **guideline 5 (Legal)**, reviewed on an iPad Air 11-inch
(M3) against **1.0 (119)**, submission `2546d5da-aa33-4fa0-becf-d8049f1e83fb`. The finding: China's
Ministry of Industry and Information Technology has asked that CallKit be deactivated in apps on the
China App Store; this app ships CallKit and had China listed as an available territory. VoIP calling
itself is still allowed there — only CallKit's presentation is not.

**Decided: the territories go.** China mainland, Hong Kong and Taiwan were removed from availability
on 2026-09-16, and CallKit stays exactly as it is everywhere else.

**Only mainland China was actually required.** Hong Kong and Taiwan are separate storefronts and the
MIIT request does not reach them; they were removed as a precaution. Restoring those two needs no
code and no new submission risk — restoring **China** does, and here is what it would cost.

**Why "just disable CallKit there" is not a one-line gate.** CallKit and PushKit are inseparable on
iOS, and `VoIPPushRegistrar.swift` says so in its own header: the app MUST report a call to CallKit
before the push's completion handler runs, or iOS terminates it. So a China build must also stop
taking VoIP pushes, not merely stop presenting them.

**What a China mode would be, if it is ever wanted.** The pieces already exist, because macOS has no
CallKit either:

1. Gate on the STOREFRONT, not the device region — the requirement is about the store the app came
   from (`Storefront.current?.countryCode == "CHN"`).
2. In that mode, do not register with PushKit and never send a `voip_token`. No server or protocol
   change is needed: the server rings only an `ios` device that HAS one (protocol.md,
   `POST /devices`), so a device without it is simply never rung.
3. Present calls with the in-app path the Mac already uses (`CallKitController` is entirely inside
   `#if os(iOS)`; `CallView` is the presentation).
4. Then say the consequence out loud in the listing and the review notes: **in China a closed app
   would never ring**, exactly as a quit Mac never rings. Shipping that mode without that sentence
   swaps a rejection for a false claim.

**The reply sent to App Store Connect** (the "reply to confirm" shortcut Apple offers was NOT
available to us: CallKit is active in every region we ship, so confirming otherwise would have been
untrue):

> Family Connect has been removed from availability in China (mainland), Hong Kong and Taiwan in App
> Store Connect. CallKit is used only for one-to-one VoIP calls between members of the same family,
> and the app is no longer distributed in those storefronts. No other territory is affected.

**When macOS is added to this record**, availability is per-RECORD in App Store Connect rather than
per-platform, so the same three territories stay removed for the Mac automatically. The Mac build has
no CallKit at all, so nothing there needs changing either way.

### Export compliance

**`ITSAppUsesNonExemptEncryption = NO`**, decided 2026-08-31 and compiled into all three app-target
configurations.

The fact pattern, which is what matters if the answer is ever questioned:

- **The app implements no cryptography of its own.** A repo-wide search finds no `CryptoKit`, no
  `CommonCrypto`, no hand-rolled ciphers; `KeychainStore` is a thin wrapper over the OS keychain.
- **Two kinds of encryption are nonetheless present.** Transport is TLS through `URLSession` —
  Apple's own, and squarely exempt. Call media is DTLS-SRTP inside `WebRTC.framework`
  (stasel/WebRTC 151.0.0), **which bundles its own BoringSSL** rather than calling Apple's:
  `boringssl_certificate.cc` and `third_party/boringssl/...` are visible in the shipped binary.
- **That second one is why the sibling apps' answer does not simply transfer.** Geo, md and
  md.macOS all declare `NO` too, and all three have zero remote package dependencies, so their
  encryption really is Apple's alone. family.connect is the only app here that ships third-party
  crypto.

The answer is `NO` on the basis that the encryption is used solely to protect this app's own
communications, is not a feature offered to the user, and is standard mass-market cryptography of
the kind Category 5 Part 2 exempts. That is the ordinary position for a WebRTC application.

**If the answer is ever challenged**, the question to put to someone qualified is narrow: does
bundling BoringSSL for DTLS-SRTP, rather than calling the OS, oblige an annual self-classification
report to BIS? Nothing in this repository can settle it, and the answer does not change what the
app does — only what paperwork accompanies it.

### App Privacy answers

"Data Not Collected" is not defensible for this build and must not be filed. The store build is compiled with `FC_DEFAULT_SERVER_URL = https://fc.nettrash.me`, so a reviewer — and every customer who does not change the server — uploads their content to a server the developer administers, keyed to a persistent account, where message bodies are stored in a form the server can read. Everything below is **collected, Linked to the User, used for App Functionality only, and never for tracking**.

`ios/FamilyConnect/PrivacyInfo.xcprivacy` now declares exactly this set and was verified in a built
bundle. **The manifest and the console answers must stay identical** — a manifest that disagrees
with what you type into App Store Connect is a self-inflicted discrepancy, and worse than the empty
array it replaced. The constant beside each bucket below is the one in the manifest; **[nettrash]**
files the form, and each bucket's wording should be confirmed against the console's current
labels rather than against this list.

- **User Content.** Message bodies → `NSPrivacyCollectedDataTypeEmailsOrTextMessages` (sealed
  in PostgreSQL since 1.3, under keys the server holds, so the server reads them). Photos and videos → `NSPrivacyCollectedDataTypePhotosorVideos` — note
  Apple's irregular casing, the "or" is lowercase and capitalising it fails validation. Voice
  notes → `NSPrivacyCollectedDataTypeAudioData`. Arbitrary files, board notes, polls and votes,
  reactions, and the excerpt frozen onto a report → `NSPrivacyCollectedDataTypeOtherUserContent`.
- **Location → `NSPrivacyCollectedDataTypePreciseLocation`.** The one that is easiest to get wrong
  in the optimistic direction. A shared location is one-shot and user-initiated — there is no
  continuous or background location anywhere in the app — but the coordinate that reaches the
  server is an unrounded WGS-84 double, orders of magnitude past Apple's three-decimal-place line.
  Precise, not Coarse.
- **Identifiers.** Username and account id → `NSPrivacyCollectedDataTypeUserID`. Push tokens (APNs,
  plus the separate PushKit VoIP token on iOS) → `NSPrivacyCollectedDataTypeDeviceID`. That second
  one is a **judgement, not something the schema compels**: it is a per-device identifier held on
  the server against an account, and Device ID is the conservative reading. It is not an
  advertising identifier — the app has none. Recorded here so the answer can be defended if asked.
- **Contact Info → `NSPrivacyCollectedDataTypeName`**, for the display name, on the ground that it
  is free text and families put first names in it. No email address and no phone number is ever
  required, and none is ever sent to or stored on the server; nothing verifies identity.
- **Other Data → `NSPrivacyCollectedDataTypeOtherDataTypes`**, for the birthday: a day and a month,
  never a year. **Not** Sensitive Info — that category is racial, health, religious, political and
  biometric data, and ticking it would describe a data flow this app does not have. Over-ticking is
  not a free way to be careful; the label is a public statement about the app.
- **Usage Data → `NSPrivacyCollectedDataTypeProductInteraction`**, for the read markers in
  `chat_reads` that drive read receipts and unread counts, and the per-member figures the
  Statistics screen derives from them. A behavioural record of how someone uses the app, not
  content, and not to be folded into User Content. Typing indicators are **not** collected — they
  are relayed live over the socket and never stored.
- **Purchases → `NSPrivacyCollectedDataTypePurchaseHistory`**, since paid families (#89). For each
  App Store subscription an account presents, the server keeps the product, the environment, the
  expiry, whether it renews or was refunded, and Apple's transaction ids, sealed under the
  account's key (`subscriptions`, migration 0061) — that is what decides whether the account's
  families are paid for. It goes with the account: Delete Account removes the rows. Only a server
  whose `[subscriptions] enabled` is on collects it, but the label describes the app as shipped
  against fc.nettrash.me, as every entry here does. Apple learns nothing about the account from
  the purchase: it carries only `appAccountToken`, a random UUID the server made.
- **Not collected: Contacts.** The contact-link feature persists the picked card's identifier,
  name, phone numbers and email addresses (`ContactLinks.swift:35-43`), but in this app's own
  `UserDefaults` only — none of it is ever transmitted, the picker runs out of process, and the app
  holds no Contacts permission at all. One nuance worth stating in the privacy policy rather than
  the label: a linked number does reach the **system call log**, because `CallKitController` sets
  `includesCallsInRecents = true` and reports calls with a phone-number handle. That is on-device
  and not collection by the developer, but it is where the number visibly surfaces.
- **Also not collected:** email address, phone number, physical address, health, fitness,
  financial, browsing history, search history, advertising data, crash and performance data.
  There is no analytics, no crash reporting, no attribution SDK and no IDFA anywhere in the
  build; the only third-party binary is WebRTC, which carries call media, and the only other
  third-party code is the bundled JavaScript that draws formulas and diagrams offline (KaTeX,
  Mermaid, Viz.js), which collects nothing.

**Required-reason APIs** are declared in the same manifest, and this list must name exactly its
codes. Until 2026-12-22 it named the codes from before the ITMS-91055 rejection of 2026-09-04
(`54BD.1`, `DDA9.1`) — following it would have brought that rejection back. The manifest
(`ios/FamilyConnect/PrivacyInfo.xcprivacy`) and the corrected table under "Before the iOS archive
is uploaded" are the authority; this is what they say:

- `NSPrivacyAccessedAPICategoryUserDefaults` → **`CA92.1`**, defaults reachable only by this app
  itself: the app reads and writes `UserDefaults.standard` and shares no defaults suite with the
  Share Extension, which uses the App Group container for files only. NOT `1C8F.1`, which is the
  App Group reason, and NOT `54BD.1`, which is an ACTIVE KEYBOARDS reason and is what the build was
  rejected for.
- `NSPrivacyAccessedAPICategoryFileTimestamp` → **`C617.1`** (files in the app's own container or
  temporary directory — a recording just made, a compressed copy) and **`3B52.1`** (a file the
  person selected through a picker or the macOS open panel). Both paths reach the single
  `FileManager.attributesOfItem(atPath:)` call in `MediaPrep.fileSize(of:)`, and the category is
  required for that API even though only `.size` is read. This entry was once **missing
  entirely**, which is an **ITMS-91053 rejection at upload**, before a human ever opens the build.
  `DDA9.1` is deliberately absent: it is for DISPLAYING a file's timestamp to the person, which
  this app never does — it reads a size. `0A2A.1` is the third-party-SDK wrapper reason and may not
  be declared by an app. Verified in the ARCHIVE binaries, where the selector appears once on iOS
  and twice on macOS; the simulator build shows none, so it cannot be used to check this.
- The Share Extension has a manifest of its own, declaring `C617.1` alone (see the checklist).

Read a code's meaning from Apple's JSON, pairing each code with the content object it sits in —
the method under "Before the iOS archive is uploaded"; never from the order of the text.

Two disclosures sit alongside the label rather than inside it, and the privacy policy has to carry them.

First, the assistant. `[ai]` has been on at the live server since 1.2. A single `@ai` mention in the family chat or a group ships up to 30 days, 200 messages or 40,000 characters of that chat's transcript — other members' words, with display names and UTC timestamps — to the operator's Azure OpenAI resource while `families.ai_history` is on, which is its default and which only the owner can turn off. Nothing goes until the asking member has agreed on the consent screen (in the app since build 119's rejection), and the history is filtered per sender, so a member who declined keeps their words out of others' questions. Since 1.4 every question also carries the owner's instructions for the assistant, and while the owner has Use the family's facts on, the family's saved facts are embedded and the five closest go with a question. The label needs no new type for either: they are Other User Content, already declared.

Second, third-party destinations. Two are reached by default and cannot be switched off from the app: Apple and Google receive plaintext message bodies inside push payloads while `include_message_body` is true, and Google's public STUN server is the shipped default, so placing a call discloses the device's public address to it. Two more are on by default but are genuine user toggles in Settings (`SettingsView.swift:355/359`, `MacSettingsView.swift:97/101`): map previews fetch MapKit tiles from Apple, and link previews fetch metadata from whatever host a member linked to.

### Held until macOS ships

macOS is one platform on one app record, sharing the bundle id `me.nettrash.FamilyConnect` — never a second record and never a second bundle id. It is held for the first release, and these must land before it is added, so that nobody adds the platform by accident during the iOS submission:

- [x] **[code]** The entitlement key spelling is FIXED (2026-08-31). `FamilyConnect-macOS.entitlements` now declares `com.apple.developer.aps-environment`, which is the spelling both Mac profiles actually grant — the development profile with "development", the store profile with "production"; neither ever granted the iOS key. Verified in the PRODUCT, not the source: a signed Debug build now shows `"com.apple.developer.aps-environment" => "development"` under `codesign -d --entitlements - --xml`. **This does not yet license Variant B of the Mac copy** — that still needs one real alert push seen arriving at a quit Mac.
- [x] **[code]** "Save a copy" in the Mac attachment viewer is FIXED (2026-08-31, issue #8). The sandbox grant is now `com.apple.security.files.user-selected.read-write` — confirmed present in a signed build via `codesign -d --entitlements` — and the two `try?` calls that threw every failure away are a do/catch that raises an alert. The no-bytes path, which made the same button dead for a different reason, now says so too. **Still unverified by a click:** proving the write actually succeeds needs a signed, sandboxed run under the real bundle id, which shares preferences, Keychain and cache with the everyday app. One manual Save on your own build settles it.
- [x] **[code]** `ENABLE_HARDENED_RUNTIME` is SET, since 2026-09-02 (`9d606dfa`): `"ENABLE_HARDENED_RUNTIME[sdk=macosx*]" = YES` in all six configurations — the app's three and the Share Extension's three. Optional for the Mac App Store, mandatory for Developer ID notarisation.
- [x] **[code]** Mac screenshots, SHOT 2026-09-17 and unattended from now on: six at 2560x1600 in `ios/docs/screenshots/mac/` — `01-family-chat`, `02-thread`, `03-open-polls`, `04-board`, `05-family`, `06-settings`. The 1.0 names `02-board`, `03-family` and `04-settings` are gone; two numberings in one directory is how the wrong file gets uploaded (#55). `ios/scripts/capture-mac-screenshot.sh start` then `shots` does the whole set, and there is nothing to click: the app takes `-v1.showScreen` (DEBUG-only, `MacScreenshotRoute.swift`) and the script relaunches it once per screen. What that replaced, and why, is worth keeping:
  - **Navigation could not be automated from a terminal at all.** Clicking or typing into another app needs Accessibility permission (System Events answers -25211 without it), and macOS 14+ refuses even cross-app ACTIVATION from a background process, so `NSRunningApplication.activate()` and `open -b` both no-op. A launch argument per screen needs neither.
  - **The capture does not need the window in front of anybody.** `screencapture -l <window id>` copies a window's backing store, in colour, on another Space — but a window that has NEVER been displayed has no backing store, and the result is a transparent frame that composites into a blank blue rectangle. One shot came out that way. `ios/scripts/mac-shot-usable.py` now refuses a frame with fewer than 24 distinct colours, and `shot` tries every candidate window rather than the first.
  - **Every shot names the window it wants.** macOS restores windows across launches, so the Board window from one shot was still open during the next and `01-family-chat` came out as a picture of the board. The set passes an expected title per line, and `start` also sets `NSQuitAlwaysKeepsWindows false`.
  - **The store is isolated, so this runs while the real app is open.** A local build is not sandboxed, so SwiftData's default store is `~/Library/Application Support/default.store` for every bundle id alike; the script used to back that file up and restore it, which rolls back whatever the real app wrote and races its process. The app now takes `-v1.storeURL` (DEBUG-only) and `start` verifies both that the throwaway store appeared and that the build holds no handle on the real one. `HOME` cannot do this job: LaunchServices drops it, and Foundation reads the home directory from the user record anyway.
  - **No Keychain, either.** An unsigned build reading a Keychain item raises the ACL dialog, and every rebuild is a new binary, so an earlier "Always Allow" does not carry. That dialog can open on a Space nobody is looking at, and `SecItemCopyMatching` then blocks in `applicationDidFinishLaunching`: the app comes up with NO WINDOW and nothing says why. `start` mints a token and hands it over with `-v1.sessionToken` (DEBUG-only).
  - Uploading is still a separate, **[nettrash]**, step.
- [ ] **[nettrash]** Confirm in the console which App Store Connect fields are record-level (App Privacy, age rating) and which are per-platform (description, keywords, screenshots, what's new, submission), rather than assuming — an answer given for iOS may bind macOS.
- [ ] **[nettrash]** When the Mac description is written, it must drop CallKit, PushKit, Siri, in-chat camera capture, contact linking, *setting* a profile picture, and Leave Family. None of those exist on macOS, and a Mac that is not running is never woken for a call by design. Note the distinction on avatars: `InitialsAvatar` resolves through `AvatarStore` on both platforms and the Mac draws real server avatars (`MacSettingsView.swift:36`, `MacChatView.swift:281`, `MacFamilyView.swift:407`) — what the Mac's Profile section lacks is the picker to upload one, offering only Birthday and Change Password.

## Confirm before publishing

None of the following can be settled from this repository — each depends on the live server, a decision, or a device. Every one of them is load-bearing for a sentence above.

### Affecting the store copy

*Six things in the copy above depend on facts outside the repository and must be confirmed before it is published, not assumed:*

- *Calls: the deployed server must have `[calls] enabled` and `video_enabled` true, or the calls bullet describes buttons the customer will never see. Both default to true server-side, but the live config on fc.nettrash.me was not read. Check `turn_urls` / `turn_secret` in the same section while you are there — the relay sentence is written to hold whether or not one is configured, but if coturn is wired in, the media of a NAT-blocked call passes through our box and the privacy policy has to say so.*
- *Push: the deployed server must have `[push.apns]` configured with a key valid for this bundle id, or the notifications bullet and the lock-screen ringing describe nothing the customer will see. That is also why the closed-app notification sentence is scoped to the default server — a family's own server cannot push to the App Store build.*
- *A report about the owner escalates to the server's `support_contact`, which is commented out by default. If it is unset on fc.nettrash.me the app draws no escalation line at all, and that clause promises a path the customer cannot see. Set it before publishing.*
- *Contact-card and Favourites calling is iOS-only and correct as written. Siri is deliberately not mentioned: whether a call intent reaches the app on a fresh device without a Siri authorisation step has not been verified on hardware.*
- *The AI assistant has been on at fc.nettrash.me since 1.2. The Description still leaves it out, because only a server's operator can turn it on; since 1.4 What's New names the family's instructions and facts "where your server offers it". The privacy policy (nettrash-me repo) must say what an `@ai` mention, the owner's instructions and the facts send onward, and to whom.*
- *No retention figure appears above on purpose: `retention_days` defaults to 100 days but the live value was not checked. iPad is not claimed either — but not claiming it does not opt out of it, because the target ships device family 1,2 and the App Store page will advertise iPad regardless. Either drop iPad from the target for this submission or open the app on one first; there is no size-class-adaptive layout, so an iPad shows a stretched iPhone screen.*

### Affecting the TestFlight texts

- **The upload must come from the FamilyConnect-nettrash scheme (Release-nettrash).** Only that configuration compiles in `FC_DEFAULT_SERVER_URL = https://fc.nettrash.me`; a plain FamilyConnect/Release archive ships it empty and opens on the server screen, which falsifies "the build is already pointed at our server" and the whole GETTING IN group. Both schemes bumped the build number to 103, so the number does not tell you which one it was.
- **Calls must be on at fc.nettrash.me.** Both texts promise voice and video; the buttons are gated on `calls_enabled` and `video_calls_enabled` from `GET /me`. If either is off on the live box, the Calls group is untestable and the promise is false.
- **TURN wiring — the relay sentence depends on it (issue #18).** coturn 4.6.1 is deployed and healthy on the box, but `handlers_call.rs` only emits a TURN entry when `[calls] turn_urls` is non-empty, and a `turn_secret` that does not byte-match coturn's `static-auth-secret` fails silently at allocate time. Check both. If `turn_urls` is empty the relay sentence is FALSE — with no relay a call that cannot connect directly simply fails (`config.rs`, `turn_urls`). Either wire TURN and place one real relayed call, or delete "Where a direct path is blocked, our relay carries the stream instead" from the beta description. Never restore an unconditional "the call never touches the server".
- **APNs environment (issue #18) — this decides whether the NOTIFICATIONS group works at all.** If `[push.apns] environment` is "sandbox", every alert push to a TestFlight build returns BadDeviceToken, the server treats that as permanently dead and deletes the device row, and PushRegistrar only re-POSTs when the OS token changes — so the tester never gets another push without reinstalling. Confirm `environment = "production"` and `bundle_id = "me.nettrash.FamilyConnect"`, and send one real alert push and one VoIP push to a TestFlight build before inviting anybody.
- **Mac push (issue #7) — the entitlement is FIXED as of 2026-08-31**, renamed to `com.apple.developer.aps-environment` and confirmed present in a signed build. The tester note saying a quit Mac receives nothing is therefore about the OLD build (100) and should be dropped from any build cut after this change — but only once one real push has been seen arriving, because the entitlement alone does not prove delivery. The "rings" half stays true either way: there is no PushKit on macOS and a Mac is never woken for a call.
- **The AI assistant is not mentioned anywhere above.** It has been on at fc.nettrash.me since 1.2, and the clients show `@ai` only where the server reports an assistant. Testers meet the consent screen in the app, which names the processor and everything that travels. Neither text has a paragraph for it; if one is added, it must say that an `@ai` mention in the family chat or a group sends other members' words to the operator's Azure OpenAI while `ai_history` is on (its default), and that since 1.4 the owner's instructions go with every question and, with the facts switch on, the closest of the family's facts.
- **Retention.** The server sweeps messages *and their photos, videos, voice notes and files* older than `retention_days` (default 100). Check the live value; if it is not 0, testers should be told their history has an expiry date, because nothing in the app says so.
- **Siri and Apple Watch.** The Contacts sentence deliberately claims only the contact card. No code requests Siri authorisation, and whether the call intents reach the app unprompted is unverified. Watch answering is standard CallKit behaviour but nothing here covers it — no entitlement, no test — and the shipping build logs and discards every `CXTransaction` error with no completion, so a refused `CXStartCallAction` leaves the in-app Hang Up dead. Verify on a real device and a paired Watch before either claim goes into the text.
- **Voice/video wording.** `docs/protocol.md:1315` and `CallManager.swift:6` still say "voice only"/"audio only". Both are stale against `protocol.md:1481` and the shipping code; correct them in the authoritative doc before anything quotes it.

---

# macOS

macOS is a **platform on this same App Store record and the same bundle id** — never a second
record. Description, keywords, screenshots and what's-new are per-platform and are written below;
the App Privacy answers and the age rating are record-level and are already filed from the iOS
side, so they are not repeated here.

**The Mac is not the iPhone app made wide.** It is a native AppKit/SwiftUI build (not Catalyst)
with its own sidebar layout, per-conversation windows, a board window and a call window. Three
things the iOS copy says are false here and must never appear in Mac copy: taking a photo or video
inside a chat, anything about CallKit, Siri, contact-card calling or the lock screen, and
notifications arriving while the app is closed.

**A quit Mac receives nothing — in every build shipped so far.** Verified against every signed
macOS archive in `~/Library/Developer/Xcode/Archives`: none carries an `aps-environment` key in
either spelling, so those binaries have no push entitlement and macOS never issued them a device
token. **The cause is fixed as of 2026-08-31** (issue #7): the entitlement is renamed to the macOS
spelling `com.apple.developer.aps-environment` and now survives signing, confirmed in the product.

On 2026-10-08 a push WAS watched arriving at a quit Mac, and the copy below now says so — Variant B
of the checklist, rewritten for 1.2: a quit Mac is notified (who wrote, never what, since #84) but is
never rung, and closing the window leaves the app running in the menu bar (#80).

Separately, and by protocol design, a Mac is never woken for a CALL. No entitlement changes that,
so every sentence about ringing stays true whichever variant ships.

### macOS Subtitle (29/30 chars)

Private chat, your own server

*The same string as iOS, on purpose. The subtitle is per-platform, but the Mac-specific angle —
sidebar, windows of their own — does not survive a 30-character cut without becoming cryptic,
and "Mac" is left out here for the same reason it is left out of the keywords: every app on this
store is a Mac app. The iOS notes about what must never appear apply unchanged, as does the
keyword-overlap consequence: dropping "private", "chat" and "server" leaves
`messenger,self-hosted,calls,video,voice,photos,relatives,grandparents,desktop` at 77 characters.*

### macOS Promotional Text (167/170 chars)

A private messenger for one family, native on the Mac: chats and groups in a sidebar or their own windows, photos, voice messages and calls. On our server or your own.

*1.3, 2026-11-05: groups in, "voice notes" → "voice messages" (round video ones are messages
too). Promotional text changes without a review, so this can be pasted before the version is.*

### macOS What's New in 1.4 (2183/4000 chars)

YOUR FAMILY'S OWN ASSISTANT. Where your server offers it, the family's owner can now give the assistant instructions — its tone, what it is for, what it should not do — in the Family window, and every member can read them there. The family can also keep facts for it to know. They are off until the owner turns on Use the family's facts, and the owner chooses who may add them. Family Facts lists each one with who added it and when; add one there, or with Add to Family Facts on a message of your own. Whoever added a fact, or the owner, can remove it.

SAVE ANY ATTACHMENT. Every photo, video, recording and file can now be saved, from the viewer or the message's menu. Save… suggests a name — the file's own, or its kind and when it was sent — and then offers Show in Finder; Share… sends it on. In the viewer, ⌘S saves the picture.

REACTIONS. Choosing a reaction now has a search, by the emoji's names in every language the app speaks. The quick row adds the emoji you used last and up to three you use most, counted on your Mac, and hovering over a reaction shows who reacted.

SHORTCUTS. The Shortcuts app now has Send a Message and Send an Attachment, to a member or the family chat, so a shortcut can send on a schedule. A send that fails shows in the chat with Retry.

COPY IMAGE. In the viewer, Copy Image copies a received photo without downloading it again.

FAMILY IS A WINDOW. Family now opens in a window of its own that you can make larger, like the Board. New Chat is ⌘N and the Board ⇧⌘B, and Remove from Family asks first. Settings is in four panes, and a chat you open is ready to type into.

WHEN A CALL DROPS. A voice call that drops, rather than one somebody ends, now plays three short falling notes once, so you hear that the call is gone even when you are not looking at the screen.

SCREENS THAT SAY WHAT HAPPENED. A refused edit, block, report, vote or reaction now says why, in your language, and keeps what you typed. A board note that fails to save keeps its text, a chat or a board that could not be read says so, with Retry, instead of looking empty, and a thread's messages have the chat's menu.

FIXED. Closing the main window could crash the app.

*The Mac's own, written on 2026-12-22 with the iOS field: the same assistant, reactions, Shortcuts,
Copy Image and dropped-call paragraphs (the cue added on 2026-12-24, as on iOS), with what the Mac
does differently — instructions and facts in the Family window (`MacFamilyView`'s "Family Facts"
section, Manage…), #183 Save… and Share… with Saved and Show in Finder (`MacAttachmentExport`),
#134's hover over a reaction — and what only the Mac gained: #137 m13's Family window and m8's ⌘N /
⇧⌘B (`MacFileCommands`, the Board scene's shortcut), #213's confirmed Remove from Family, #257's
four Settings panes and a chat ready to type into, #149's crash on closing the main window. Nothing
here may claim a quit Mac is rung. If 1.3 never went out on the Mac, paste the 1.3 text below this
one as well.*

### macOS What's New in 1.3 (2308/4000 chars)

*History: the 1.3 field, superseded by 1.4 above and kept as written — paste it only where the 1.4 note says to.*

GROUPS. Start a chat for part of your family with New Group in the toolbar: give it a name and choose who is in it. Only its members see it, and it does what the family chat does — photos, polls, threads, stickers, voice and video messages. Whoever started it can rename it, add or remove people, or delete it; anyone can leave.

SEVERAL FAMILIES. One account can now belong to more than one family — your parents' and your own, say. Start a family of your own or join another with its invite code from Settings, and switch between them with the family menu at the top of the sidebar. An owner can invite members of their other families, who accept or decline.

FAMILY HOSTING. On our server, starting a new family now takes its owner's Family Hosting subscription, monthly or yearly — one purchase for iPhone, iPad and Mac. Families already here stay free, members never pay, and a family on your own server needs none.

NEW LINES YOUR WAY. Return sends; Return with Shift, Option, Command or Control starts a new line, whichever one your hands learned elsewhere.

CAPITAL LETTERS. A sentence you type now starts with a capital letter, as on a phone, while "Capitalize words automatically" is on in your Mac's keyboard settings.

FORMULAS, DIAGRAMS AND GRAPHS. Write maths between $ signs, or put a diagram or a graph in a code block tagged math, mermaid, dot or plot, and it is drawn right in the message, for everyone.

EMOJI AS YOU TYPE. :) becomes 😊 and :fire: becomes 🔥 as you type; Delete straight after puts back what you typed.

ANIMATIONS. A GIF or animated WebP you send plays in the chat as a short silent loop, and animated stickers now move in the sticker panel and the family's pack too. With Reduce Motion on, they hold still.

MORE ROOM. The sticker button now sits inside the message box, and in a wide window a conversation uses more of it.

ONE WINDOW. Clicking a notification brings forward the window you have open, showing that chat, instead of opening another.

QUICKER. A chat with many new messages opens faster, and animated stickers scroll smoothly.

STORED ENCRYPTED. On our server, what your family sends is now stored encrypted, so a backup or a copy of its disk opens nothing without the server's key. It is still not end-to-end encryption: the server can read what it stores.

*The Mac's own, written on 2026-11-04 with the iOS field: the same features, plus what only the
Mac gained — #95 `NewLineKeys` (any of ⇧ ⌥ ⌘ ⌃ with Return), #97's desktop capitalisation (the
Mac follows the system's "Capitalize words automatically"), #93 one main window per notification
click (docs/mac-menu-bar-2026-10-07.md) — and without the phone's Recents, silent-switch and iPad
lines. New Group is the toolbar's (`MacChatView`), the switcher the menu in the chat list's header.
Nothing here may claim a quit Mac is rung. If 1.2 never went out on the Mac, paste the 1.2 text
below this one as well.*

### macOS What's New in 1.2 (1957/4000 chars)

*History: the 1.2 field, superseded by 1.3 above and kept as written — paste it only where the 1.3 note says to.*

IN THE MENU BAR. Closing the window no longer closes the conversation: Family keeps running as an icon in the menu bar, so messages and calls still reach you, and the Dock icon appears only while a window is open. Click the icon to bring the window back, right-click it for Settings and Quit, or press Control-Option-Command-F from any app. Open at Login starts it in the menu bar. Settings, Menu Bar, switches each of these.

NOTIFICATIONS. A notification says who wrote, never what, and a new board note now gets one too. Settings, Notifications, has "Tell me when a message arrives", and tells you when macOS is hiding Family's notifications, with a button to fix it. Notifications that arrive while the app is quit are written in the language you use the app in.

VOICE AND VIDEO MESSAGES. With nothing typed, the Send button is a microphone: click it to record a voice message hands-free, stop to listen back, then send or delete it. Voice messages show their waveform, play at 1×, 1.5× or 2×, and mark the ones you have not heard yet. Video messages are short round videos recorded with your camera and played right in the chat.

FAMILY STICKERS. Your family now has a sticker pack of its own. Anyone in the family can add a picture to it, and the sticker button in every chat sends one with a single click. Stickers are drawn without a bubble, and animated ones move. Manage the pack from Family in the toolbar; whoever added a sticker, or the family owner, can remove it.

A TIDIER PAPERCLIP. The attachment menu lists the same things in the same order as every other Family Connect app, and gains Photo or Video, straight from your Photos library.

SMALLER VIDEOS AND SOUND FILES. A video you send is brought down to 720p at 30 frames a second before it goes up, and HDR is converted to standard range; preparing can be cancelled. AIFF and FLAC files now arrive as audio that plays in the chat, and WAV files and high-bitrate MP3s are made smaller.

*The Mac's own, rewritten on 2026-10-08 with the iOS field (issues #58, #74, #79, #80, #82, #84, #78). The pack is managed from a
sheet of its own, opened from the Family sheet the toolbar's Family button shows (`MacFamilyView`,
"Family Stickers" → Manage…), and the Cancel is in `MacConversationView`. The assistant is left out
for the iOS reason, which takes the Mac's one assistant fix with it: Draw a backdrop now reads
"Drawing…" and ignores a second click (`MacBoardView`). Stickers need the 1.2 server on
fc.nettrash.me, as on iOS. Nothing here may claim a quit Mac is notified or rung. If 1.1 never went
out on the Mac, paste the 1.1 text below this one: the two together are 2037 characters.*

### macOS What's New in 1.1 (1151/4000 chars)

*History: the 1.1 field, superseded by 1.2 above and kept as written — paste it only where the 1.2 note says to.*

THREADS. A reply chain opens in its own place, so a side conversation stops burying the family chat.

MENTIONS. Type @ and pick a member: their name lands in the message, and they are told whether or not they had the chat open.

THE BOARD, AT LAST COMPLETE ON THE MAC. Pin photos and add events here too — both were iPhone-only before. See who is going to an event and put it in your calendar, keep a task list the whole family ticks off, and scroll the board once it fills up.

OPEN POLLS, IN ONE PLACE. Every poll still waiting for an answer, without hunting back through the chat for it.

UPLOADS THAT FINISH THEMSELVES. A photo or a long video keeps uploading after you leave the window, and carries on while the app is in the background.

UNREAD COUNTS THAT AGREE. What you have read on one device is read on the others.

SETTINGS WHERE A MAC KEEPS IT. Settings is a window of its own now, and opens from the App menu or Command-comma like any other Mac app — as well as from the toolbar.

FIXES. Changing your password no longer draws a dialog that spills out of its own window, and a photo on the board is no longer cut off at the wrong height.

*The Mac's own, and it leads with what was MISSING rather than what is new everywhere: the board
could not pin a photo or add an event on macOS at all (issue #69), and the change-password sheet
drew outside its window (#67). Both are fixed, and both are what a Mac customer who tried 1.0
noticed. Nothing here may claim a quit Mac is notified or rung — see the variants in the Mac
checklist below.*

### macOS Description (4000/4000 chars)

Family Connect is a private messenger for one family and nobody else — no feed, no discovery, no directory of users. The only people who can reach you are the ones your family's owner let in.

On the Mac it is a Mac app, not a phone screen made wide: conversations in a sidebar beside the one you are reading, any opened in a window of its own, a window each for the board and a call, and a menu bar icon that keeps listening with every window closed.

It works out of the box: install, pick a username — no email, no phone number — then start your family and become its owner, or join one free with an invite code. The owner decides whether that code admits people instantly, needs approval, or admits nobody, and can rotate it, cap the membership, or remove someone.

What makes Family Connect different is where your messages live. No vendor cloud: every installation talks to one Family Connect server. Out of the box that is our default server — and on it, we hold your family's messages and files. But the server software is free and open source (MIT, Rust), and "Change server" on the sign-in screen points the app at any other. Put it on your own hardware and your conversations exist in exactly two places: your server and your family's devices.

On our server, a new family needs its owner's Family Hosting subscription, monthly or yearly, renewing until cancelled in your App Store account. Members never pay, and your own server needs none. Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/

Day to day it works like any modern messenger:

- One shared chat for the whole family, groups for part of it, and a one-to-one chat with any member
- One account in several families — your parents' and your own
- Photos, videos, files, stickers, and voice and round video messages — up to ten on a message; photos become one album in its own window
- One-to-one voice and video calls, in their own window
- Your location sent once, drawn on a map, only when you choose — never continuously, never in the background
- Polls in the family chat, with every open one a click away; a board anyone can move of notes, photos, events with who is going, and task lists
- Replies, threads, @mentions, editing, reactions from hundreds of emoji, and formulas, diagrams and graphs drawn in the message
- Typing indicators, one-to-one read receipts, and unread counts that agree on every device
- History kept on the Mac, readable offline
- Report a message or a member to your family's owner, who can remove them — a report about the owner goes to whoever runs the server
- Block anyone: their messages fold behind a row you can click, their chat leaves your list, their calls never reach you
- Eight languages, Serbian in both alphabets

No ads, analytics, tracking or crash reporting. Third-party code is open source only: WebRTC for calls, and KaTeX, Mermaid and Graphviz for formulas and diagrams.

And the honest limits. A Mac rings for a call only while the app is running — closing the window leaves it listening in the menu bar — and a quit Mac's notifications say who wrote, never what. This is not end-to-end encryption, and we will not imply it is: messages and attachments travel encrypted to the server your family chose — plain http only for a server on your own network — and whoever runs it can read them. Calls are different: picture and sound go straight between the two devices wherever the network allows; where it does not, the call connects only if your server's operator runs a relay, which forwards it encrypted and cannot read it. Some things reach past your server: the map under a shared location and link previews, both switchable in Settings, and a public STUN server asked for your address on a call. There is no message search yet, and how long old messages are kept is the server operator's setting.

If you want your family's conversations off big-tech servers — and, when you are ready, on hardware you own — this is what Family Connect is for.

*1.4, 2026-12-22: the same one-sentence change as iOS — the third-party code now names KaTeX,
Mermaid and Graphviz beside WebRTC — which lands this field on EXACTLY 4000: any later addition
needs a cut first. "A window each for the board and a call" is still true, though since 1.4 the
family has a window too; there was no room to say so.*

*1.3, 2026-11-04: groups, several families and the formulas, diagrams and graphs went into the
list, paid for in wording only — "There is no vendor cloud" became "No vendor cloud", "the default
server we operate" became "our default server", and the album and reply lines lost their asides.
No guideline answer was touched.*

### macOS Keywords (97/100 chars)

chat,messenger,private,self-hosted,server,calls,video,voice,photos,relatives,grandparents,desktop

*("family" and "connect" are left out for the same reason as on iOS — the app name carries them, and if the record is named "Family" rather than "Family Connect", "connect" belongs here in place of "desktop". The iOS list's "group" is dropped: on a Mac the search that matters is for a desktop messenger, and there are no group calls to index. "mac" is deliberately absent — every app in this store is a Mac app, so the word buys nothing. "kids" stays out on both platforms: a keyword implying a child audience invites a Guideline 1.3 and age-rating question this app cannot answer.)*

## macOS — Notes for App Review (paste verbatim — 3943 as written, 3984 with the placeholders filled / 4000)

DEMO SERVER: [DEMO_SERVER_URL] — compiled in, online throughout.

DEMO ACCOUNTS.
- Owner: [DEMO_USER] / [DEMO_PASS]. Owns the seeded reviewer family, with a 1:1 chat.
- Second: [DEMO_USER_2] / [DEMO_PASS_2], same family, on a second Mac: typing, receipts, a call.
- Expired subscription: [EXPIRED_USER] / [EXPIRED_PASS].
- Invite code [INVITE_CODE]. Support [SUPPORT_EMAIL].

NEW IN 1.4. Family (toolbar) is now a window, with the assistant's instructions and facts.

SUBSCRIPTION (3.1.2). As [EXPIRED_USER], Renew (banner or Settings) opens the purchase screen; buy in Sandbox.

WHAT IT IS. A native macOS 14+ build (named Family), not Catalyst; same app and bundle id as iOS.

CONTACT IS CONTAINED (guideline 1.2). No public feed, discovery, directory or user search. Registration is open (username, name, password; no email or phone), but an account in no family can start nothing: one-to-one chats, reports, blocks and calls are refused server-side unless both share a family. The only ways in are creating a family or an 8-character invite code; a new family defaults to "Need approval", so the owner admits each member, may rotate the code, cap it, close joining or remove anyone.

REPORT AND BLOCK. Right-click a message, or a member's row in the Family window → "Safety". Four fixed reasons. The moderator is the family owner: reports arrive there, under Reports, and push them. A report naming the owner is never listed to them: the Report sheet shows [SUPPORT_EMAIL], which we monitor.

DELETE ACCOUNT (5.1.1(v)). Settings (toolbar) → last section, beside Log Out. It asks for the password and a confirmation, then runs at once, irreversibly, erasing the username, display name, password, avatar, birthday and every token; it flags a live subscription. One-to-one chats go for both people; family-chat messages, notes and reactions stay as "Deleted account".

NOT END-TO-END ENCRYPTED, nor claimed to be. Message text, photos, files and locations are readable by the chosen server's operator — on the default server, the developer. Call media (DTLS-SRTP) is peer to peer, or relayed by our server still encrypted.

com.apple.security.network.server. Calls are peer to peer: WebRTC binds UDP sockets that receive the far side's ICE checks and media — inbound traffic the sandbox counts as serving, so network.client alone leaves calls unconnected. Nothing else uses it: no listening port, no embedded server, no Bonjour.

AI ASSISTANT — CONSENT (5.1.1(i), 5.1.2(i)). The optional assistant is the only feature sending anything to third parties: [AI_PROCESSOR], and the lookup services its screen names (web search, Open-Meteo, Wikipedia). Before a member's first message reaches it, that screen names each recipient and all that travels — the message; in the family chat or a group only an @ai message, with the last 30 days / 200 messages (others' words, names, times) while history is on; a photo only when attached and allowed; a recording's sound only when its text is asked for (another member's only with the owner's switch and their consent); to lookups only the short query the assistant writes, after a second agreement. Every question also carries the owner's instructions. The screen now adds: "While the family owner has Use the family's facts turned on, the facts your family saved are also sent to [AI_PROCESSOR], and the ones closest to your question go with it." Off by default; each fact is embedded there once, each question too, and the 5 closest go with it. Nothing is sent until "I Agree", the server refuses (403) until then, and Settings → Assistant withdraws it, for the facts they added too. [DEMO_USER] has NOT agreed, so it appears on its first message. Policy: nettrash.me/appstore/familyconnect/privacy.html

CALLS NEED THE APP RUNNING. With its windows closed Family stays in the menu bar and still rings; a quit Mac gets message notifications but is never rung. On one Wi-Fi, allow Local Network access.

*DONE 2026-12-22 for 1.4, as on iOS: NEW IN 1.4, the AI paragraph's instructions and facts with
the consent line verbatim, and Family a window, not a sheet (#246), in NEW IN 1.4 and REPORT AND
BLOCK. Paid for, never from a guideline answer or the network.server paragraph: the 1.3 lines
(NEW IN 1.3, the subscription's banner and new-family sentences, the expired account's
explanation), the owner's seeded-content list (the iOS checklist has it), WHAT IT IS's toolbar list,
and shorter wording in DEMO ACCOUNTS, DELETE ACCOUNT, NOT END-TO-END and CALLS NEED THE APP
RUNNING, which lost "who wrote, never what" (the Description keeps it). `[AI_PROCESSOR]` appears
TWICE here too.*

## macOS — Reviewer walkthrough (supporting detail — not pasted into App Store Connect)

These notes are for the reviewer's own use and for the developer's records. Do not paste this
part into App Store Connect; the block above is the whole submission field.

macOS is a **platform on the same app record** as iOS, sharing the bundle id
`me.nettrash.FamilyConnect` — never a second record, never a second bundle id. Description,
keywords, screenshots, what's-new and the submission itself are per-platform; the App Privacy
answers and the age rating are record-level and were filed from the iOS side, so nothing below
re-answers them. The Mac build is one Xcode target with `SUPPORTS_MACCATALYST = NO`: a native
AppKit/SwiftUI app, not a stretched port.

### What the Mac window actually looks like

A `NavigationSplitView`: conversations in the sidebar, the selected thread in the detail pane,
the family chat first. Right-click a conversation → **Open in New Window** gives that thread a
window of its own, with the same toolbar call buttons. The window toolbar carries **Board**,
**New Group**, **Family** and **Settings**, in that order, plus a **Return to Call** button that
appears only while a call is in progress. More windows open on demand: the **Board** (one per
family, so a single window; also Window ▸ Board, **⇧⌘B**), **Family** (a window of its own since
1.4, #246 — it was a sheet that could not be resized) and the **attachment viewer**. The File
menu has **New Chat ⌘N**, **New Group ⇧⌘N** and **New Window ⌥⌘N**.

Three navigation facts worth stating before a reviewer hunts for them: **Settings is a window of
its own** — the toolbar's Settings button, the App menu's **Settings…** item and **⌘,** all open
the same one, which is a 1.1 change (it was a sheet in 1.0, and every note in this file that said
those two doors were dead has been corrected; `FamilyConnectApp.swift`'s `Settings` scene, added
2026-09-02, is what macOS builds the menu item from); **owner tools are not on the toolbar** —
join requests, the invite code with Copy and Rotate, the join policy, the member cap, per-member
birthday, password reset, remove from family, the Reports inbox and, for the owner, the
assistant's instructions and facts switch are all sections of the **Family** window; and there is
**no message search**, on either platform.

### Step by step

1. **Launch and sign in.** The build is pre-pointed at [DEMO_SERVER_URL], so the sign-in screen
   appears immediately. Sign in as `[DEMO_USER]`, or register (username, display name, password)
   and join the reviewer family with `[INVITE_CODE]`.
2. **The notification prompt can come earlier than on iOS.** If a session token is already in the
   Keychain, the Mac asks at launch, before anything is on screen; a first run with no stored
   session waits and asks at the end of the first successful sync, in context. Both are the same
   alert/sound/badge request, and a refusal is remembered.
3. **Media, through the paperclip.** The paperclip menu offers, in three groups: **Photo or
   Video…** (the system photo picker, straight from the Photos library, since 1.2), **File…** and
   **Paste**; **Record Voice Message** and **Record Video Message**; and **Ask the Assistant**
   (the family chat or a group, where the server has an assistant), **Location** and, in the
   family chat or a group, **Poll…**. "File…" is a plain `NSOpenPanel` with no type restriction
   and multiple selection — the kind of each attachment is decided from the file itself. ⌘V works
   too, and so does dropping files from the Finder onto the window. Up to ten attachments a
   message, 100 MB each; whatever is typed becomes their caption, and nothing leaves until Send.
   Several photos draw as one album card: **click it once** to open the viewer window — the
   toolbar arrows and the ← → keys page through it, **Copy Image** copies a received photo,
   **Save…** (⌘S) opens a save panel with the name the app suggests and then offers **Show in
   Finder**, and **Share…** hands off to the standard macOS share menu (`NSSharingServicePicker`).
   A message's right-click menu has the same Save… and Share…. Double-clicking a bubble adds a
   heart reaction rather than opening anything.
4. **A voice message.** Paperclip → **Record Voice Message**. First use raises the microphone prompt:
   *"Voice calls and voice messages use the microphone, and a video you shoot in a chat records
   sound with it. Family never listens outside a call, a recording or the camera."* A strip in the
   composer shows elapsed time with Cancel and Stop; the sent note plays and scrubs inside the
   bubble. The sandbox carries `device.audio-input` — without it a Mac records silence rather than
   being refused, so a silent note would be a signing problem, not a microphone one.
5. **A poll.** Paperclip → **Poll**, **in the family chat only**. The item is not drawn in a
   one-to-one chat and the server refuses one there on purpose (`invalid_poll`), so its absence
   is not a bug. Two to ten options, fixed once sent; anyone may vote and retract; the author may
   close it once, one way.
6. **A shared location.** Paperclip → **Location** raises the macOS location prompt: *"Sharing your
   location sends where you are to your family, once, when you choose to. Family never follows you
   and never sends your location on its own."* One fix, 20-second timeout, then it stops — there is
   no live, continuous or background location anywhere in the app. The result draws as a map pin;
   map previews can be switched off in Settings, after which the bubble shows pin and label and
   opens the Maps app on a click. A denial is reported in the composer and points at System
   Settings; a Mac with Wi-Fi scanning off may simply fail to get a fix, which reports the same way.
7. **The Share Extension.** It ships on macOS from the same source file as the iOS one. In Finder,
   Preview or Photos choose Share → **Family**: it stages up to ten items into the app group,
   opens the app over `familyconnect://share`, and the app asks **which chat** they belong in
   before putting them in that chat's composer — nothing is sent until Send, and dismissing the
   picker discards them. The extension asks for no permissions of its own and is on screen for
   under a second. If **Family** is not in the Share menu, the app has not been registered yet:
   move it to /Applications, or enable it under System Settings → General → Login Items &
   Extensions → Sharing.
8. **Two machines.** Sign `[DEMO_USER_2]` in on a second Mac. Typing indicators appear in both
   kinds of chat. Read receipts — clock, single tick, tinted double tick — are drawn **only in
   one-to-one chats, never in the family chat**, so please do not test receipts there. A chat is
   marked read conservatively: its window must be frontmost and the newest message on screen, which
   is also why a Mac launched at login behind other windows does not silently clear a badge.
9. **A call, between the two Macs.** Open the one-to-one chat; **Call** and **Video Call** sit in
   that conversation's own toolbar, so they ride along into a detached window. The video button
   appears only while the server's separate video switch is on; both are on for the review period.
   Calls are strictly one-to-one, one at a time — there is no group or conference call — and a
   call's kind is fixed when it is placed. Placing or answering raises the microphone prompt above;
   a video call also raises the camera prompt, and refusing the camera proceeds camera-off rather
   than ending the call. The call gets its own window; **closing that window does not hang up**,
   and Return to Call in the main toolbar brings it back with the video surfaces re-attached.
   **Both Macs must have the app running** — see below. On a shared Wi-Fi network, macOS raises the
   Local Network prompt: *"A voice call connects directly between your devices. On a shared Wi-Fi
   network that direct connection is a local one, and this permission is what allows it; without it
   calls between devices on the same network cannot connect."* If it is refused, the call does not
   fail loudly — it simply never connects, and the refusal is remembered per app, so the signature
   is "works between two networks, stalls on the same one".

10. **What 1.1 added, all of it on the Mac.** Answer any message and its root grows an
    **"N replies"** affordance; clicking that opens the chain as a sheet, whose composer answers
    the ROOT whatever row was being read. Type **@** in the composer to mention a member: the
    picker filters as you type, and the person is notified even with the chat already open. The
    **chart button** in a chat's toolbar lists every poll still waiting for an answer. In the
    **Board** window the toolbar now adds an **event** — date, place, who is going, **Add to
    Calendar** — and a **task list** anyone may tick, and photos can be pinned; all three were
    iPhone-only in 1.0 (#69). The seeded reviewer family carries one of each, so none of this
    needs setting up first.

### The assistant's consent screen on the Mac (guidelines 5.1.1(i), 5.1.2(i))

The same screen, the same server-side refusal and the same withdrawal as on iOS — read "The
assistant, and the consent it asks for" above for what it says and why the server holds the
answer. Only the doors differ. The bar sits above the composer in the conversation window, with
**Review…** on it; pressing Return or clicking Send raises the sheet instead of sending, and
the typed message stays in the field either way. The sheet is a fixed-size Mac sheet, because a
Mac sheet cannot be resized by the person reading it. Withdrawal is Settings (toolbar, or ⌘,)
→ **Assistant** → **Stop Sending My Messages**, beside the date they agreed.

**Instructions and facts (1.4)** work as on iOS — read "The family's own assistant: instructions
and facts" above for what goes where — and again only the doors differ. Everything is in the
**Family** window (toolbar Family): the owner's **Instructions for the assistant** and **Facts
for the assistant** sections (Use the family's facts, Who can add facts), a member's read-only
view of the instructions, and, for everyone, a **Family Facts** section whose **Manage…** opens
the list. **Add to Family Facts** is in the right-click menu of one's own message, in a chat and
in a thread.

Both apps share one account, so the answer follows the person and not the machine: agreeing on
the iPhone means the Mac stops asking, and withdrawing on the Mac stops the iPhone at its next
`/me` — which is step 1 of every resync, so within seconds rather than at the next launch.

### Safety and moderation on the Mac (guideline 1.2)

The containment above is the first line: content is confined to one family whose owner controls
admission, with no public surface to post to and no stranger to arrive from. On top of it, and
reachable in exactly two places on the Mac:

- **Report and Block from a message.** Right-click any message → **Safety** → "Report…" or
  "Block". Both sit one level down, behind Safety, exactly as on the phone. A hidden (blocked)
  row offers Report and Unblock and nothing else.
- **Report and Block from the roster.** Toolbar **Family** → right-click a member's row →
  **Safety**. Any member may block any other, the owner included. Four fixed reasons — spam,
  harassment, inappropriate, other — with no free-text field; a message report freezes a copy of
  the text as it was, so it survives an edit.
- **What Block does.** It hides that member's messages behind a row that reveals on one click,
  drops their one-to-one chat from the blocker's sidebar, suppresses their notifications, and
  stops them being callable by the blocker. The blocked person is not told and is not otherwise
  restricted: delivery is suppressed for the person who blocked, rather than pretending to
  silence someone else's machine.
- **The owner's inbox.** Toolbar Family → **Reports**, drawn even when empty, so an owner learns
  it exists before the first report arrives. Each row carries the reason, both names and the frozen
  text, with "Mark as handled", and a report also pushes the owner. Reports never say who blocked
  whom.
- **When the owner is the problem.** The moderator is the family owner, not the developer. A
  report naming the owner is stored, never listed to them and raises no push for them; the report
  sheet instead shows the server's published support contact, `[SUPPORT_EMAIL]` on the default
  server, monitored by us, and we can act on the account directly on that server.
- **The owner's other levers**, all in the same Family window: approve each join, rotate the invite
  code (the old one stops working at once), cap the number of members, set the policy to "Nobody"
  so a valid code is answered exactly as an invalid one, or remove a member from the family.

### Notifications and calls on macOS, exactly

This is the part most likely to be filed as a bug, so it is worth being precise about which half
is design and which half is not.

- **While the app is running, the Mac notifies.** The app holds its socket open and raises the
  banner itself, including when it is frontmost with a different conversation selected. Clicking
  a banner routes to the chat, the board or the join requests, as on the phone.
  *(2026-10-07, issue #84: the banner now follows the Windows client's rules — it says WHO wrote,
  "<Family> — <Sender>" over "New message" (or "New note" for a board note, now announced too),
  never the words; never for a blocked member or the assistant's answer to one; and Settings ▸
  Notifications has "Tell me when a message arrives", which also says when macOS has the app's
  notifications turned off or set to None — the silent Mac #84 was filed for.)*
- **A quit Mac receives nothing.** `FamilyConnect-macOS.entitlements:25` declares the iOS key
  spelling `aps-environment`; macOS wants `com.apple.developer.aps-environment`. The wrong key is
  **stripped at signing rather than rejected**, so the shipped Mac app carries no push entitlement
  and fails silently. That is a defect, and it is on the checklist — but it must be fixed before
  the Mac notes claim anything else, because a review note that promises push on a quit Mac
  describes something the reviewer cannot see.
- **A Mac is never woken to ring, and that is not the same defect.** The protocol does not wake a
  Mac for an incoming call (`docs/protocol.md`), and macOS has no CallKit and no PushKit for it to
  use anyway: there is no full-screen ringing, no lock-screen answer, no Phone-app Recents. A call
  rings on a Mac **only while the app is already running**, as a Notification Center alert with
  Answer and Decline buttons. No entitlement change alters this. The paste block therefore asks
  the reviewer to keep the app open and says plainly that a quit Mac not ringing is expected.
- **The Mac's Info.plist deliberately omits `UIBackgroundModes`.** `audio`/`voip` are iOS keys and
  shipping them in a Mac bundle is a validation risk; the Mac needs neither.

### Known Mac limitations we would rather state than have found

- **Not on macOS at all, and the Mac copy must never imply otherwise:** in-chat camera capture
  (the system camera; round video messages do use the camera), CallKit, PushKit, Siri, contact linking, calling from a contact card or
  Favourites, lock-screen ringing, Leave Family, and any way to *set* a profile picture — the Mac
  draws real avatars from the server, but its Profile section offers only Birthday and Change
  Password. Message search exists on neither platform.
- **Transport is not always HTTPS, by design.** The only ATS relaxation is `NSAllowsLocalNetworking`
  (`NSAllowsArbitraryLoads` is not used), so plain `http://` is accepted for loopback, RFC1918,
  link-local and `*.local` addresses — a self-hosted box on a home network — and any public host
  must be `https`, which the server-address screen enforces with a message. Pointing the Mac at a
  LAN server needs the same Local Network permission whose prompt text talks about calls.

> **Settle these before the Mac block above is pasted into App Store Connect.**
> - Fix `com.apple.developer.aps-environment` in `FamilyConnect-macOS.entitlements`, then re-read
>   the "PLEASE LEAVE THE APP OPEN" paragraph: the *ringing* half stays true either way, but the
>   *messages* half changes from "not woken" to "woken", and the text must match the build.
> - DONE: "Save…" works — `files.user-selected.read-write` since 2026-08-31 (#8), failures
>   raise an alert, and since 1.4 (#183) every attachment has Save… and Share…, in the viewer and
>   in a message's menu. The two limitations that stood below (Save… silent, hardened runtime
>   unset) are gone, and so is "Please do not test Save…" in step 3.
> - DONE: `ENABLE_HARDENED_RUNTIME` is set for macOS in all six configurations since 2026-09-02.
> - Provision the demo material on the live server and fill `[DEMO_SERVER_URL]`, `[DEMO_USER]`,
>   `[DEMO_PASS]`, `[DEMO_USER_2]`, `[DEMO_PASS_2]`, `[INVITE_CODE]`, `[SUPPORT_EMAIL]`, then
>   **re-count the block**: real values are longer than the placeholders, the current text is
>   3,930 of 4,000 characters, and App Store Connect truncates mid-sentence rather than refusing.
> - Confirm the same live-server facts the iOS notes depend on, because the Mac block repeats
>   them: `[calls] enabled` and `video_enabled` on; whether `turn_urls`/`turn_secret` are wired,
>   since with `turn_urls` empty a call that cannot go direct simply fails and the relay clause is
>   false; `support_contact` set, or the escalation line the Report sheet promises is drawn
>   nowhere. `[ai]` is answered — on since 1.2, the facts too for 1.4 — and the Mac inherits it.
> - Mac screenshots are done: SIX at 2560x1600 in `ios/docs/screenshots/mac/`, re-shot for 1.1 on
>   2026-09-17 by `ios/scripts/capture-mac-screenshot.sh start` then `shots`, which needs nobody to
>   click anything. It captures one window by id and never a region of the screen. The vibrancy
>   artefact the old note warned about is not in this set: the sheets are photographed over the
>   window's own dimmed content, and Settings is now a window of its own.

Both texts are counted and verified against the code. Here is the macOS section.

### macOS Beta App Description (TestFlight → Test Information)

Family Connect is a private messenger for one family, and this is the Mac build — a real Mac app, not the phone app in a small window. Conversations live in a sidebar, any of them opens in its own window, and the board and a call each get a window too.

It needs macOS 14 or later; in the Applications folder it is FamilyConnect, in the menu bar Family. The build is already pointed at our server, so there is nothing to set up: register a username, a display name and a password — no email, no phone number — then create a family, which makes you its owner, or join one with an invite code. If you run your own server, "Change server" on the sign-in screen points the app at it, including a plain http:// address on your own network.

Every family has one shared chat with everybody in it, at the top of the sidebar, plus one-to-one chats between any two members.

Read this first: a Mac is rung only while the app is running, and that is deliberate. Closing the window keeps Family running in the menu bar, so calls still reach it there; a quit Mac still gets message notifications — who wrote, never what — but never rings. While the app is up, a call arrives as a Notification Center alert with Answer and Decline.

In this build:

- Photos, videos and files — up to ten attachments on one message, each up to 100 MB on our server — from the Photos library or a file panel. The viewer opens in its own window, pages with the arrow keys, and shares onward through the Mac share menu.
- One-to-one voice and video calls, in their own window. Audio and video go straight between the two machines wherever the network allows; the server passes the signalling. Where a direct path is blocked, the call connects only through a relay on our server, which carries the stream encrypted and cannot read it. A call needs two machines and two people.
- Sharing where you are, once, as a map pin.
- Polls in the family chat, a board of sticker notes anyone can drag, reactions, replies, and editing your own messages.
- Sharing in from other apps: send photos or files to Family from any Mac share menu, pick the chat, and they wait there until you press Send.
- Read receipts in one-to-one chats, unread counts, typing indicators, and history kept on the Mac, so it opens to your chats with no network.
- Report and Block, under "Safety" in a message's menu and on a member's row in the Family window. The owner is the moderator and has a Reports inbox.
- New in 1.2: voice messages from the microphone in an empty message box, round video messages from the video button, a family sticker pack, the menu bar icon (close the window; Control-Option-Command-F brings it back), and Settings, Notifications.
- Nine languages: English, German, Spanish, French, Japanese, Russian, Serbian in both scripts, and Simplified Chinese.

Much of that needs a second person in your family: delivery, typing, read receipts, notifications, calls and blocking.

Deliberate on the Mac, so please don't file it: no camera for photos inside a chat (video messages use it); no way to set a profile picture, though avatars set elsewhere do show; and no message search on any platform. A call window offers Mute, camera on and off, and Hang Up: one camera and one system output, so no flip and no speaker button.

And this is not end-to-end encryption. Messages and files are stored on the server your family chose, which during the beta is ours.

No ads, no analytics, no tracking — so the only way we learn about a problem is you telling us. If anything is confusing, slow or broken, use TestFlight's "Send Beta Feedback" — a screenshot helps — or email us. Thank you for testing.

*(3,650 characters of the 4,000 limit by `count-appstore.py` on 2026-12-22, when 1.4 changed "Family sheet" to "Family window". Rewritten for 1.1 on 2026-09-17: a New-in-1.1 bullet, the stale "⌘, and the Settings item do nothing" sentence gone (1.1 gave Settings a window), the menu-bar name corrected to Family — only the bundle in Applications is FamilyConnect — and a dozen sentences tightened to pay for it. As written above — i.e. with the shipped-today notification paragraph. The post-entitlement-fix variant in the checklist below brings it to 3,842. Pairs with Feedback Email — set it to the support address.)*

*(macOS asks for notification permission earlier than iOS does: `MacAppDelegate.applicationDidFinishLaunching` calls `ensureRegistered()` at launch whenever a session token is already in the Keychain, so a returning tester sees the prompt before any family screen. That is why the What to Test text says so out loud.)*

### macOS — before this copy is filed

- [x] **[nettrash]** `[ai]` on fc.nettrash.me is RESOLVED: on since 1.2, with `[ai.embeddings]`
  (the family's facts) on for 1.4. The assistant is a visible control in the Mac build, drawn only
  when the server reports one configured. Both review-notes blocks describe it and its consent;
  since 1.4 both What's New fields name the instructions and facts "where your server offers
  it", while the Descriptions still leave the assistant out. The privacy policy carries the Azure
  OpenAI flow (it needs 1.4's instructions and facts, in the nettrash-me repo), and the App
  Privacy answers need no new type: the instructions and facts are Other User Content. An `@ai`
  mention in the family chat sends other members' recent transcript while
  `families.ai_history` is on, its default.
- [x] **[nettrash]** The `com.apple.developer.aps-environment` fix HAS landed and is verified in a signed binary, and on 2026-10-08 a real alert push was seen arriving at a QUIT Mac ("New message" — the Mac is pushed who, never what, since #84). The Mac copy now uses Variant B, rewritten for 1.2: the Description's honest limits, the Notes for App Review, the Beta App Description and What to Test all say a quit Mac is notified but never rung.
- [x] **[code]** DONE 2026-09-17, by re-shooting rather than retouching: the whole Mac set was
  taken again for 1.1 and neither complaint survives. The grey material bars are gone — a sheet is
  now photographed over the window's own dimmed content, and Settings is a window of its own, so
  there is no bar with nothing behind it to blur. The invite code on screen belongs to the
  disposable fixture, which is dropped and recreated on every seeding run, and the "Link Previews"
  row is not in frame at all. What the old item said, kept because it is why the set is shot this
  way:
  > `04-settings.png` carries the grey material bars **and** a "Link Previews" row bisected by the
  > footer. `03-family.png`'s bars render white, but it publishes the invite code `CR2WJQ2V` — a
  > local fixture code today, and harmless, but do not seed that same code on the review server.
- [ ] **[code]** The language claim is "eight languages in nine localisations" on both platforms:
  `sr` and `sr-Latn` are one language in two alphabets, which `docs/protocol.md:459` states
  outright. The old "nine languages" wording was wrong and has been corrected in both.

### macOS What to Test

Attachments, windows and calls have the most moving parts. Groups are ALONE, TWO TESTERS (a second person in your family) or TWO MACHINES (two Macs, a chat between them). Leave the app running for anything involving a call: a Mac is never rung when it is quit, and that is by design.

WINDOWS — ALONE. Right-click a conversation, "Open in New Window", then type in both: they must stay in step, and closing one must not disturb the other. Open the Board and the attachment viewer; page it with the arrow keys.

SENDING THINGS — ALONE, last line needs a partner. Ten attachments of mixed kinds on one message, ⌘-clicked in the file panel. A voice note — Cancel as well as Stop. Then Save… on an attachment, from the viewer or the message's menu: the name it suggests, the file where you pointed it, Show in Finder. Edit a message; the "edited" marker must reach a machine that was closed.

CALLS — TWO MACHINES, both with the app running. Voice and video from a one-to-one chat: mute, camera on and off, hang up from each side. Then answer and immediately send the app to the back; decline. On shared Wi-Fi the first call asks for Local Network permission — accept it, then deny it on the second Mac. Denying the camera must not end a video call; the microphone is the one that does.

LOSING THE NETWORK — ALONE. Wi-Fi off mid-send: a text bubble goes to Failed with click-to-retry — but an attachment never becomes a bubble; the composer says "Couldn't send that" and hands the files back. Cold start offline: cached chats open, not an error.

SAFETY — TWO TESTERS. Report and Block: under "Safety" in a message's menu, and on a member's row in the Family window. Blocking hides their family-chat messages behind "Hidden — blocked member" (one click reveals), drops your direct chat, and stops calls both ways — but differently: yours to them is refused, theirs to you never reaches you at all. Anything that reaches you is the leak. Report a message, then edit it: Reports must still show the original. Report the owner — they must never see it.

NOTIFICATIONS — TWO TESTERS. The prompt can come at launch, before you join a family; expected here. With the app behind other windows, and again with it quit, have your partner message you: a banner should say who wrote, never what, click through to that chat, and the menu bar count rises. Same for a call, with Answer and Decline on the alert. Owners: a join request and a report each raise one.

MENU BAR — TWO TESTERS. Close the main window: the app stays as a menu bar icon, no Dock icon. Click it for the window; right-click for Open, Settings, Quit. Control-Option-Command-F brings the window forward from any app, and again hides it. With the window closed your partner's message must still bring a banner and a call must still ring. Settings, Menu Bar: Keep Running off makes closing the window close it; Open at Login starts in the menu bar.

SHOULD NOT HAPPEN. No banner for the chat whose window is frontmost; reading a chat clears its badge, its banners and the menu bar count. The family chat never shows a double checkmark — read receipts are one-to-one only. Bringing the app forward must not by itself clear an unread count. A birthday must never notify anybody. Nothing should ask for camera, microphone or location outside a call, a recording or a location share, and never for Contacts. A ring reaching a fully quit Mac is worth reporting.

DELIBERATE, DON'T REPORT. A quit Mac never rings. No camera for photos in a chat (video messages use it). No profile picture to set, no message search, no group call, no Speaker button, no camera flip.

DELETE ACCOUNT — LAST, ON AN ACCOUNT YOU CAN LOSE. Settings (⌘,), beside Log Out: password, then immediate and irreversible. Afterwards: your one-to-one chat is gone for your partner too; your family-chat messages, board notes and reactions stay as "Deleted account".

*(2026-10-07, #80: the NEW IN 1.1 group gave its place to MENU BAR, and the two Dock counts became the menu bar count — the Dock icon now goes with the window. Rewritten for 1.1 on 2026-09-17: the NEW IN 1.1 group was added, the stale "⌘, and the Settings menu item do nothing" line removed (1.1 gave Settings a window), and GETTING IN dropped to pay for them — registering and the three join policies are covered by the review notes above and tested identically by the iPhone block, so it was the one group that could go.)*

*(Four groups above are written against the broken push entitlement and change wording if it is fixed: the intro's "a quit Mac gets nothing, and that is known", the NOTIFICATIONS heading's "APP RUNNING THROUGHOUT", the SHOULD NOT HAPPEN closer, and the first sentence of DELIBERATE. The checklist below says what each becomes.)*

### Mac pre-submission checklist

**Settled 2026-10-08: Variant B is in the copy** (a push was seen arriving at a quit Mac), rewritten for 1.2's menu bar and its who-never-what notifications. The two variants below are kept as the record of how that was decided. **Read this before pasting either text.** The Beta App Description's whole notification paragraph — and four lines of What to Test — describe the app as it is signed *today*, with a push entitlement that does not survive signing. If the first item below lands before the Mac build is cut, that copy stops being true and starts telling testers to ignore a feature that works. Both variants are written out here so that whoever ships knows which one they are pasting; nobody should be reconstructing the sentence from memory at the console.

**Variant A — ships as-is, `FamilyConnect-macOS.entitlements` still says `aps-environment`.** This is the paragraph already in the Description above, and the matching What to Test lines stand unchanged.

**Variant B — the entitlement is renamed to `com.apple.developer.aps-environment` *and* one real alert push has been seen arriving at a fully quit Mac.** Replace the Description's fourth paragraph with:

> Read this first: a Mac is never woken for an incoming call. That is deliberate and is not going to change — a call rings only while the app is running, and arrives as a Notification Center alert with Answer and Decline. Messages are different: a quit Mac does get a message notification, and clicking it opens the app on that chat. Please don't spend time trying to make a quit Mac ring.

That takes the Description to 3,842 characters. In What to Test, the four dependent lines become: the intro's clause → "Leave the app running for anything involving a *call*: a Mac is never rung when it is quit, and that is by design."; the NOTIFICATIONS heading → "TWO TESTERS" alone, with "quit the app fully and have your partner message you" added; the SHOULD NOT HAPPEN closer → deleted, since a banner on a quit Mac is then correct; and DELIBERATE's first sentence → "A quit Mac never rings." Do not ship Variant B on the strength of the rename alone — the wrong key is *stripped* at signing rather than rejected, so nothing fails loudly either way, and only a delivered push proves it.

Each item below is tagged **[code]** (a change in this repository) or **[nettrash]** (his App Store Connect account, his server, or his call), as in the iOS checklist.

- [x] **[code]** The entitlement rename is DONE and verified in a signed binary (2026-08-31), and since 2026-10-08 the copy uses **Variant B** (see the item above). Kept for the record — it said, before the push was seen: the second half of Variant B's condition — one real alert push arriving at a quit Mac — has not been observed, and the entitlement is necessary but not sufficient (the server also has to hold APNs credentials that work for this bundle id on the macOS platform row). Send one, then switch.
- [x] **[code]** "Save a copy" is fixed (issue #8): the read-write grant is in the signed binary and failures now surface as an alert instead of vanishing. The tester note asking whether Save really writes the file should become a plain "check Save a copy writes where you point it" once one manual save has been seen to work. DONE for 1.4: What to Test now asks for Save…, its suggested name and Show in Finder (#183).
- [x] **[code]** `ENABLE_HARDENED_RUNTIME` is SET: `"ENABLE_HARDENED_RUNTIME[sdk=macosx*]" = YES` in all six configurations of `project.pbxproj` (the app's and the Share Extension's) since 2026-09-02 — optional for a Mac App Store submission, mandatory the moment anything is distributed with Developer ID and notarised.
- [ ] **[nettrash]** Upload the six Mac screenshots from `ios/docs/screenshots/mac/` — `01-family-chat.png`, `02-thread.png`, `03-open-polls.png`, `04-board.png`, `05-family.png`, `06-settings.png`, all 2560x1600. THE OLD ITEM'S WORRIES ARE GONE: the grey material bars are not in this set, and the invite code on screen is the disposable fixture's. What follows is the superseded text, kept only so nobody re-files it — `01-family-chat.png`, `02-board.png`, `03-family.png`, `04-settings.png`, all 2560×1600, which is one of the sizes App Store Connect accepts for Mac. Two carry a known cosmetic flaw and should be looked at before they go up: in `03-family.png` and `04-settings.png` the sheet's material bars render as flat grey, because the capture takes the window alone and a vibrancy material with no backdrop behind it has nothing to blur. That is a capture artefact, not a bug in the app, but it is what a customer sees on the product page — either re-shoot those two over a desktop backdrop, or accept them knowingly.
- [ ] **[nettrash]** Confirm in App Store Connect which fields are **record-level** and which are **per-platform**, rather than assuming. macOS is a platform on the *same* app record, sharing the bundle id `me.nettrash.FamilyConnect` — never a second record and never a second bundle id. Description, keywords, screenshots, what's new and the submission itself are per-platform and must be written for the Mac; App Privacy and the age rating are record-level and were already filed from the iOS side, so an answer given there binds this one. Verify that split in the console before filling anything in, because a record-level field re-answered "for macOS" silently rewrites the iOS answer too.
- [ ] **[nettrash]** Cut the Mac archive from the **FamilyConnect-nettrash** scheme (Release-nettrash), for the same reason as iOS: only that configuration compiles in `FC_DEFAULT_SERVER_URL = https://fc.nettrash.me`. A plain FamilyConnect/Release archive opens on the server screen instead, which falsifies "the build is already pointed at our server" in the first paragraph of the Beta App Description and the whole GETTING IN group.
- [ ] **[code]** Before the Mac description is written, re-read the exclusion list: no CallKit, no PushKit, no Siri, no contact linking, no in-chat camera capture, no *setting* a profile picture, no Leave Family, no message search. (The list once said no photo-library picker and no Settings scene: the Mac has had Settings as a window since 1.1 and Photo or Video… since 1.2.) None of it exists on macOS, and none of the iOS listing copy is written to be true of this platform — the Mac description is a fresh text, not an edit of the iOS one.
- [ ] **[nettrash]** Answer the `com.apple.security.network.server` query in Resolution Center with the reply written out below, and paste the entitlement paragraph — already in the macOS Notes for App Review above — into App Review Information. The automated message asks for both, and the review does not proceed until it is answered. Do not resubmit with the entitlement removed instead: calls stop connecting and nothing reports why.

### The `com.apple.security.network.server` query (2026-09-04)

The Mac submission came back with an automated message, not a human rejection: the binary declares
`com.apple.security.network.server` and "does not appear to have matching functionality", so the
review cannot proceed until the entitlement is either removed or explained. It names no other
entitlement, and nothing else in the submission was faulted.

**Do not remove it.** It is load-bearing for calls, and the failure it would cause is the silent
kind this file keeps warning about. Call media is peer to peer: `WebRTCClient` gathers ICE
candidates by binding UDP sockets, and the far side's STUN connectivity checks — then the RTP
media itself — arrive on those sockets as traffic the app did not initiate. App Sandbox counts
that as *serving*, so `network.client` alone is not enough; without the server grant a call
gathers host candidates, hears nothing on them and never connects, with no error anywhere. That
is the same shape as the audio-input and camera grants documented in
`FamilyConnect-macOS.entitlements`: the app is not refused, it just quietly does not work.

The automated check has nothing to find on its own, because nothing about this app *looks* like a
server — and that is worth stating in the reply rather than resented. It opens no listening TCP
port, embeds no HTTP or FTP server, advertises no Bonjour service, and the only inbound traffic it
ever accepts is the media of a call the person placed or answered, on sockets that live for the
length of that call. `NWListener`, `NetService` and a socket `bind()` of our own appear nowhere in
the app or the extension — the WebRTC framework is the whole of it.

Two things are owed, and both are **[nettrash]**: the reply below, pasted into Resolution Center,
and the `com.apple.security.network.server` paragraph that is now in "macOS — Notes for App
Review" above — Apple asks for both, and the notes field is what the *next* submission is read
against. Fitting that paragraph took the block from 3936 to 3993 characters; the room came out of
WHAT IT IS, which lost the "two modes" framing and the file-panel sentence, both of which survive
in the walkthrough below. The iOS notes are untouched: iOS has no sandbox entitlements file and
this cannot arise there.

#### Reply to App Review (paste verbatim)

The com.apple.security.network.server entitlement is required. Here is what uses it.

Family Connect includes one-to-one voice and video calling between two members of the same family. The call media is peer-to-peer WebRTC (audio and video over DTLS-SRTP) and travels directly between the two devices. Our server carries only a few kilobytes of JSON signalling to set the call up; it never carries, stores or is able to read the media itself.

A WebRTC peer connection gathers ICE candidates by binding UDP sockets. The remote peer's STUN connectivity checks, and then the RTP media, arrive on those sockets as inbound traffic that our app did not initiate, which App Sandbox treats as serving. com.apple.security.network.client is therefore not sufficient on its own: without com.apple.security.network.server the app gathers its candidates, receives nothing on them, and every call fails to connect.

The entitlement is used for nothing else. The app opens no listening TCP port, embeds no HTTP or FTP server, and advertises no Bonjour service. The only inbound traffic it ever accepts is the media of a call the user placed or answered, on sockets that exist for the duration of that call.

To see the functionality: sign in with the two demo accounts given in App Review Information on two Macs, open the one-to-one chat between them, and use the Call or Video Call button in that conversation's toolbar. Both Macs must have the app running, as macOS is never woken for an incoming call by design. If the two Macs are on the same Wi-Fi network, macOS will ask for Local Network permission as the call connects; please allow it, or the direct connection between two devices on one network cannot be made.

This explanation has also been added to the App Review Information section in App Store Connect.
