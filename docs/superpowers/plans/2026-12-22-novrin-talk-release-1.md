# Novrin Talk Release 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship release 1 of Novrin Talk — an end-to-end encrypted family messenger with 1:1/group chat, media, voice notes, linked devices, notifications and 1:1/group calls — as a Flutter app for Android (phone + tablet), Linux and macOS, running against a Synapse server on the home server `novrin`.

**Architecture:** Flutter app in `app/` on the famedly `matrix` Dart SDK (vodozemac crypto, sqlite store) behind a thin `TalkClient` facade; features talk only to the facade, so tests can run against a real dev Synapse. Server in `server/`: rootful Podman Quadlets (Synapse, Postgres, LiveKit, lk-jwt-service, coturn) behind Caddy on the public name, installed by an `install.sh` the user runs with sudo. Calls use MatrixRTC signalling with LiveKit media.

**Tech Stack:** Flutter (stable), Dart, `matrix` (famedly, AGPL), `flutter_vodozemac`, `sqflite`/`sqflite_common_ffi` + `sqlcipher_flutter_libs`, `flutter_secure_storage`, Riverpod, `livekit_client`, `record`, `just_audio`, `image_picker`, `file_picker`, `mobile_scanner`, `flutter_local_notifications`, `flutter_foreground_task`, `tray_manager`; Synapse, PostgreSQL 16, LiveKit, lk-jwt-service, coturn, Caddy; GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-22-novrin-talk-design.md`

## Global Constraints

- Name "Novrin Talk"; Android applicationId `com.bjtm.novrin.talk`; Dart package `novrin_talk`; org `com.bjtm.novrin`.
- Licence AGPL-3.0 for the whole repo.
- The real server name and home addresses are never committed (this repo is public): the repo uses placeholder `talk.example.org`; the app reads `--dart-define=TALK_SERVER=<name>` and the first-run screen lets the user edit it.
- No WhatsApp name, green, logo, icons, layout copies or wording. Look follows the Novrin fluid-glass tokens (`side-session-notes/local_a2a66c70-…/mockups/design-tokens.md`): default navy + blue→teal; styles navy/teal, violet/magenta, emerald/teal, ember; dark and light; reduced motion respected.
- E2EE on for every room the app creates (`m.room.encryption`, `m.megolm.v1.aes-sha2`); nothing the user typed or received is stored unencrypted on disk (sqlite store encrypted with a key held in the OS keystore).
- No Google push: Android uses a foreground-service sync connection.
- Federation off; open registration off; registration only with single-use tokens; `/_synapse/admin` never on the public site.
- Secrets (Synapse macaroon/registration secrets, Postgres password, LiveKit key/secret, TURN secret) generated on the server into `/var/lib/novrin-talk/secrets/` mode 0600; never in the repo, images or logs.
- Material widgets come from `package:material_ui/material_ui.dart`, not `package:flutter/material.dart` (Flutter 3.50.4).
- Containers publish on 127.0.0.1 only, except LiveKit media (TCP 7881, UDP 50100–50200) and coturn (3478 UDP/TCP).
- User does all sudo, router changes, logins and keystore handling. Android signing keystore reaches CI only as GitHub secrets the user sets.
- Commits end with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.
- Synapse `max_upload_size: 100M` in release 1 (2 GB is release 3).

## Review Focus

1. **Sending while offline or on a flaky connection:** the message shows "sending", is retried when the network returns, and never appears twice (same transaction id). Test in Task 5.
2. **Undecryptable messages** (key not yet arrived, new device): show "Waiting for this message's key" and replace with the text once the key arrives via backup or key share, without a restart. Test in Task 7.
3. **Large or slow uploads:** progress shown, cancel works and leaves no half-sent event; files over 100 MB refused before upload with a clear message. Test in Task 6.
4. **Android killing the sync service / reboot:** service restarts on boot and after being killed; messages that arrived meanwhile notify once. Test in Task 8 (unit) + manual gate in Task 12.
5. **Invite codes:** a used, expired or unknown code gives "This invite code isn't valid. It may have been used already or have expired. Ask for a new one." (Synapse answers all three identically) and the form keeps the other fields; retrying after a dropped connection continues the same registration session, because an abandoned one holds a single-use code for up to 48 h. Test in Task 2 and Task 9.

---

## File structure

```
LICENSE  README.md  .github/workflows/{ci.yml,release.yml}
app/                         Flutter project (flutter create)
  lib/main.dart              boot: vodozemac init, ProviderScope, TalkApp
  lib/config.dart            TALK_SERVER define, defaults
  lib/core/talk_client.dart  facade over matrix.Client (auth, sync, rooms)
  lib/core/store.dart        encrypted sqlite database + keystore key
  lib/core/delivery.dart     delivered acks + tick state
  lib/core/send_queue.dart   (thin; SDK queue + retry wiring)
  lib/core/media.dart        attachment send/download, size limit
  lib/core/devices.dart      cross-signing, recovery key, verification
  lib/core/calls/            call_service.dart (interface), rtc_call_service.dart
  lib/background/            android_sync_service.dart, notifier.dart, linux_tray.dart
  lib/ui/theme/              tokens.dart, talk_theme.dart, glass.dart
  lib/ui/shell.dart          responsive panes
  lib/ui/screens/            onboarding/, chat_list/, chat/, chat_info/, call/, settings/, devices/
  test/                      unit + widget tests
  integration_test/          tests against dev Synapse (TALK_TEST_SERVER)
