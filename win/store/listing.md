# Microsoft Store — Family Connect for Windows

Every text and image the Partner Center submission needs, written against what the Windows client actually does
(`win/README.md`) and against the Apple copy in `ios/docs/appstore.md`, whose rules it keeps: never "secure",
"encrypted", "end-to-end" or "safe" — messages are stored readable on the server and the description says so — and
every place something leaves the family's server is named rather than found.

**English (en-US) only for now.** The other eight app languages follow once this copy is approved; Partner Center takes
a listing per language (Store listings → Add/remove languages), or all of them at once through its CSV export/import.

Limits are Partner Center's (Microsoft Learn, "Add and edit Store listing info", checked 2026-09-15). Counts in headings
are measured with `win/store/count.ps1`, not estimated.

---

## Product name

FamilyConnect

*The name reserved in Partner Center, written as one word because that is how it is reserved; the manifest's
`<Properties><DisplayName>` carries the same string, which certification matches against the reservation. The copy
below still says "Family Connect" in prose, as the App Store and Google Play listings do, and the Start menu and tiles keep
"Family Connect" too. The package identity in `win/src/FamilyConnect.App/Package.appxmanifest` is Partner Center's own
(Product identity): `nttrsh.FamilyConnect`, publisher `CN=28EC49E1-8A19-45EF-A576-FF596547E069`, shown as `nttrsh`.*

## Short description (≤ 1000; keep ≤ 270)

A private messenger for one family and nobody else: chats and groups, photos, voice notes, polls, a family board and one-to-one calls. Start on our server, or move your family to one you run yourself — the server is free and open source.

## Description (≤ 10,000)

Family Connect is a private messenger for one family and nobody else — no feed, no discovery, no directory of users. The only people who can reach you are the ones your family's owner let in.

On Windows it is a Windows app, not a phone screen made wide: your chats in a list beside the conversation you are reading, a family board, the family's own settings for its owner, and a call in the corner of whatever you are doing. Close the window and it keeps running in the notification area, so a message or a call still reaches you, and it can start with Windows so that it is already listening when you sign in.

It works out of the box: install, pick a username — no email address, no phone number — then start your family and become its owner, or join one free with an invite code. The owner decides whether that code admits people instantly, needs approval, or admits nobody, and can rotate it, cap the membership, or remove someone.

What makes Family Connect different is where your messages live. There is no vendor cloud: every installation talks to a single Family Connect server. Out of the box that is the default server we operate — and on it, we are the ones holding your family's messages and files. But the server software is free and open source (MIT, written in Rust), and "Change server" on the sign-in screen points the app at any other one. Put it on your own hardware and your conversations exist in exactly two places: your server and your family's devices.

On our server, a new family needs its owner's Family Hosting subscription, monthly or yearly, bought in the Family Connect app on iPhone, iPad or Mac — the Windows app sells nothing. Members never pay, families started before subscriptions stay free, and your own server needs none.

Day to day it works like any modern messenger:

- One shared chat for the whole family, groups for part of it, and a private one-to-one chat with any member
- One account in several families — your parents' and your own — switched from the top of your chats
- Photos, videos, voice notes and files of any kind — up to ten on a message, picked, pasted, dragged in, or shared from another app; a message's photos open as one album you page through
- One-to-one voice and video calls
- Your location sent once, drawn on a map, only when you choose — never continuously, never in the background
- Replies, threads, editing what you have sent, @mentions, and reactions from hundreds of emoji
- Formulas, diagrams and graphs drawn right in the message, and emoji as you type
- Polls in the family chat, and a board of coloured notes, events and lists anyone can move
- Birthdays, so nobody has to remember
- Real-time delivery, typing indicators, read receipts in one-to-one chats, and unread counts on the taskbar
- History kept on the PC, so you can read it back with no network
- Report a message or a member to your family's owner, who can remove them — a report about the owner goes to whoever runs the server instead
- Block anyone: their messages fold behind a row you can click, their chat leaves your list, their calls never reach you
- Eight languages in nine localisations, Serbian in both alphabets

An optional assistant can answer questions in the family chat when the person running your server turns it on and supplies their own provider. It is off unless they enable it.

What it does not have: ads, analytics, tracking, crash reporting, or the attribution SDKs that usually arrive with a free messenger.

