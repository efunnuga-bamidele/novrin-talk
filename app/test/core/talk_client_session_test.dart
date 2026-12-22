// Signing in and kept sessions, on a fake network and with a fake encryption
// library.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' hide Level;
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fake_vodozemac.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('talk_session_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  final keys = FixedKeyProvider(Uint8List(32));

  /// `host path` of every request.
  late List<String> requests;

  /// What the servers answer instead of the usual, by the end of the path.
  late Map<String, http.Response Function(http.Request)> answers;

  /// Where `.well-known` of example.org points to, if anywhere.
  String? delegatedTo;
  setUp(() {
    requests = [];
    answers = {};
    FakeVodozemac.instance.calls.clear();
    delegatedTo = null;
  });

  http.Response json(int status, Object? body) =>
      http.Response(jsonEncode(body), status);

  /// Every server answers `/versions`, and has ended all sessions.
  Future<http.Response> network(http.Request request) async {
    final path = request.url.path;
    requests.add('${request.url.host} $path');
    for (final MapEntry(key: end, value: answer) in answers.entries) {
      if (path.endsWith(end)) return answer(request);
    }
    if (path == '/.well-known/matrix/client') {
      return request.url.host == 'example.org' && delegatedTo != null
          ? json(200, {
              'm.homeserver': {'base_url': delegatedTo},
            })
          : http.Response('', 404);
    }
    if (path == '/_matrix/client/versions') {
      return json(200, {
        'versions': ['v1.11'],
      });
    }
    if (path.endsWith('/login')) return json(403, {'errcode': 'M_FORBIDDEN'});
    return json(401, {'errcode': 'M_UNKNOWN_TOKEN', 'error': 'Unknown token'});
  }

  Future<TalkClient> open() async {
    final client = await TalkClient.open(
      name: 'talk',
      keys: keys,
      directory: dir,
      initEncryption: FakeVodozemac.load,
      transport: MockClient(network),
    );
    addTearDown(client.dispose);
    return client;
  }

  /// Runs [action] on the store, which no client may have open.
  Future<T> inStore<T>(Future<T> Function(Database, DatabaseApi) action) async {
    final store = await openTalkStore('talk', keys, directory: dir);
    final database = await MatrixSdkDatabase.init('talk', database: store);
    try {
      return await action(store, database);
    } finally {
      await database.close();
    }
  }

  /// Stores a session at `matrix.example.org`, of an account at `example.org`.
  Future<void> storeSession({required String? olmAccount}) => inStore(
    (_, database) => database.storeClient(
      homeserverUrl: 'https://matrix.example.org',
      token: 'token',
      userId: UserId('@ada:example.org'),
      deviceId: DeviceId('DEVICE'),
      olmAccount: olmAccount,
    ),
  );

  /// A client whose session the server has ended.
  Future<TalkClient> endedSession() async {
    await storeSession(olmAccount: storedOlmAccount);
    final client = await open();
    final ended = client.onSessionState.firstWhere(
      (state) => state == SessionState.signedOutByServer,
    );
    expect(await client.restore(), isTrue);
    await ended.timeout(const Duration(seconds: 10));
    requests.clear();
    return client;
  }

  final otherServer = throwsA(
    isA<OtherServer>().having((e) => e.serverName, 'name', 'example.org'),
  );

  test('an ended session is not taken to another server', () async {
    final client = await endedSession();

    for (final server in [
      'other.example.net',
      'https://matrix.example.org:8448',
    ]) {
      await expectLater(client.connect(server), otherServer, reason: server);
    }
    expect(requests.where((r) => r.contains('/_matrix/')), isEmpty);
    await expectLater(
      client.login('ada', 'password'),
      throwsA(isA<WrongPassword>()),
    );
    expect(requests.last, 'matrix.example.org /_matrix/client/v3/login');

    await client.connect('matrix.example.org');
    await client.connect('example.org');
  });

  test('it can move where the domain of the account points to', () async {
    final client = await endedSession();
    delegatedTo = 'https://new.example.org';

    await client.connect('new.example.org');
    await expectLater(
      client.login('ada', 'password'),
      throwsA(isA<WrongPassword>()),
    );
    expect(requests.last, 'new.example.org /_matrix/client/v3/login');
    await expectLater(client.connect('other.example.org'), otherServer);
  });

  group('of a sign-up', () {
    const token = 'm.login.registration_token';

    /// The answer of a server that wants [stages], of which [done] are done.
    http.Response wants(List<String> stages, {List<String> done = const []}) =>
        json(401, {
          'session': 'uia session',
          'flows': [
            {'stages': stages},
          ],
          'completed': done,
          'params': <String, Object?>{},
        });

    /// How many attempts are kept after the server refused one.
    Future<int> keptAfterRefusal() async {
      final client = await open();
      await client.connect('example.org');
      await expectLater(
        client.register(
          inviteCode: 'code',
          username: 'ada',
          password: 'password',
          displayName: 'Ada',
        ),
        throwsA(
          isA<AuthRefused>().having((e) => e.code, 'code', 'M_UNRECOGNIZED'),
        ),
      );
      await client.dispose();
      return inStore(
        (store, _) async =>
            (await store.query('talk_pending_registration')).length,
      );
    }

    test('nothing is kept when the app cannot do a stage', () async {
      answers['/register'] = (_) => wants(['m.login.recaptcha']);
      expect(await keptAfterRefusal(), 0);
    });

    test('nor when that shows after the code was sent', () async {
      answers['/register'] = (request) => request.body.contains(token)
          ? wants([token, 'm.login.recaptcha'], done: [token])
          : wants([token]);
      expect(await keptAfterRefusal(), 0);
    });

    test('the session that holds the code is kept', () async {
      answers['/register'] = (_) => wants([token]);
      expect(await keptAfterRefusal(), 1);
    });
  });

  test('a server has to name a version that the app supports', () async {
    final client = await open();
    for (final answer in [
      <String, Object?>{},
      {'versions': null},
      {'versions': 'v1.11'},
      {
        'versions': [1],
      },
      {'versions': <String>[]},
      {
        'versions': ['r0.6.1', 'v9.1'],
      },
      ['v1.11'],
      null,
    ]) {
      answers['/versions'] = (_) => json(200, answer);
      await expectLater(
        client.connect('example.org'),
        throwsA(isA<ServerUnreachable>()),
        reason: '$answer',
      );
    }
    await expectLater(client.login('ada', 'password'), throwsStateError);

    answers.clear();
    await client.connect('example.org');
  });

  test('a server that wants a pause says how long', () async {
    final client = await open();
    await client.connect('example.org');
    Matcher waits(Duration time) => throwsA(
      isA<TooManyAttempts>().having((e) => e.retryAfter, 'retryAfter', time),
    );

    const refusal = {'errcode': 'M_LIMIT_EXCEEDED', 'error': 'Too fast'};
    answers['/login'] = (_) => json(429, {...refusal, 'retry_after_ms': 7000});
    await expectLater(
      client.login('ada', 'password'),
      waits(const Duration(seconds: 7)),
    );

    // The SDK's exception does not have the headers.
    answers['/login'] = (_) =>
        http.Response(jsonEncode(refusal), 429, headers: {'retry-after': '30'});
    await expectLater(
      client.login('ada', 'password'),
      waits(const Duration(seconds: 30)),
    );
  });

  test('a session without its keys is reported and kept', () async {
    await storeSession(olmAccount: null);
    Future<Map<String, Object?>?> stored() =>
        inStore((_, database) => database.getClient('talk'));
    final before = await stored();
    expect(before, containsPair('token', 'token'));

    final client = await open();
    await expectLater(client.restore(), throwsA(isA<SessionUnreadable>()));
    // The SDK would make new keys, and publish them under the old device.
    expect(FakeVodozemac.instance.calls, isEmpty);
    expect(requests, isEmpty);
    await client.dispose();
    expect(await stored(), before);
  });
}