server/
  dev/synapse/homeserver.yaml dev/up.sh dev/down.sh (plain podman, no compose)
  quadlets/*.container *.network
  templates/{homeserver.yaml,livekit.yaml,turnserver.conf,Caddyfile.talk,well-known-client.json}
  install.sh  bin/talk-admin  tests/test_render.py  render.py
```

---

### Task 0: Toolchain, project skeleton, CI

**Files:** Create `LICENSE` (AGPL-3.0 text), `README.md`, `app/` (via `flutter create`), `app/lib/config.dart`, `app/test/smoke_test.dart`, `.github/workflows/ci.yml`, `.gitignore`.

**Interfaces:** Produces `const String kDefaultServer` in `config.dart` = `String.fromEnvironment('TALK_SERVER', defaultValue: 'talk.example.org')`.

- [ ] Install Flutter stable to `~/sdk/flutter` (git clone, no sudo); `flutter doctor` shows Android toolchain (existing `~/Android/Sdk`) and Linux desktop ✓. Linux desktop deps missing on the host (clang, cmake, ninja, gtk3-devel) → use a distrobox/toolbox, never sudo on the host without the user.
- [ ] `flutter create --org com.bjtm.novrin --project-name novrin_talk --platforms android,linux,macos app`; set applicationId `com.bjtm.novrin.talk`, app label "Novrin Talk", Linux `APPLICATION_ID com.bjtm.novrin.talk`, macOS bundle id same.
- [ ] Replace counter app with `TalkApp` showing "Novrin Talk"; test `smoke_test.dart`: `pumpWidget(TalkApp())` → `find.text('Novrin Talk')` findsOneWidget. Run `flutter test` → PASS.
- [ ] CI `ci.yml` on push/PR: `flutter analyze` (zero issues), `flutter test`.
- [ ] Commit.

### Task 1: Dev Synapse for tests

**Files:** `server/dev/synapse/homeserver.yaml`, `server/dev/up.sh`, `server/dev/down.sh`, `server/dev/make_token.sh`; CI job `integration` uses the same scripts. No podman-compose: `up.sh` uses plain `podman run` in one pod/network; when `podman` is not on PATH it uses `distrobox-host-exec podman`.

**Interfaces:** Produces dev server at `http://127.0.0.1:8008`, server name `localhost`; admin user `admin` (password from env `TALK_DEV_ADMIN_PW`, generated by `up.sh` into `server/dev/.secrets`, gitignored); `make_token.sh [uses] [expiry_ms]` prints a registration token via `POST /_synapse/admin/v1/registration_tokens/new`.

- [ ] Write `server/dev/smoke.sh`: register with token → 200; second use of a 1-use token → 401 `M_FORBIDDEN`-family error; register without token → 401. Run before the server exists → FAIL.
- [ ] `up.sh`/`homeserver.yaml`: `postgres:16` + `matrixdotorg/synapse` pinned versions, ports 127.0.0.1 only; homeserver.yaml: `enable_registration: true`, `registration_requires_token: true`, `federation_domain_whitelist: []`, `max_upload_size: 100M`, rate limits relaxed for tests, MatrixRTC needs `max_event_delay_duration: 24h` (MSC4140) (the MSC3266/MSC4222 flags no longer exist in Synapse 1.167.1).
- [ ] `server/dev/up.sh && server/dev/smoke.sh` → PASS. Commit.

### Task 2: TalkClient — store, register with invite, login, restore

**Files:** `app/lib/core/store.dart`, `app/lib/core/talk_client.dart`, `app/integration_test/auth_test.dart`, `app/test/invite_errors_test.dart`.

**Interfaces (produces):**
- `abstract class StoreKeyProvider { Future<Uint8List> key(); }` with `SecureStorageKeyProvider` (production) and `FixedKeyProvider` (tests, CI has no keyring). If the OS keystore is unavailable, fail with a clear error; never fall back to a plain key file.
- `Future<Database> openTalkStore(String clientName, StoreKeyProvider keys)` — sqlcipher db, key from `flutter_secure_storage` key `talk_store_key` (32 random bytes, created once).
- `class TalkClient { static Future<TalkClient> open({String name='novrin_talk', StoreKeyProvider? keys}); Future<void> connect(String serverName); Future<void> register({required String inviteCode, required String username, required String password, required String displayName}); Future<void> login(String username, String password); Future<bool> restore(); Future<void> logout(); Future<void> setProfile({String? displayName, Uint8List? avatar}); matrix.Client get raw; Stream<SyncUpdate> get onSync; String? get userId; }`
- `sealed class TalkAuthError implements Exception` with `InviteInvalid`, `UsernameTaken`, `WrongPassword`, `ServerUnreachable`; `TalkAuthError mapAuthError(MatrixException e)`.

- [ ] Release builds need network access: add `android.permission.INTERNET` to `app/android/app/src/main/AndroidManifest.xml` and `com.apple.security.network.client` to both macOS entitlements files; pin both in `platform_identity_test.dart`.
- [ ] Unit test `invite_errors_test.dart`: `mapAuthError` maps Synapse responses for used, expired and unknown token (all 401 `M_UNAUTHORIZED` "Invalid registration token" → `InviteInvalid`), `M_USER_IN_USE`, `M_FORBIDDEN` on login, to the classes above. FAIL → implement → PASS.
- [ ] Integration test `auth_test.dart` (runs with `--dart-define=TALK_TEST_SERVER=http://127.0.0.1:8008`, token from env): register with fresh token → `userId == '@<name>:localhost'`; logout; login → same userId; new `TalkClient.open` + `restore()` → true and same deviceId; reusing the token → `InviteInvalid`; connection lost after the token stage, then `register` again with the same code → succeeds.
- [ ] Register uses the UIA flow `m.login.registration_token` then `m.login.dummy`. Run on Linux desktop (`flutter test integration_test -d linux`) → PASS. Commit.

### Task 3: Look — mockup approval, theme, responsive shell

**Files:** shared notes `mockups/novrin-talk-mockup.html` (not in repo); `app/lib/ui/theme/{tokens.dart,talk_theme.dart,glass.dart}`, `app/lib/ui/shell.dart`, `app/test/theme_test.dart`, `app/test/shell_test.dart`.

**Interfaces:** `enum TalkStyle { navyTeal, violetMagenta, emeraldTeal, ember }`; `ThemeData talkTheme(TalkStyle s, Brightness b)`; `GlassCard({child, padding})`; `TalkShell({list, chat, info})` with breakpoints `<600` one pane, `>=600` two, `>=1100` three; `settingsProvider` (style, brightness, reduce motion) persisted in shared_preferences.

- [ ] Build an HTML mockup (onboarding, chat list, chat with bubbles/ticks/voice note, chat info, incoming call, settings colour styles; phone + tablet + desktop frames) from the design tokens; screenshot; **user approves** before any Flutter UI. Manual gate.
- [ ] Tests: each `TalkStyle` gives distinct primary colours and none has a hue in 100–164° at saturation >40% (keeps clear of messenger green; emerald/teal starts at hue 165); shell shows 1/2/3 panes at widths 400/800/1200; `MediaQuery.disableAnimations` → spring durations zero. FAIL → implement → PASS. Commit.

### Task 4: Chats — DMs, groups, members, admins

**Files:** `app/lib/core/rooms.dart`, `app/lib/ui/screens/chat_list/*`, `app/lib/ui/screens/chat_info/*`, `app/integration_test/rooms_test.dart`.

**Interfaces:** `Future<String> startDirectChat(String userId)`; `Future<String> createGroup({required String name, List<String> invite = const [], Uint8List? avatar, String? topic})`; `Future<void> invite/kick(roomId, userId)`; `Future<void> setAdmin(roomId, userId, bool)` (power level 100/0); `Stream<List<ChatSummary>> chatList()` where `ChatSummary {roomId, title, avatarUrl, lastMessagePreview, lastTs, unread, isGroup, isEncrypted}`, sorted by `lastTs` desc.

- [ ] Integration: A creates DM with B and group with B+C → both rooms `encrypted == true` with algorithm `m.megolm.v1.aes-sha2`; B and C auto-see invites and join; A promotes B → B power level 100; A kicks C → C sees leave. FAIL → implement → PASS.
- [ ] UI: chat list, new chat (search user directory by username), new group, chat info (members, admin toggle, leave). Widget test: list renders `ChatSummary` previews and unread badge. Commit.

### Task 5: Messaging — text, reply, edit, delete, reactions, receipts, typing, presence, ticks

**Files:** `app/lib/core/messages.dart`, `app/lib/core/delivery.dart`, `app/lib/ui/screens/chat/*`, `app/test/delivery_test.dart`, `app/integration_test/messaging_test.dart`.

**Interfaces:** `sendText(roomId, text, {String? replyToEventId})`, `edit(roomId, eventId, newText)`, `deleteForEveryone(roomId, eventId)`, `react(roomId, eventId, key)`, `markRead(roomId, eventId)`, `setTyping(roomId, bool)`; `enum Tick { sending, sent, delivered, read, failed }`; `Tick tickFor(Event e, DeliveryState d, List<String> otherMembers)`; to-device event type `com.bjtm.novrin.talk.delivered` content `{room_id, event_ids: [..]}`, sent encrypted (olm) to the sender's devices when an event is decrypted on the recipient; batched per sync.

- [ ] Unit `delivery_test.dart`: sending→sent when event has server id; sent→delivered when every other member acked (group of 3: one ack stays `sent`); read receipt from all others → `read` even without ack; failed send → `failed`.
- [ ] Unit (Review Focus 1): send while client offline → one local event `sending`; on reconnect exactly one server event with the same txn id.
- [ ] Integration: A sends text to B; B sees plaintext; A's tick goes sent → delivered → read after B `markRead`; reply carries `m.relates_to.m.in_reply_to`; edit replaces body on B; reaction appears on B; delete redacts on B; B's typing visible to A; presence/last seen visible with privacy toggle off.
- [ ] UI: bubbles, swipe-to-reply, long-press menu (reply, react, edit, delete, copy), typing line, ticks, "edited", "This message was deleted". Commit.

### Task 6: Media — photos, videos, files, voice notes

**Files:** `app/lib/core/media.dart`, `app/lib/ui/screens/chat/{composer_attach.dart,voice_recorder.dart,media_viewer.dart}`, `app/test/media_test.dart`, `app/integration_test/media_test.dart`.

**Interfaces:** `Future<SendHandle> sendFile(roomId, XFile f, {String? caption})`; `SendHandle { Stream<double> progress; Future<void> cancel(); }`; `const kMaxUpload = 100 * 1024 * 1024`; `class TooLargeError`; voice notes recorded with `record` as Opus in Ogg (`audio/ogg`), event `m.audio` with `org.matrix.msc3245.voice` and duration + waveform.

- [ ] Unit (Review Focus 3): 101 MB file → `TooLargeError` before any network call; cancel mid-upload → no event sent; progress emits monotonic values to 1.0.
- [ ] Integration: A sends 3 MB file to B in encrypted room → B downloads, bytes equal; event has `file` (encrypted) not `url`; image has thumbnail; voice note duration > 0.
- [ ] UI: attach sheet (photo/video/file/camera), hold-to-record voice with slide-to-cancel, inline player, image/video viewer. Commit.

### Task 7: Devices — cross-signing, recovery key, QR verification, undecryptable recovery

**Files:** `app/lib/core/devices.dart`, `app/lib/ui/screens/devices/*`, `app/integration_test/devices_test.dart`.

**Interfaces:** `Future<String> setUpRecovery()` (bootstraps cross-signing + online key backup, returns recovery key shown once); `Future<void> unlockWithRecoveryKey(String key)`; `Stream<KeyVerification> incomingVerifications`; QR show/scan via SDK `KeyVerification` (`m.qr_code.show.v1`/`m.reciprocate.v1`) and SAS emoji fallback; `List<TalkDevice> devices()`; `removeDevice(deviceId)` (UIA with password).

- [ ] Integration: A sends 3 messages; A logs in on a second device A2 (new store) → messages show undecryptable placeholder; `unlockWithRecoveryKey` → all 3 decrypt **without restart** (Review Focus 2); A2 is cross-signed.
- [ ] UI: recovery key screen after sign-up ("This key lets you read your old messages on a new device"), linked devices list, "Link a device" QR show/scan, placeholder text "Waiting for this message's key". Commit.

### Task 8: Background sync and notifications

**Files:** `app/lib/background/{android_sync_service.dart,notifier.dart,linux_tray.dart}`, Android manifest (FOREGROUND_SERVICE, FOREGROUND_SERVICE_DATA_SYNC, RECEIVE_BOOT_COMPLETED, POST_NOTIFICATIONS, USE_FULL_SCREEN_INTENT, REQUEST_IGNORE_BATTERY_OPTIMIZATIONS), `app/lib/ui/screens/settings/background_guide.dart`, `app/test/notifier_test.dart`.

**Interfaces:** `NotificationContent? notificationFor(Event e, Room r, {required bool appInForeground, required String? openRoomId})`; `class Notifier { Future<void> show(NotificationContent c); }` dedup by eventId (persisted last-notified ids, last 500).

- [ ] Unit: no notification for own events, muted rooms, the open room in foreground, or already-notified event ids (Review Focus 4: replay after service restart → zero duplicates); group title "Sender in Group"; encrypted event shows decrypted body.
- [ ] Android: `flutter_foreground_task` service with persistent "Novrin Talk is connected" notification runs the SDK sync loop; restarts on boot and when killed (`stopWithTask=false`, auto-restart); guide screen opens battery-optimisation exemption and, on Xiaomi/POCO, the autostart page. Linux: tray icon with unread count, `flutter_local_notifications` Linux notifications.
- [ ] Commit. (Device behaviour verified in Task 12.)

### Task 9: Production server

**Files:** `server/quadlets/{novrin-talk.network,novrin-talk-postgres.container,novrin-talk-synapse.container,novrin-talk-livekit.container,novrin-talk-lkjwt.container,novrin-talk-coturn.container}`, `server/templates/*`, `server/render.py`, `server/install.sh`, `server/bin/talk-admin`, `server/tests/test_render.py`, `server/README.md`.

**Interfaces:** `render.py --server-name NAME --secrets DIR --out DIR` renders templates; `install.sh --server-name NAME` (root; required, no default, the only place the name is set; refuses to change the name of an existing install): checks Podman/Caddy, generates missing secrets (never overwrites), renders, installs quadlets to `/etc/containers/systemd/`, Caddy site to `/etc/caddy/Caddyfile.d/novrin-talk.caddy` (or imports from existing Caddyfile — check how Novrin Server's Caddy includes sites first), opens firewalld ports, starts units, prints router forwards, and adds `/var/lib/novrin-talk` (Postgres dump via `ExecStartPre` hook + media store) to the existing nightly restic backup paths. `talk-admin invite [--uses 1] [--days 7]`, `talk-admin invites`, `talk-admin revoke CODE`, `talk-admin reset-password USER` — via admin API on 127.0.0.1 with admin token from secrets.

- [ ] `test_render.py`: rendered Caddy site for the public name has no `/_synapse/admin` route and answers `/.well-known/matrix/client` with `m.homeserver` and `org.matrix.msc4143.rtc_foci` → `livekit` `livekit_service_url`; homeserver.yaml has registration tokens required, federation off, `max_upload_size: 100M`; no secret value appears in any file outside the secrets dir; rerender keeps existing secrets. FAIL → implement → PASS.
- [ ] `talk-admin backup FILE` / `talk-admin restore FILE`: Postgres dump, media store, Synapse signing key and secrets in one 0600 archive that restores on another machine. Test with containers: back up, restore into an empty stack, same user logs in and media bytes match.
- [ ] CI: `caddy validate` and `python3 -m unittest server/tests` in `ci.yml`.
- [ ] Check before install (read-only, on novrin): current Caddy config and what serves 443; `novrin-server list`. Record findings in server/README.
- [ ] Commit. (Install happens in Task 12 by the user.)

### Task 10: Calls — 1:1 and group, voice and video, ringing

**Files:** `app/lib/core/calls/{call_service.dart,rtc_call_service.dart,call_state.dart}`, `app/lib/ui/screens/call/*`, `app/test/call_state_test.dart`, dev LiveKit + lk-jwt added to `server/dev/up.sh`, `app/integration_test/call_signalling_test.dart`.

**Interfaces:** `abstract class CallService { Stream<IncomingCall> incoming; Future<ActiveCall> start(String roomId, {required bool video}); Future<ActiveCall> answer(IncomingCall c); Future<void> decline(IncomingCall c); }`; `ActiveCall { Stream<CallState> state; participants; toggleMute(); toggleCamera(); switchCamera(); setSpeaker(bool); hangUp(); }`; `enum CallPhase { ringing, connecting, connected, reconnecting, ended }`. Implementation: MatrixRTC membership (`org.matrix.msc3401.call.member`) with LiveKit focus from well-known; JWT from lk-jwt-service via Matrix OpenID token; ring via `org.matrix.msc4075.rtc.notification` (DM → ring, group → notify); media E2EE with per-participant keys sent as encrypted to-device events (SDK `EncryptionKeyProvider`).

- [ ] Unit `call_state_test.dart`: ringing times out after 45 s → ended (missed call event); decline → ended on caller; last other participant leaves a 1:1 → ended; network drop → reconnecting → connected.
- [ ] Integration (dev stack): A starts call in DM → B's `incoming` fires; B answers → both obtain LiveKit JWT and see each other as participants (headless audio off).
- [ ] Android: full-screen incoming call notification from the foreground service (accept/decline actions), CAMERA/RECORD_AUDIO/BLUETOOTH_CONNECT permissions. UI: call screen in glass style, grid for group. Commit.

### Task 11: Packaging, release CI, update check

**Files:** `.github/workflows/release.yml`, `app/android/app/build.gradle` signing config from env, `packaging/linux/novrin-talk.spec`, `packaging/linux/com.bjtm.novrin.talk.desktop`, icon set, `app/lib/core/update_check.dart`, `app/test/update_check_test.dart`.

**Interfaces:** `Future<UpdateInfo?> checkForUpdate(String currentVersion)` against `https://api.github.com/repos/efunnuga-bamidele/novrin-talk/releases/latest`; `bool isNewer(String a, String b)` semver.

- [ ] Unit: `isNewer('1.0.1','1.0.0')`, not newer for equal/older/pre-release; network failure → null, no crash.
- [ ] Replace the template's debug-key release signing in `app/android/app/build.gradle.kts` and the default launcher icons.
- [ ] `release.yml` on `v*.*.*` tags: Android APK signed from secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` (user sets them; if absent the job fails loudly, no unsigned fallback); Linux tarball + RPM; macOS unsigned `.zip` on `macos-latest`; `TALK_SERVER` from an optional repo variable; unset means the first-run server field is empty, so public builds do not reveal the home address. Original app icon (speech-glass emblem, Novrin colours).
- [ ] Commit.

### Task 12: Deploy and acceptance

- [ ] Create GitHub repo `efunnuga-bamidele/novrin-talk` (public), push, CI green.
- [ ] STOP: before any real account exists, ask the user to confirm the server name (own domain, a separate DuckDNS name for chat, or the planned sub-name, which shares its IP with the home VPN name so chat could not later move host alone). Permanent once accounts exist.
- [ ] User: runs `sudo server/install.sh --server-name <name>` in Konsole; sets router forwards (TCP 80/443/7881, UDP 50100–50200, UDP/TCP 3478); creates admin account via `talk-admin`. Check `https://talk.example.org/_matrix/client/versions` from mobile data → 200; `/_synapse/admin` from public → 404.
- [ ] Build Linux app and Android APK with `TALK_SERVER=talk.example.org`; install APK via adb on the user's phone.
- [ ] Acceptance (user + second account): sign up with invite; DM + group; text/reply/edit/delete/reaction; ticks reach read; photo, file, voice note; link Linux as second device via QR and see history; phone locked + app swiped away → notification arrives; reboot phone → notifications still arrive; 1:1 voice + video call and a 3-way group call phone (mobile data) ↔ Linux; tablet layout two-pane.
- [ ] Tag `v1.0.0`; write results to shared notes; open follow-up list for releases 2–4.

---

## Later releases (separate plans)

- **Release 2:** status/stories (24 h), disappearing messages, starred messages, local encrypted search, contacts with QR/invite links, chat export/restore, archive and mute.
- **Release 3:** app lock and per-chat lock (PIN/biometric), hidden chats; scheduled messages, polls, folders, pins, 2 GB files, screen sharing.
- **Release 4:** private AI helper on the home server (summaries, voice-note transcripts, translation, reply suggestions), on request only.
