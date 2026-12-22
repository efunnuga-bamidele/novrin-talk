import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';

export 'dropping_proxy.dart';

/// The dev server (server/dev/up.sh). Its server name is `localhost`.
const testServer = String.fromEnvironment(
  'TALK_TEST_SERVER',
  defaultValue: 'http://127.0.0.1:8008',
);

const testPassword = 'correct horse battery';

final _random = Random.secure();

/// The server keeps its accounts between runs, so names must not repeat.
String uniqueName([String prefix = 'user']) =>
    '$prefix${DateTime.now().millisecondsSinceEpoch}${_random.nextInt(10000)}';

/// A new invite code, good for [uses] accounts, until [expires] if given.
Future<String> newInviteCode({int uses = 1, DateTime? expires}) async {
  final script = Platform.environment['TALK_MAKE_TOKEN'];
  if (script == null) {
    fail('TALK_MAKE_TOKEN is not set; start with tool/integration_test.sh');
  }
  final result = await Process.run(script, [
    '$uses',
    if (expires != null) '${expires.millisecondsSinceEpoch}',
  ]);
  if (result.exitCode != 0) fail('make_token.sh failed: ${result.stderr}');
  return (result.stdout as String).trim();
}

/// Waits until [condition] holds, and fails naming [what] if it never does.
Future<void> waitFor(
  FutureOr<bool> Function() condition, {
  required String what,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final watch = Stopwatch()..start();
  while (!await condition()) {
    if (watch.elapsed > timeout) fail('Timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// One installation of the app: its own data directory and store key. Closed
/// and deleted at the end of the test.
class TestDevice {
  TestDevice()
    : directory = Directory.systemTemp.createTempSync('talk_it_'),
      _key = Uint8List.fromList(
        List.generate(32, (_) => _random.nextInt(256)),
      ) {
    addTearDown(() async {
      await close();
      directory.deleteSync(recursive: true);
    });
  }

  static const storeName = 'talk';

  final Directory directory;
  final Uint8List _key;
  TalkClient? _open;

  StoreKeyProvider get keys => FixedKeyProvider(_key);

  TalkClient get client => _open!;

  /// Starts the app on this device, after closing it if it was running.
  Future<TalkClient> start() async {
    await close();
    return _open = await TalkClient.open(
      name: storeName,
      keys: keys,
      directory: directory,
    );
  }

  Future<void> close() async {
    final client = _open;
    _open = null;
    await client?.dispose();
  }
}

/// A signed-in user with a device.
class TestUser {
  TestUser._(this.name, this.device);

  final String name;
  final TestDevice device;

  TalkClient get client => device.client;
}

/// Creates [count] new accounts, each signed in on a device of its own.
Future<List<TestUser>> createUsers(int count, {String? server}) async {
  final code = await newInviteCode(uses: count);
  return [for (var i = 0; i < count; i++) await _createUser(code, server)];
}

Future<TestUser> _createUser(String code, String? server) async {
  final user = TestUser._(uniqueName(), TestDevice());
  final client = await user.device.start();
  await client.connect(server ?? testServer);
  await client.register(
    inviteCode: code,
    username: user.name,
    password: testPassword,
    displayName: user.name,
  );
  return user;
}