And the honest limits. Windows notifies you only while Family Connect is running — in its window or in the notification area. A quit app is not notified and does not ring, so leave it running if you want to be reachable on this PC — Settings can start it when you sign in, so that is one thing less to remember. There is no camera capture inside a chat and no message search yet. This is not end-to-end encryption and we will not imply that it is: messages and attachments travel encrypted to the server your family chose — plain http only for a server on your own network — and whoever runs it can read them. Calls are different: picture and sound go straight between the two devices wherever the network allows; where it does not, the call connects only if your server's operator runs a relay, which forwards the stream encrypted and cannot read it. Some things necessarily reach past your server, and each is switchable in Settings or named here: the map under a shared location, drawn from OpenStreetMap; previews under links, fetched from the linked site; and a public STUN server asked for your address when you place a call. How long old messages are kept is a setting for whoever runs the server.

If you want your family's conversations off big-tech servers — and, when you are ready, on hardware you own — this is what Family Connect is for.

## Product features (≤ 20, each ≤ 200)

1. One private chat for the whole family, groups for part of it, and one-to-one chats with any member
2. Photos, videos, voice notes and files — up to ten on a message
3. One-to-one voice and video calls
4. Share files into a chat from any app with the Windows Share menu
5. Polls, replies, threads, edits, mentions and emoji reactions
6. A family board of notes, events and task lists anyone can move
7. Location sent once, when you choose, drawn on a map
8. Keeps running in the notification area when you close the window
9. Unread counts on the taskbar and notifications while the app runs
10. History kept on your PC for reading offline
11. The owner approves who joins, rotates the invite code and can remove members
12. Report and block, with a report inbox for the family's owner
13. Works with our server out of the box, or with your own open-source server
14. No ads, no analytics, no tracking
15. Username and password only — no email address or phone number
16. Nine languages
17. Starts when you sign in to Windows, waiting in the notification area
18. One account in several families, with a switcher at the top of your chats
19. Formulas, diagrams and graphs drawn right in the message

## What's new in this version (≤ 1500)

- Search for any emoji when you react, and the quick reactions add the ones you use most. Point at a reaction to see who left it.
- Your family's own assistant. Where your server offers it, the family's owner can give the assistant instructions in Family, and keep Family Facts for it to know — added there, or with Add to Family Facts on a message of your own.
- Save As… and Share… on every attachment, from the message's menu and the viewer, and Copy on a received photo without downloading it again.
- A short tone when a voice call drops, so you know you are no longer heard.
- Drop files anywhere on the conversation to send them; the conversation is outlined while you drag.
- Better with the keyboard and Narrator: menus and buttons are named, text wraps instead of being cut off, and many screens that could get stuck or fail silently now say what happened.

*Written on 2026-12-22 against what `win/` gained since the v1.3 tag: #169 the family's own assistant (instructions and Family Facts in Family, Add to Family Facts on your own messages since #262), #185 Save As…/Share…, #124 emoji search and #135 the reactions you use most, #143 Copy on a received photo, #227 the dropped-call cue, #259 dropping files anywhere on the conversation, #215/#234 the keyboard and Narrator rounds. The assistant line keeps this listing's own wording, "where your server offers it". Before submitting, on a real PC: save a photo with Save As… and see the name it suggests, and let a call drop to hear the cue.*

## What's new in 1.3 — history

*History: the 1.3 field, superseded by 1.4 above and kept as written.*

- Groups. New Group, above your chats, starts a chat for part of your family that only its members see. Whoever started it can rename it, add or remove people, or delete it; anyone can leave.
- Several families. One account can now belong to more than one family — your parents' and your own. Start one of your own or join another with its invite code from Settings, and switch between them at the top of your chats.
- Family Hosting. On our server a new family now takes its owner's subscription, bought in the Family Connect app on iPhone, iPad or Mac. Families already here stay free, members never pay, and your own server needs none.
- Formulas, diagrams and graphs. Write maths between $ signs, or a code block tagged math, mermaid, dot or plot, and it is drawn in the message for everyone.
- New lines your way. Enter sends; Enter with Shift, Ctrl or Alt starts a new line.
- Capital letters. A sentence you type starts with a capital letter, as on a phone.
- Emoji as you type. :) becomes 😊 and :fire: becomes 🔥; Backspace straight after puts back what you typed.
- Animations. A GIF or animated WebP you send plays in the chat as a short silent loop, and animated stickers move.
- The sticker button now sits inside the message box, and a video you send keeps its sound when it is made smaller.
- On our server, what your family sends is now stored encrypted. It is still not end-to-end encryption: the server can read what it stores.

