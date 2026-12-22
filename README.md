# Family Connect

A self-hosted chat for one household — or several. The server runs on your own Ubuntu box and
the iOS, macOS and Android apps talk only to it. One server instance can host multiple families;
each user belongs to exactly one family, every family has a single all-members chat, and any two
members of the same family can talk one-to-one.

Messages, photos, videos, voice notes, files, locations, polls, a family board, birthdays, and
one-to-one voice and video calls. See `CHANGELOG` for the full list.

**Who can see your messages.** The database is yours and the apps talk to no other server for
chat — but "self-hosted" is not the same as "nothing ever leaves", and it is worth being exact
about the places where something does. Every one of them is yours to switch off:

| | Default | What the other party gets |
|---|---|---|
| **Push notifications** | on if you configure APNs/FCM | With `[push] include_message_body = true` — **the default** — the message text is in the notification, so Apple or Google see it. Set it to `false` for "New message" instead. With no `[push.apns]`/`[push.fcm]` section, nothing is sent at all. |
| **STUN for calls** | **on**, pointing at Google | `stun_urls` defaults to `stun:stun.l.google.com:19302`, because a voice feature that only works on one Wi-Fi network is not a voice feature. A STUN request only asks "what is my public address" — no content — but it does tell that server a device's address. Point it at your own coturn, or empty it. |
| **A TURN relay for calls** | off | Carries the *encrypted* media of a call that could not connect directly. It cannot read it, and it never touches messages. |
| **The assistant** | off | What a member types to it goes to whichever provider you configured. `docs/protocol.md` enumerates exactly what is sent; nothing outside that list is. |
| **The assistant using the family's instructions and facts** | instructions: whenever the family's owner writes them; facts: off, *and* off per family | The owner's instructions (at most 2,000 characters), once written, go in the prompt of every question asked in that family, private assistant chats included. Facts need two locks: configure `[ai.embeddings]` AND the family's owner turns `ai_facts` ("Use the family's facts") on — off by default for every family. Then each fact's text goes once to the embeddings deployment, as do the asking member's own words (after `query_prefix`, `@ai` taken out), and the five closest facts go with the question to the text deployment as background. Only facts of the family the chat belongs to, and only while the member who added each one agrees to the assistant. Both are stored sealed under the family's key; nothing is trained on them. `docs/protocol.md`, "The family's own assistant", has the rest. |
| **The assistant looking at a photograph** | off, *and* off per family | Two locks. Configure `[ai.vision]` AND the family's owner turns `ai_vision` on — off by default for every family, including ones that already exist. Even then only a photo a member deliberately pointed it at: one attached to a question in their own assistant chat, one attached to an `@ai` message in the family chat, or one they replied to with `@ai` — at most four, at most 5 MiB each, never from an earlier message and never a photo the mention did not touch — unless the owner ALSO turns on a third switch, `ai_history_photos` (off by default, only openable while `ai_vision` is on): then a mention is shown the family chat's newest photos too, filling what the mention and its quote left of the same four. Nearly every mention in a chat full of photos then becomes a four-image vision call, which is why it stays off until an owner chooses it. |
| **The assistant making a picture** | off | Configure `[ai.images]`; a member then writes `/draw something`, or simply asks for a picture and the assistant decides to draw one. What leaves for the image model is the words after `/draw`, or — when the assistant decided — the one prompt it wrote, and nothing else: not the conversation, not the system prompt. |
| **The assistant looking things up** | off, *and* off per family, *and* off per member | Three locks: configure `[ai.lookups]` (a Brave or SearXNG web search, Open-Meteo's weather, Wikipedia — each separately), the family's owner turns `ai_lookups` on, and the asking member gives a second consent naming those providers. Then, when a question needs it, the provider gets only the short query or place name the assistant wrote (at most `max_query_chars`, 200 by default), the server's IP address and a User-Agent naming the product and your `contact` URL (the project's GitHub page if you set none) — never the conversation, a name, a photograph or a location. The server writes the sources under the answer and removes every other link the assistant wrote, so no page can make the family's devices fetch an address it invented. `docs/protocol.md`, "Looking things up", has the rest. |
| **A map on a shared location** | on, per device | The Apple apps draw it with Apple's MapKit and the Windows app from OpenStreetMap's tiles, so Apple or OpenStreetMap is asked for the map around the place a member shared — roughly where it is, and nothing else. Each device's "Map Previews" setting turns it off; the bubble then keeps its pin and a link out. The web client draws no map. |

Turn them all off and nothing leaves the box — at the cost of lock-screen previews and of calls
between different networks. What is stored is encrypted at rest by the server, under keys a key
file on the box unlocks, so a dump, a backup or a stolen disk opens nothing without that file —
but the server itself reads everything it holds: the model is "your household, your box", not
end-to-end encryption (`docs/protocol.md`, "Stored encrypted").

## Repository layout

