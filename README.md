# Novrin Talk

A self-hosted, end-to-end encrypted messenger for family and friends: a Flutter
app for Android, Linux and macOS, talking to a Matrix (Synapse) server you run
yourself.

## Status

In development. There is no release yet, and the app cannot send messages.

## Tests

With the Flutter version pinned in `.github/workflows/ci.yml`:

```sh
cd app
flutter pub get
flutter analyze
flutter test
```

The server name defaults to the placeholder `talk.example.org`; set your own
with `--dart-define=TALK_SERVER=<name>`.

The dev server for tests needs Podman: `server/dev/up.sh`, then
`server/dev/smoke.sh`; `server/dev/down.sh --wipe` removes it and its data.

## Licence

AGPL-3.0. See [LICENSE](LICENSE).
