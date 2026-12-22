// A kept session on a fake network. The encryption library is faked too: it is
// built with the app only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' hide Level;
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';
// ignore: implementation_imports, the only way to fake the library.
import 'package:vodozemac/src/generated/bindings.dart';
// ignore: implementation_imports
import 'package:vodozemac/src/generated/frb_generated.dart';

const _pickle = 'stored olm account';

class FakeAccount extends Fake implements VodozemacAccount {
  @override
  String pickleEncrypted({required Object? pickleKey}) => _pickle;
}

/// Loads a stored account, and can do nothing else.
class FakeVodozemac extends Fake implements RustLibApi {
  @override
  VodozemacAccount crateBindingsVodozemacAccountFromPickleEncrypted({
    required String pickle,
    required Object? pickleKey,
  }) => FakeAccount();
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('talk_session_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  final keys = FixedKeyProvider(Uint8List(32));

  /// `host path` of every request.
  late List<String> requests;

  /// Where `.well-known` of example.org points to, if anywhere.
  String? delegatedTo;
  setUp(() {
    requests = [];
    delegatedTo = null;
  });

  /// Every server answers `/versions`, and has ended all sessions.
  Future<http.Response> network(http.Request request) async {
    final path = request.url.path;
    requests.add('${request.url.host} $path');
    http.Response json(int status, Object body) =>
        http.Response(jsonEncode(body), status);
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

  /// A client whose session at `matrix.example.org`, of an account at
  /// `example.org`, the server has ended.
  Future<TalkClient> endedSession() async {
    final database = await MatrixSdkDatabase.init(
      'talk',
      database: await openTalkStore('talk', keys, directory: dir),
    );
    await database.storeClient(
      homeserverUrl: 'https://matrix.example.org',
      token: 'token',
      userId: UserId('@ada:example.org'),
      deviceId: DeviceId('DEVICE'),
      olmAccount: _pickle,
    );
    await database.close();

    final client = await TalkClient.open(
      name: 'talk',
      keys: keys,
      directory: dir,
      initEncryption: () async => RustLib.initMock(api: FakeVodozemac()),
      transport: MockClient(network),
    );
    addTearDown(client.dispose);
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
}
