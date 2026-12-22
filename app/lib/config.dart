/// Server name offered on the first-run screen, where the user can change it.
/// Set at build time with `--dart-define=TALK_SERVER=<name>`.
const String kDefaultServer = String.fromEnvironment(
  'TALK_SERVER',
  defaultValue: 'talk.example.org',
);