```
family.connect/
├── docs/
│   ├── protocol.md        # REST + WebSocket contract — the single source of truth
│   └── operations.md      # running the server: limits, backups, restore, monitoring
├── server/                # Rust server (Axum + PostgreSQL), systemd + nginx + ops artifacts
├── ios/                   # SwiftUI client for iOS 17+ AND macOS 14+, one universal
│                          # target (FamilyConnect.xcodeproj)
├── android/               # Jetpack Compose client, Android 8+ (Gradle, :app)
├── web/                   # Yew (Rust → WASM) client, served from the server's own origin
├── tools/i18n/            # translation helper scripts
├── CHANGELOG              # plain-text release history
├── CODEOWNERS             # review ownership
├── CONTRIBUTING.md        # repository rules every pull request is checked against
└── LICENSE                # MIT
```

## How it fits together

- **Server** (`server/`): a single static binary behind nginx. PostgreSQL stores users,
  families, chats and messages; migrations run automatically at startup. Realtime delivery is
  a WebSocket fan-out; REST is the source of truth clients resync from after any disconnect.
  Sessions are opaque bearer tokens (only their SHA-256 hashes are stored). Push notifications
  are delivered for real: APNs (including PushKit VoIP, which is what makes an incoming call
  ring) and FCM. A platform with no credentials configured falls back to logging the
  notification it would have sent, so a server without push keys works unchanged.
- **Web client** (`web/`): Rust compiled to WASM with Yew, built by Trunk and served as static
  files by the SAME nginx that proxies the API — same origin, so there is no CORS on this wire.
  It signs in, lists chats and carries the live conversation; it registers no device and takes no
  push, and its session token lives in `sessionStorage`, so closing the tab signs out. See
  `docs/operations.md` §7.
- **Clients** (`ios/`, `android/`): Telegram-simple. The Apple target builds one app for both
  iPhone and Mac. First run asks for the server address,
  then register or log in, then create a family or join one with an invite code (family owners
  choose whether a code joins immediately or requires their approval). Both apps cache history
  locally, send optimistically with retry, and resync over REST whenever the socket reconnects.

## Building

Each component builds independently; see `docs/protocol.md` for the wire contract.

```bash
# Server (Rust 1.88+)
cd server
cargo build --release
cargo test                                    # unit tests
cargo test -- --ignored                       # integration tests; need PG* env vars pointing
                                              # at a reachable PostgreSQL

# Android
cd android
./gradlew assembleStandardDebug testStandardDebugUnitTest lintStandardDebug

# iOS
cd ios
xcodebuild test -project FamilyConnect.xcodeproj -scheme FamilyConnect \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO

# Web (needs `rustup target add wasm32-unknown-unknown`, trunk and wasm-pack)
cd web
trunk build --release                         # writes web/dist
cargo clippy --target wasm32-unknown-unknown --all-targets
wasm-pack test --headless --chrome            # the tests run in a BROWSER, not `cargo test`
```

## Store builds with a predefined server

Builds from this source ask for a server address on first run. The store builds instead ship
pre-pointed at a default server, landing straight on the sign-in screen ("Change server" there
still reaches any self-hosted instance):

```bash
# iOS — archive with the dedicated scheme (its Release-nettrash configuration
# feeds the FCDefaultServerURL Info.plist key):
cd ios
xcodebuild archive -project FamilyConnect.xcodeproj -scheme FamilyConnect-nettrash \
  -destination 'generic/platform=iOS' -archivePath build/FamilyConnect.xcarchive

# Android — the `nettrash` product flavor bakes the default in; in Android
# Studio pick the variant in the Build Variants panel (nettrashDebug /
# nettrashRelease). Play Store bundle:
cd android
./gradlew bundleNettrashRelease -PversionName=<tag>

# Windows — the default server is an MSBuild property; this writes one unsigned
# .msixupload per architecture (x64, ARM64) for Partner Center, which signs them
# (listing, images and checklist: win/store/listing.md):
powershell -NoProfile -ExecutionPolicy Bypass -File win/store/build-store-packages.ps1
```

## Installing the server (Ubuntu)

