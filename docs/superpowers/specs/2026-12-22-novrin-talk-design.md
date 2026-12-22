# Novrin Talk — design (22 Dec 2026)

Status: approved by the user on 22 Dec 2026.

## Intent

The user (BJTM Technologies, maker of Novrin) wants a private messenger of their own, for family and friends, with everything people expect from WhatsApp-style apps and more. It runs on the home server (the laptop `novrin`), so messages, media and calls never pass through someone else's company. Clients: Linux, macOS, Android phone, Android tablet.

Success: the family uses Novrin Talk instead of WhatsApp for daily chat and calls; it feels polished and lively (the Novrin "fluid glass" look), and nobody needs a VPN app to use it.

## Decisions made by the user

| Decision | Choice |
|---|---|
| Foundation | Matrix protocol underneath, Novrin's own Flutter app on top (own name, own look) |
| Name | **Novrin Talk** (Novrin family; package `com.bjtm.novrin.talk`) |
| Users and reach | Family and friends, sign-up by invite code; public HTTPS name, works anywhere without a VPN |
| First release | Messaging core **plus** 1:1 and group voice/video calls |
| Extras (later releases) | Private AI helper; chat lock & hidden chats; power tools (scheduled messages, polls, folders, pins, big files, screen sharing) |
| Not chosen | Home bot (HA alerts in chat) |

## Goals

- All the expected messenger features (list in "Releases").
- End-to-end encryption on by default for every chat and call; the server stores only ciphertext of messages and media.
- One codebase for all four platforms, phone and tablet layouts.
- Original brand: navy + blue→teal glass by default, the other Novrin colour styles switchable, dark and light.

## Non-goals

- Federation with other Matrix servers (off: a private family server; may be turned on later).
- Phone-number accounts / SMS verification (users have usernames; contacts found by username, QR code or invite link).
- iOS / iPhone (not asked for).
- Bridging to WhatsApp or other networks.

## Anti-goals (failure even if it works)

- Anything that looks like WhatsApp: no green, no WhatsApp name, logo, icons, layout copies or wording.
- Messages or keys stored in plain text on the server or on disk without the user's device lock.
- A server open to anyone: no open registration, no federation, no admin panel on the public name.
- Secrets in the repo or images (signing keys, passwords, registration shared secret).
- Starving the laptop: the whole stack should stay under ~1 GB RAM idle.

## Approaches considered

1. **Matrix + own Flutter app (chosen).** Proven E2EE (Olm/Megolm via vodozemac), groups, receipts, typing, presence, edits, reactions, redactions, multi-device with cross-signing, server-side key backup, MatrixRTC group calls via LiveKit. We build the app, brand and experience. Trade-off: Matrix's model (rooms, devices, verification) must be hidden behind a simple UX.
2. Fully custom server + Signal library. Total control; months more work; calls, device sync and backup from scratch; highest crypto risk.
3. Rebrand FluffyChat. Quickest, but starts as someone else's design; AGPL.

Within approach 1, my calls (builder may revisit with reason):
- **Server: Synapse + PostgreSQL**, not Continuwuity/Conduit: calls are in release 1 and Synapse is the server with proven MatrixRTC/LiveKit support (delayed events, MSC3757/MSC4140). ~300 MB RAM.
- **Calls: LiveKit SFU + `lk-jwt-service` + coturn (TURN)**, MatrixRTC signalling, Flutter `livekit_client`. 1:1 calls use the same path (one code path; works through mobile NAT).
- **Client SDK: famedly `matrix` Dart package + `flutter_vodozemac`**, local store in SQLite (encrypted with a key from the OS keystore: Android Keystore, libsecret on Linux, Keychain on macOS).
- **Sign-up: Synapse registration tokens** (one invite code per person, single-use, made by the admin with a small CLI). Login with username + password; no Matrix Authentication Service in release 1.

## Architecture

```
 phones / tablets / desktops (Flutter app "Novrin Talk")
        │ HTTPS 443                      │ WebRTC media (UDP/TCP)
        ▼                                ▼
 Caddy (public name, Let's Encrypt)   LiveKit SFU ── coturn (TURN)
   ├── /_matrix, /_synapse/client ──► Synapse ── PostgreSQL
   ├── /.well-known/matrix/client (points apps at the server + LiveKit)
   └── /livekit/jwt ──► lk-jwt-service (Matrix OpenID → LiveKit token)
 Push: none via Google. Android app keeps its own sync connection in a
       foreground service; desktops sync while running.
```

- Public name: `talk.example.org` (DuckDNS already points at home). Matrix user IDs look like `@alice:talk.example.org`; the app shows only "alice".
- Router forwards the user sets: TCP 443 (+80 for certificate renewal, or DNS challenge with the DuckDNS token kept on the server), TCP 7881 and a small UDP range (e.g. 50100–50200) for LiveKit, UDP/TCP 3478 for TURN.
- Deployment: rootful Podman Quadlets in the same style as Novrin Server (containers publish on 127.0.0.1 only; Caddy in front; secrets generated on the machine into `/var/lib/novrin-talk/secrets/`, 0600, never in the repo). Lives in the `novrin-talk` repo under `server/`, with an `install.sh` the user runs with sudo in Konsole. Can later be adopted into the Novrin Server catalog as app `talk`.
- Admin endpoints (`/_synapse/admin`) only on LAN/Tailscale, never the public name. Federation listener off. fail2ban jail on the login endpoint.
- Backups: Synapse's Postgres and media store join the existing nightly restic backup.

## The app