*Written on 2026-11-05 against what `win/` gained since the v1.2 tag: #107 groups (`NewGroupButton`, `Groups`), #88
several families (`ChatsView.Families`, Settings' New Family… / Join Another Family…), #89 (`PaidFamilies` — this client
sells nothing and says where a family is started), #97 rich blocks (`RichDrawing`) and capitals (`Capitals`, always on), #95
`NewLineKeys`, #101 `EmojiTyping`, #96 animations (`StickerAnimator`), #106 the stickers inside the field, #98
`ContainerSound` — and #59, the SERVER's, true of fc.nettrash.me since 2026-11-04. Before submitting, on a real PC: send a
GIF and an animated WebP and see both loop. If 1.2 never went out, paste the 1.2 text below this one as well.*

## What's new in 1.2 — history

*History: the 1.2 field, superseded by 1.3 above and kept as written — paste it only where the 1.3 note says to.*

This one adds voice messages, a family sticker pack, video messages you can watch, and Family Connect in your language throughout.

- Voice messages. With nothing typed, the Send button is a microphone: click it (or press Ctrl+Shift+R) to record hands-free, stop to listen back, then send or delete it. Voice messages show their waveform and play at 1×, 1.5× or 2×.
- Video messages. Round video messages from family members on their phones, Macs and the web play right inside the chat.
- Family stickers. Your family now has its own sticker pack. Anyone can add a picture to it from the Family view, and the sticker button beside the message box sends one with a single click. WebP stickers need the WebP Image Extension, which comes with Windows 11.
- One attachment menu. The paperclip lists the same things in the same order as every other Family Connect app, and adds Photo or Video.
- Ctrl+Alt+Shift+F brings Family Connect forward from any app, and puts it back in the notification area when pressed again.
- Every word of the app is now in all nine of its languages.
- Where a server runs an assistant, a request its provider refuses now says so, and drawing an event backdrop asks first.
- Smaller videos. A video bigger than 720p at 30 frames a second is brought down to that before it is sent. Where Windows cannot prepare one, the original goes exactly as before.