```bash
# 1. PostgreSQL
sudo apt install postgresql
sudo -u postgres psql -c "CREATE ROLE family_connect LOGIN PASSWORD 'change-me';"
sudo -u postgres psql -c "CREATE DATABASE family_connect OWNER family_connect;"
# (the schema is created automatically the first time the service starts)

# 2. Binary
cd server && cargo build --release
sudo install -m 0755 target/release/family-connect /usr/local/bin/

# 3. Service user
sudo useradd --system --no-create-home --shell /usr/sbin/nologin family-connect

# 4. Config — the directory must match what the unit's
#    ConfigurationDirectory=family-connect (mode 0750) would create,
#    or systemd logs a mode-mismatch warning on every start:
sudo mkdir -p /etc/family-connect
sudo chown family-connect:family-connect /etc/family-connect
sudo chmod 750 /etc/family-connect
sudo cp server/config.example.toml /etc/family-connect/config.toml
sudo $EDITOR /etc/family-connect/config.toml        # set the [database] password
sudo chown root:family-connect /etc/family-connect/config.toml
sudo chmod 0640 /etc/family-connect/config.toml

# 5. Push credentials (optional — without them, would-be notifications are
#    only logged and everything else works unchanged)
# APNs (iOS): Apple Developer -> Certificates, Identifiers & Profiles -> Keys
# -> create a key with the APNs capability and download AuthKey_<KEYID>.p8
# (one-time download). Note the Key ID and your Team ID.
sudo cp AuthKey_FGHIJ67890.p8 /etc/family-connect/
sudo chown root:family-connect /etc/family-connect/AuthKey_FGHIJ67890.p8
sudo chmod 0640 /etc/family-connect/AuthKey_FGHIJ67890.p8
# FCM (Android): Firebase console -> Project settings -> Service accounts ->
# "Generate new private key" downloads a service-account JSON.
sudo cp your-project-firebase-adminsdk.json /etc/family-connect/firebase-service-account.json
sudo chown root:family-connect /etc/family-connect/firebase-service-account.json
sudo chmod 0640 /etc/family-connect/firebase-service-account.json
# Uncomment and fill in the [push.apns] / [push.fcm] sections of
# /etc/family-connect/config.toml (team_id, key_id, key_file, bundle_id /
# credentials_file). The server refuses to start on unreadable or malformed
# key files, so a typo shows up in `journalctl`, not as silently lost pushes.

# 5b. The storage key — everything stored is sealed under it, and the server
#     refuses to start without it. Copy it off the box NOW (password manager or
#     paper): losing it loses every family on the server, and it is in no backup.
sudo family-connect storage-key new /etc/family-connect/storage.key
sudo chown family-connect:family-connect /etc/family-connect/storage.key
sudo family-connect storage-key show     # the copy to keep somewhere safe
# config.toml already names it: [storage] key_file = "/etc/family-connect/storage.key"

# 6. systemd
sudo cp server/systemd/family-connect.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now family-connect

# 7. nginx + TLS
sudo cp server/nginx/family-connect.conf /etc/nginx/sites-available/family-connect
sudo sed -i 's/chat\.example\.com/chat.yourdomain.tld/' /etc/nginx/sites-available/family-connect
sudo ln -s /etc/nginx/sites-available/family-connect /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
# The shipped site is HTTP-only on purpose; certbot upgrades it to TLS in
# place (adds the 443 listener, certificates, and the HTTP→HTTPS redirect):
sudo certbot --nginx -d chat.yourdomain.tld

# 8. Backups — see docs/operations.md for the settings and the restore
sudo install -m 0755 server/ops/family-connect-backup.sh /usr/local/bin/
sudo install -m 0644 server/ops/family-connect-backup.{service,timer} /etc/systemd/system/
sudo systemctl enable --now family-connect-backup.timer

# 9. Smoke test
curl https://chat.yourdomain.tld/api/v1/healthz     # → {"status":"ok"}
journalctl -u family-connect -f                     # logs
```

## Trying it end to end

1. Start the server (locally: `cargo run -- --config ./dev-config.toml` with `[server] bind`
   on `0.0.0.0:8080` and a local database).
2. On two phones / simulators, enter the server address (`http://<your-mac-ip>:8080` works on a
   LAN — both apps allow plain HTTP for local networks and warn about it).
3. Register two users. Have the first create a family and share its invite code; have the
   second join with it. Both land in the family chat; either can start a private chat from the
   member list.

## Security notes

- TLS is nginx's job; the server itself binds to loopback in the shipped config.
- Passwords are argon2id hashes; session tokens are 256-bit random values stored only as
  SHA-256 hashes, with sliding 180-day expiry and instant revocation on logout.
- The systemd unit runs as a dedicated non-login user with a hardened sandbox
  (`ProtectSystem=strict`, `NoNewPrivileges`, restricted address families and syscalls) and
  cgroup memory limits.
- The shipped nginx site rate-limits the two unauthenticated endpoints that hash a password,
  and the server bounds how many argon2 hashes run at once. Both matter more than they look:
  login hashes even for a username that does not exist, to keep an unknown user and a wrong
  password indistinguishable by timing.
- Uploads stop before the disk does (`limits.min_free_disk_bytes`), so a filling attachments
  directory cannot take PostgreSQL down with it.
- Storage is encrypted at rest (XChaCha20-Poly1305, a key per family, conversation and account,
  wrapped by one key file); see "Who can see your messages" above for what that does and does not
  protect, and `docs/operations.md`, "Encryption at rest", for the key file and its copy.
- **Read `docs/operations.md` before putting this on the public internet.** It covers the
  limits above, backups (a database dump alone is *not* a complete backup — the attachment
  bytes live on disk), a tested restore procedure, and what to monitor.

## License

[MIT](./LICENSE)