- **Layouts:** phone = list → chat; tablet and desktop = two panes (chat list + chat), three panes on wide screens (chat info).
- **Look:** Novrin design tokens (`mockups/design-tokens.md` in the shared notes): glass tiles over deep gradient, spring motion, glowing round action button (new chat / call), colour styles navy/teal (default), violet/magenta, emerald/teal, ember. Respects reduced motion. Original icons and wording. A mockup is made and approved before the UI is built.
- **First run:** server is pre-filled (`talk.example.org`); sign up with invite code, username, display name, password, photo. Then "set up a recovery key" (Matrix secure backup) explained simply: "This key lets you read your old messages on a new device."
- **Linked devices:** add a device by scanning a QR code on the existing device (Matrix QR verification + cross-signing); history comes from key backup.
- **Notifications:** message content is decrypted on the device; the server/push service only ever sees "you have a new event in room X".

## Releases

**Release 1 (MVP: this session must deliver, running on Linux and Android against the home server):**
accounts with invite code; profile name and photo; 1:1 and group chats (create, add/remove members, admins, group name/photo/description); E2EE everywhere; sent/delivered/read ticks; typing and online/last seen (with privacy toggle); replies, reactions, edit, delete for everyone; photos, videos, files, voice notes (hold to record), with in-chat viewer and player; notifications; linked devices with QR verification; recovery key / key backup; 1:1 and group voice and video calls (ringing, mute, camera switch, speaker); dark/light and colour styles; Android phone and tablet, Linux, macOS (macOS built in CI on GitHub's Mac runners, unsigned; not hand-tested). Ticks: one = reached the server; two grey = delivered (recipient's device sent an encrypted to-device "delivered" acknowledgement, a small Novrin Talk extension since Matrix has none; in groups, when every member has a device that acked); two coloured = read (Matrix read receipt). Other Matrix clients simply never send the ack.

**Release 2:** status / stories (24 h photo/text posts to contacts), disappearing messages (per-chat timer), starred messages, full message search (local encrypted index on each device), contacts screen with QR and invite links, chat export and restore, archived and muted chats.

**Release 3 (extras):** app lock and per-chat lock (PIN / fingerprint), hidden chats behind a code; scheduled messages, polls, chat folders, pinned messages, files up to 2 GB, screen sharing in calls.

**Release 4 (extras):** private AI helper on the home server (local model, e.g. the llama-server already used by ECHO, and whisper for voice notes): summarise a chat, voice note to text, translate, suggest replies. Runs only when the user asks; the device sends only the selected messages to the user's own server, over TLS.

## Repo, tests, CI

- New public repo `efunnuga-bamidele/novrin-talk` (separate from the OS repo). Layout: `app/` (Flutter), `server/` (quadlets, Caddy snippet, Synapse/LiveKit/coturn config templates, install script, `talk-admin` CLI for invite codes), `docs/`.
- Tests: Dart unit tests for app logic (view models, formatting, state); widget tests for main screens; **integration test** that starts Synapse + Postgres in containers and has two headless clients exchange an encrypted message, a reaction, an edit and a file, and checks receipts; server config check (Synapse config validates, Caddy config `caddy validate`).
- CI (GitHub Actions): analyze + unit/widget tests; integration test against Synapse service container; build Android APK, Linux bundle/RPM, macOS app (unsigned) as artifacts. Releases by pushing `vX.Y.Z` tags, like `novrin-memory-guard`. Android release signing uses the user's keystore through GitHub secrets the user sets; I never handle the keystore.
- Done for release 1: tests green in CI; server running on `novrin`; the user and a second account chat, send media and call between Linux and an Android phone over mobile data (off home Wi-Fi).

## Left to the builder

Exact package versions; folder structure inside `app/`; state management (my lean: Riverpod); exact LiveKit UDP range; how voice notes are encoded (Opus/Ogg preferred); thumbnail generation; Linux packaging details (RPM like Novrin VPN, plus tarball).

## Decided after the builder check

User's answers (22 Dec):
- **Push: built-in, no Google.** Android keeps a persistent sync connection to Synapse in a foreground service ("Novrin Talk is connected" notification), starts on boot, and walks the user through battery-optimisation exemption (POCO/Xiaomi autostart included). Incoming calls ring with a full-screen call notification from that service. No Firebase, no Sygnal, no ntfy distributor. Desktop apps sync while running (tray on Linux).
- **Server name: `talk.example.org`**, permanent. Accepted that it cannot move to another domain later.
- **Licence: AGPL-3.0** for the app (required by the famedly `matrix` SDK). Server configs in the same repo, same licence.

My calls (check while reading):
- **Delivered ticks** via the encrypted to-device acknowledgement above.
- **Public exposure:** the router forwards 443 (and 80 for certificate renewal) to Caddy, which serves the public name only for Novrin Talk's routes; every other site keeps its LAN/Tailscale host match, so nothing else becomes reachable. Before forwarding, the existing Caddy config on `novrin` is checked, and public IPv4 (no CGNAT) is confirmed by testing from mobile data (the WireGuard forward already works, which suggests it is fine).
- **Server address not committed:** the repo holds a placeholder; the address is a build setting (`--dart-define`) and editable on the first-run screen. Admin CLI and secrets stay on the server.
- **Android distribution:** signed APK on the repo's GitHub Releases (signed in CI with the user's keystore secrets the user sets), with an in-app "update available" check against the latest release. No Play Store or F-Droid in release 1.
- **macOS:** unsigned app built in CI; opened with right-click → Open. Signing needs an Apple Developer account, later if wanted.