*Rewritten on 2026-10-08 for everything `win/` gained since the v1.1 tag (issues #58, #74, #79, #80, #82, #78); written
first on 2026-10-02 for #58 and #74 against the CHANGELOG v1.2.0 entry. Recording a VIDEO message is still switched off on
Windows, so the line says they play, never that they are made here. NEITHER HEADLINE HAS RUN ON WINDOWS (`win/README.md`): not one transcode, not one sticker decoded or made. So
the video line promises only what the fallback guarantees — the original, exactly as 1.1 sent it, when preparing fails
— and the sticker line claims no animation. Before submitting, on a real machine: send a portrait 1080p60 phone clip
and see it arrive upright at 720p30, and add a JPEG and an animated WebP to the pack and send both. If either fails,
take its line out rather than ship it. The assistant line keeps this listing's own wording, "where a server runs an
assistant"; the Apple copy leaves the assistant out because it has never mentioned it.*

*If the published package is still 1.1.115.0 (the update below was never released), append these lines too:
- Settings opens again. On the released 1.1 it could not be opened at all — clicking Settings did nothing — which put the privacy switches, Change Password, Log Out and Delete Account out of reach. That is fixed.
- The assistant asks, and you can answer. Where a server runs an assistant, nothing you write is sent to it until you have agreed — but on the released 1.1 the question never appeared, so there was no way to agree or to change your mind. It is now over the message box where it applies, and in Settings, which says who answers and takes your answer back whenever you want.
- Start when you sign in. Family Connect can open in the notification area as you sign in to Windows, so a message or a call reaches you without opening it first. Settings, under Notifications.
- Replies say what they answer again. A reply shows the name and the words it is answering — and the message under that one, where the exchange went two deep — and clicking the quote goes to that message in the conversation. Every reply used to read "Someone", with nothing under the name.
- Your own words stay white, and a poll reads at a glance. In the dark theme your own messages were drawn in black on the blue; a poll's bars now carry the accent colour, with the option you chose at full strength.*

*That update opened with "This one fixes two bad bugs, adds something only the Windows app has, and makes a
conversation easier to read." With all five of its lines this field is 2123 characters, over the 1,500 limit; the
first two alone make it 1424, and they are the two a customer on 1.1.115.0 cannot work around. Its own note,
unchanged:*

*The published package (1.1.115.0) already carries the assistant's report, the attachment-name fix and the consent
screen's code — it is only the consent screen nobody could reach — so none of those is listed as new here. One
behaviour worth knowing and not worth announcing: the reply fix keeps each quote in the cache for the first time, so
this build re-reads some history when it first opens a chat, which is why it is briefly busier after the update.*

## Additional system requirements

*Minimum hardware* — leave empty. *Recommended hardware* (≤ 11 items, each ≤ 200):

1. A microphone for voice notes and calls, and a camera for video calls
2. An internet connection to your family's Family Connect server

## Screenshots (desktop, ≥ 1366 × 768, PNG; captions ≤ 200)

Captured at 3200 × 1800 (16:9) from the invented "Harpers" family on a local server — `server/scripts/seed-store-screenshots.sh`,
or its Windows port `win/store/seed-store-screenshots.ps1` — never from a real family. Files in `win/store/images/screenshots/`.

| # | File | Caption |
|---|---|---|
| 1 | `01-family-chat.png` | One private chat for the whole family, and a one-to-one chat with anyone in it. |
| 2 | `02-photos-and-poll.png` | Photos as one album, polls with everyone's votes, and reactions. |
| 3 | `03-location.png` | A place sent once, when you choose, drawn on a map. |
| 4 | `04-board.png` | A family board of notes anyone can move. |
| 5 | `05-family.png` | The owner decides who joins, and can remove anyone. |
| 6 | `06-settings.png` | Your privacy switches, and a notification area that keeps you reachable. |

## Store logos and additional art

| Image | File | Why |
|---|---|---|
| 1:1 App tile icon, 300 × 300 | `win/store/images/app-tile-icon-300x300.png` | Strongly recommended; the Store prefers it over the package's own logo. |
| 16:9 Super hero art, 1920 × 1080 | `win/store/images/super-hero-art-1920x1080.png` | Recommended; used at the top of the listing and in promotions. No text and no UI, as required. |

*The 2:3 poster art and 1:1 box art are for games and Xbox; this app needs neither.*

## Copyright and trademark info

© 2026 nettrash

## Privacy policy URL, website, support

- Privacy policy: `https://nettrash.me/appstore/familyconnect/privacy.html` — **update the page first**, see below
- Website: `https://github.com/nettrash/family.connect`
- Support contact: `https://nettrash.me/appstore/familyconnect/support.html`

## Category

Social. (Subcategory: none.)

## Notes for certification (≤ 2000)

*Partner Center → Submission options → Notes for certification. Fill the placeholders from the live server first.*

DEMO SERVER: https://fc.nettrash.me — built in, so the app opens on sign-in with nothing to configure.

DEMO ACCOUNTS: owner [DEMO_USER] / [DEMO_PASS]; second member [DEMO_USER_2] / [DEMO_PASS_2], same family, for typing, read receipts and a call from a second PC. Invite code [INVITE_CODE]. Their family holds chats, photos, a voice note, a location, polls and a board.

WHAT IT IS: a client for a small open-source (MIT, Rust) chat server. No public feed, no user directory, no people search: an account in no family reaches nobody; the only ways in are creating a family or its owner's invite code.

PAID FAMILIES: on fc.nettrash.me a new family needs a subscription bought in our iPhone, iPad or Mac app. This app sells nothing and says so. The demo family predates subscriptions and is free.

REPORT AND BLOCK: right-click a message → Safety → Report… or Block; or Family → a member's Safety menu. Reports reach the family owner under Family → Reports.

DELETE ACCOUNT: Settings → Delete Account… (password, then a confirmation). Immediate and irreversible.

GENERATIVE AI (policy 11.16). Where a server's operator turns it on, an assistant answers in a private chat, or to @ai in the family chat or a group. The declaration under Properties → Product Declarations is ticked.
- CONSENT: nothing reaches the model until the member agrees; the first message that would asks, and Settings takes it back. The demo owner has not agreed, so the sheet is there to see; the second account has.
- REPORTING WHAT THE AI WROTE: right-click any assistant reply → Safety → "Report this reply…". It reaches whoever runs the server, not the family owner.

RUNFULLTRUST: a WinUI 3 desktop app in MSIX, the Windows App SDK's standard model.

STARTS WITH WINDOWS: Settings → "Start when I sign in" uses the manifest's startupTask, off until asked.

NOT END-TO-END ENCRYPTED, and the app does not claim to be. Calls are peer to peer; please test them between two PCs.

## Age rating (IARC questionnaire)

Answer as a communication app, and answer truthfully rather than to a target rating:

- Users can interact / exchange content with other users: **yes** — messages, photos, videos, voice notes, files, calls, bounded to one family whose membership its owner controls.
- Shares the user's location with other users: **yes** — once, when the user chooses.
- Unrestricted web access: **no** — links open in the system browser; the app fetches only a linked page's preview metadata.
- User-generated content moderation: in-app reporting to the family owner, blocking, member removal.
- Digital purchases, gambling, ads: **no**.
- The assistant, where a server enables it, writes model output into the family chat — answer the "AI-generated content" question according to whether it is on for `fc.nettrash.me`.

## Privacy policy — what the page must add for Windows

The page at `nettrash.me/appstore/familyconnect/privacy.html` (in the nettrash.me site's own repository) names iOS, iPadOS,
macOS and Android, Apple Maps, Google Maps and Firebase — and not Windows. Certification checks the policy against the app,
so add, in its own words:

- **Platforms:** "the iOS, iPadOS, macOS, Windows and Android apps".
- **Maps on Windows:** the map under a shared location is drawn from **OpenStreetMap**'s tile servers, which receive
  requests for the map around the shared place; switchable off with Map Previews in Settings.
- **Notifications on Windows:** no push service is used — the app notifies from its own connection while it runs, so no
  message text reaches Microsoft.
- **Calls on Windows:** media runs in **Microsoft Edge WebView2**, part of Windows, peer to peer as on the other platforms.
- **Stored on the PC:** message history, downloaded attachments and map tiles in the app's own local folder; the session
  token in the Windows Credential Locker. Uninstalling removes them.

## Submission checklist

*1.1.0.0 went through this and is published, so the one-off rows stay ticked. What a LATER submission needs is the
second list.*

- [x] **Reserve the name** — reserved as "FamilyConnect".
- [x] **Copy the identity** — `nttrsh.FamilyConnect`, `CN=28EC49E1-8A19-45EF-A576-FF596547E069`, `nttrsh`. From Partner Center → Product identity: **Package/Identity/Name**, **Publisher** and
      **PublisherDisplayName** from Product identity into `Package.appxmanifest` (`<Identity Name=… Publisher=…>` and
      `<PublisherDisplayName>`).
- [x] **Update the privacy policy page** as above, then fill the URL.
- [x] **Pricing and availability:** free; markets as for the other stores.
- [x] **Properties:** category Social; privacy policy URL; system requirements — Windows 11, version 21H2 (22000) or later,
      which is the package's `MinVersion`.
- [x] **Age ratings:** the IARC questionnaire, as above.
- [x] **Store listing (en-US):** the texts, captions and images in this file.

### Every submission, including this one

- [ ] **Build the Store packages**, pointed at the default server, unsigned (the Store signs them):
      `powershell -NoProfile -ExecutionPolicy Bypass -File win/store/build-store-packages.ps1` — it writes
      `FamilyConnect.App_<version>_x64.msixupload` and `…_arm64.msixupload` under `win/AppPackages/`. Upload **both** to
      the one submission (Packages step); the Store gives each PC its own architecture, so there is nothing to bundle.
      The `_Test` folders beside them are sideload copies, not for the Store. **The version is stamped, not
      hand-written**: `Major.Minor` from `win/Directory.Build.props`, the build number from the commit count (or
      `-Build <n>`), and the manifest is put back afterwards. **The Store refuses a version it has already seen, and
      the PUBLISHED package is `1.1.115.0`** (`Get-AppxPackage nttrsh.FamilyConnect` on a machine that installed it
      from the Store), so the next one must be higher: the commit count is past 230 and only rises, which is why it
      is the default.
- [ ] **Run the Windows App Certification Kit** on the package before uploading.
- [ ] **Check the demo family** on fc.nettrash.me — `server/scripts/check-review-family.py`, the same 23 checks the App
      Store submission uses — and fill the placeholders in the certification notes from it.
- [ ] **Paste "What's new in this version"** from this file, after deleting anything the published package already had.
- [ ] **Re-measure the copy** if it changed: `powershell -NoProfile -File win/store/count.ps1` must exit 0.
