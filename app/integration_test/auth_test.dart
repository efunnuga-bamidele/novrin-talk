// Against a real server; start with tool/integration_test.sh.
// Longer than usual: the server may hold a sync for 30 seconds.
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vodozemac/vodozemac.dart' as vodozemac;
// ignore: implementation_imports, the only way to unload the library.
import 'package:vodozemac/src/generated/frb_generated.dart' show RustLib;

import 'support/harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late TestDevice device;
  late String name;
  setUp(() {
    device = TestDevice();
    name = uniqueName();
  });

  Future<DroppingProxy> startProxy() async {
    final proxy = await DroppingProxy.start(testServer);
    addTearDown(proxy.stop);
    return proxy;
  }

  Future<void> register(
    TalkClient client,
    String code, {
    String? username,
    String password = testPassword,
  }) => client.register(
    inviteCode: code,
    username: username ?? name,
    password: password,
    displayName: 'Ada L.',
  );

  /// Opens the store of the closed [device] next to the app.
  Future<T> inStore<T>(Future<T> Function(Database db) action) async {
    final db = await openTalkStore(
      TestDevice.storeName,
      device.keys,
      directory: device.directory,
    );
    try {
      return await action(db);
    } finally {
      await db.close();
    }
  }

  Future<List<String>> tables(Database db) async => [
    for (final row in await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    ))
      row['name']! as String,
  ];

  Future<int> storedRows() => inStore((db) async {
    var rows = 0;
    for (final table in await tables(db)) {
      rows += (await db.query(table)).length;
    }
    return rows;
  });

  Future<Object?> stored(String key) => inStore((db) async {
    final rows = await db.query('box_client', where: 'k = ?', whereArgs: [key]);
    return rows.single['v'];
  });

  Future<int> pendingRows() => inStore(
    (db) async => (await db.query('talk_pending_registration')).length,
  );

  Future<void> leavePending() => inStore(
    (db) => db.insert('talk_pending_registration', {
      'server': testServer,
      'code': 'some code',
      'session': 'some session',
      'password': testPassword,
      'created': DateTime.now().millisecondsSinceEpoch,
    }),
  );

  /// A signed-in client on [device], connected to [server].
  Future<TalkClient> signedIn([String server = testServer]) async {
    final client = await device.start();
    await client.connect(server);
    await register(client, await newInviteCode());
    return client;
  }

  matrix.MatrixApi apiWith(String token) =>
      matrix.MatrixApi(homeserver: Uri.parse(testServer), accessToken: token);

  final throwsUnknownToken = throwsA(
    isA<matrix.MatrixException>().having(
      (e) => e.errcode,
      'errcode',
      'M_UNKNOWN_TOKEN',
    ),
  );

  bool isStage(http.Request request, String stage) =>
      request.url.path.endsWith('/register') &&
      request.body.contains('"$stage"');

  test('registers, logs out and logs in again', () async {
    final client = await device.start();
    expect(await client.restore(), isFalse);
    await client.connect(testServer);
    await register(client, await newInviteCode());

    expect(client.userId, '@$name:localhost');
    expect(client.raw.encryptionEnabled, isTrue);
    // Others can only encrypt to this device if its keys are published.
    final keys = await client.raw.queryKeys({client.raw.userID!: []});
    expect(
      keys.deviceKeys![client.raw.userID!]!.keys,
      contains(client.raw.deviceID),
    );
    final profile = await client.raw.getUserProfile(client.raw.userID!);
    expect(profile.displayname, 'Ada L.');

    await client.logout();
    expect(client.userId, isNull);

    await client.login(name, testPassword);
    expect(client.userId, '@$name:localhost');
    expect(client.raw.encryptionEnabled, isTrue);
  });

  test('changes the profile', () async {
    final [user] = await createUsers(1);
    final id = user.client.raw.userID!;
    final avatar = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
      'WjR9awAAAABJRU5ErkJggg==',
    );
    await user.client.setProfile(displayName: 'New name', avatar: avatar);

    final field = await user.client.raw.getProfileField(id, 'displayname');
    expect(field['displayname'], 'New name');
    final picture = await user.client.raw.getProfileField(id, 'avatar_url');
    expect(picture['avatar_url'], startsWith('mxc://localhost/'));
  });

  test('restores the same device, also while the server is down', () async {
    final proxy = await startProxy();
    var client = await device.start();
    await client.connect(proxy.url);
    await register(client, await newInviteCode());
    final deviceId = client.raw.deviceID;

    client = await device.start();
    expect(await client.restore(), isTrue);
    expect(client.raw.deviceID, deviceId);
    expect(client.userId, '@$name:localhost');
    await client.onSync.first.timeout(const Duration(seconds: 20));

    await device.close();
    await proxy.stop();
    client = await device.start();
    expect(await client.restore(), isTrue);
    expect(client.raw.deviceID, deviceId);
    expect(client.raw.encryptionEnabled, isTrue);
  });

  test('a session that cannot be opened is not deleted', () async {
    final client = await device.start();
    await client.connect(testServer);
    await register(client, await newInviteCode());
    await device.close();
    await inStore(
      (db) => db.update(
        'box_client',
        {'v': 'damaged'},
        where: 'k = ?',
        whereArgs: ['olm_account'],
      ),
    );
    final before = await storedRows();

    final again = await device.start();
    await expectLater(again.restore(), throwsA(isA<SessionUnreadable>()));
    expect(await storedRows(), before);
  });

  test('without encryption nothing is started and nothing is lost', () async {
    // The library can only go missing by hand; opening the app loads it again.
    void unload() => RustLib.dispose();
    addTearDown(() async => (await TestDevice().start()).dispose());

    var client = await device.start();
    await client.connect(testServer);
    unload();
    await expectLater(
      register(client, await newInviteCode()),
      throwsA(isA<EncryptionUnavailable>()),
    );
    expect(client.sessionState, SessionState.signedOut);
    expect(client.raw.isLogged(), isFalse);

    client = await device.start();
    await client.connect(testServer);
    unload();
    await expectLater(
      client.login(name, testPassword),
      throwsA(isA<EncryptionUnavailable>()),
    );
    expect(client.raw.isLogged(), isFalse);

    client = await device.start();
    await client.connect(testServer);
    await client.login(name, testPassword);
    await device.close();
    final before = (await storedRows(), await stored('olm_account'));

    client = await device.start();
    unload();
    expect(vodozemac.isInitialized(), isFalse);
    await expectLater(client.restore(), throwsA(isA<EncryptionUnavailable>()));
    expect(client.sessionState, SessionState.signedOut);
    await device.close();
    expect((await storedRows(), await stored('olm_account')), before);
  });

  test('the server cannot be changed while signed in', () async {
    final client = await signedIn();
    final homeserver = client.raw.homeserver;
    final other = await startProxy();
    final url = other.url;

    await expectLater(client.connect(url), throwsStateError);
    await other.stop();
    await expectLater(client.connect(url), throwsStateError);

    expect(other.log, isEmpty);
    expect(client.raw.homeserver, homeserver);
    // The sync still runs: this comes back through it.
    await client.raw.setAccountData(client.raw.userID!, 'org.test', {'a': 1});
    await waitFor(
      () => client.raw.accountData.containsKey('org.test'),
      what: 'a sync',
    );
  });

  test('a server is tried without the client that holds the session', () async {
    final proxy = await startProxy();
    final client = await signedIn(proxy.url);
    final homeserver = client.raw.homeserver;
    await apiWith(client.raw.accessToken!).logoutAll();
    await waitFor(
      () => client.sessionState == SessionState.signedOutByServer,
      what: 'the end of the session',
      timeout: const Duration(seconds: 40),
    );

    await client.connect(proxy.url);
    expect(client.raw.homeserver, homeserver);
    // Not the server this session came from, though it has the same accounts.
    await expectLater(client.connect(testServer), throwsA(isA<OtherServer>()));
    expect(client.raw.homeserver, homeserver);
    final address = proxy.url;
    await proxy.stop();
    await expectLater(
      client.connect(address),
      throwsA(isA<ServerUnreachable>()),
    );
    expect(client.raw.homeserver, homeserver);
  });

  test('calls that overlap wait for each other', () async {
    await signedIn();
    await device.close();
    final before = await stored('olm_account');

    var client = await device.start();
    expect(await Future.wait([client.restore(), client.restore()]), [
      true,
      true,
    ]);
    expect(client.raw.encryptionEnabled, isTrue);

    // Closing the app while it is still opening the session.
    client = await device.start();
    final restoring = client.restore();
    await device.close();
    await restoring.then((_) {}, onError: (_) {});
    expect(await stored('olm_account'), before);
    expect(await (await device.start()).restore(), isTrue);
  });

  test('a sign-in that is cut short leaves the store usable', () async {
    final proxy = await startProxy();
    final client = await device.start();
    await client.connect(proxy.url);
    final code = await newInviteCode();
    // The SDK has started the session, and waits for this answer.
    final uploading = Completer<void>();
    proxy.onAnswer = (request, _) {
      if (request.url.path.endsWith('/keys/upload') && !uploading.isCompleted) {
        uploading.complete();
      }
    };
    final registering = register(client, code);
    final failed = expectLater(registering, throwsA(isA<ServerUnreachable>()));
    await uploading.future;
    await device.close();
    await failed;
    // Not deleted, and nothing of the session that did not start.
    expect(await inStore(tables), contains('talk_pending_registration'));
    expect(await pendingRows(), 1);

    final again = await device.start();
    await again.connect(proxy.url);
    await register(again, code);
    expect(again.sessionState, SessionState.signedIn);
  });

  test('signing in does not replace a session nobody restored', () async {
    await signedIn();
    await device.close();
    final before = await stored('olm_account');

    for (final signIn in [
      (TalkClient client) => client.login(name, testPassword),
      (TalkClient client) => register(client, 'code', username: uniqueName()),
    ]) {
      final client = await device.start();
      await expectLater(signIn(client), throwsStateError);
      expect(client.userId, '@$name:localhost');
      await device.close();
      expect(await stored('olm_account'), before);
    }
  });

  test('a restored session deletes what a sign-up left behind', () async {
    await signedIn();
    await device.close();
    await leavePending();

    expect(await (await device.start()).restore(), isTrue);
    await device.close();
    expect(await pendingRows(), 0);
  });

  test('logout while signed out deletes an unfinished sign-up', () async {
    await device.start();
    await device.close();
    await leavePending();

    final client = await device.start();
    expect(await client.restore(), isFalse);
    await client.logout();
    await device.close();
    expect(await pendingRows(), 0);
  });

  group('when the server ends the session', () {
    late TalkClient ada;
    late TalkClient bob;
    late DroppingProxy proxy;
    late matrix.Room adasRoom;
    late String before;

    // Bob is on [device], behind the proxy, and has read a message from Ada.
    setUp(() async {
      ada = (await createUsers(1)).single.client;
      proxy = await startProxy();
      bob = await signedIn(proxy.url);
      final roomId = await ada.raw.startDirectChat(
        bob.raw.userID!,
        enableEncryption: true,
      );
      await waitFor(
        () => bob.raw.getRoomById(roomId) != null,
        what: 'the invitation',
      );
      await bob.raw.getRoomById(roomId)!.join();
      adasRoom = ada.raw.getRoomById(roomId)!;
      await waitFor(
        () => adasRoom.summary.mJoinedMemberCount == 2,
        what: 'Bob to join',
      );
      expect(adasRoom.encrypted, isTrue);
      before = (await adasRoom.sendTextEvent('before'))!;
      await waitFor(
        () => bob.raw.getRoomById(roomId)?.lastEvent?.body == 'before',
        what: 'the first message',
      );
    });

    Future<void> untilEnded() => waitFor(
      () => bob.sessionState == SessionState.signedOutByServer,
      what: 'the end of the session',
      timeout: const Duration(seconds: 40),
    );

    Future<void> canRead(String eventId, String text) => waitFor(() async {
      final room = bob.raw.getRoomById(adasRoom.id);
      return (await room?.getEventById(matrix.EventId(eventId)))?.body == text;
    }, what: 'the message "$text"');

    for (final (how, end) in [
      (
        'and deletes the device',
        () => apiWith(bob.raw.accessToken!).logoutAll(),
      ),
      (
        'and keeps the device',
        () async => proxy.endSession(bob.raw.accessToken!, soft: false),
      ),
      (
        'as a soft logout',
        () async => proxy.endSession(bob.raw.accessToken!, soft: true),
      ),
    ]) {
      test('$how, the same user continues with everything', () async {
        final states = <SessionState>[];
        bob.onSessionState.listen(states.add);
        final deviceId = bob.raw.deviceID;
        final identity = bob.raw.encryption!.olmManager.identityKey;
        await end();
        // Ends the sync that was already waiting.
        await adasRoom.setTyping(true, timeout: 1000);
        await untilEnded();
        expect(bob.userId, '@$name:localhost');
        await canRead(before, 'before');
        // As on a server restored from a backup that is older than the filter.
        await bob.raw.database.storeSyncFilterId('9999');

        // A failed attempt changes nothing.
        await expectLater(
          bob.login(name, 'not the password'),
          throwsA(isA<WrongPassword>()),
        );
        proxy.dropNext((r, _) => r.url.path.endsWith('/keys/upload'));
        await expectLater(
          bob.login(name, testPassword),
          throwsA(isA<ServerUnreachable>()),
        );
        expect(bob.sessionState, SessionState.signedOutByServer);

        await bob.login(name, testPassword);
        await pumpEventQueue();
        expect(states, [SessionState.signedOutByServer, SessionState.signedIn]);
        expect(bob.raw.deviceID, deviceId);
        expect(bob.raw.encryption!.olmManager.identityKey, identity);
        await canRead(before, 'before');
        final keys = await ada.raw.queryKeys({bob.raw.userID!: []});
        expect(
          keys
              .deviceKeys![bob.raw.userID!]![deviceId]!
              .keys['curve25519:$deviceId'],
          identity,
        );

        // Twice, because the sync has to go on after the first one.
        for (final text in ['after', 'and later']) {
          await waitFor(() {
            final known = ada.raw.userDeviceKeys[bob.raw.userID];
            return known != null &&
                !known.outdated &&
                known.deviceKeys.containsKey(deviceId);
          }, what: "Ada's app to know Bob's device");
          await adasRoom.sendTextEvent(text);
          await waitFor(
            () => bob.raw.getRoomById(adasRoom.id)?.lastEvent?.body == text,
            what: 'the message "$text"',
          );
        }

        bob = await device.start();
        expect(await bob.restore(), isTrue);
        await canRead(before, 'before');
      });
    }

    test('another user has to log out first', () async {
      final other = (await createUsers(1)).single;
      final token = bob.raw.accessToken!;
      await apiWith(token).logoutAll();
      await untilEnded();
      await device.close();
      final rows = await storedRows();
      final account = await stored('olm_account');

      // The app does not know it yet when it starts.
      bob = await device.start();
      expect(await bob.restore(), isTrue);
      await untilEnded();
      final refused = throwsA(
        isA<OtherAccountOnDevice>().having((e) => e.username, 'name', name),
      );
      await expectLater(bob.login(other.name, testPassword), refused);
      await expectLater(
        register(bob, await newInviteCode(), username: uniqueName()),
        refused,
      );
      expect(bob.sessionState, SessionState.signedOutByServer);
      await canRead(before, 'before');
      await device.close();
      expect(await storedRows(), rows);
      expect(await stored('olm_account'), account);

      bob = await device.start();
      await bob.restore();
      await untilEnded();
      await bob.logout();
      expect(bob.sessionState, SessionState.signedOut);
      await device.close();
      expect(await storedRows(), 0);

      bob = await device.start();
      await bob.connect(testServer);
      await bob.login(other.name, testPassword);
      expect(bob.userId, '@${other.name}:localhost');
    });
  });

  test('says why an account cannot be created or opened', () async {
    final client = await device.start();
    await client.connect(testServer);
    final code = await newInviteCode();
    await register(client, code);
    await client.logout();

    await expectLater(
      client.login(name, 'not the password'),
      throwsA(isA<WrongPassword>()),
    );
    await expectLater(
      register(client, code, username: uniqueName()),
      throwsA(isA<InviteInvalid>()),
    );
    await expectLater(
      register(client, await newInviteCode()),
      throwsA(isA<UsernameTaken>()),
    );
    await expectLater(
      register(client, 'unknown', username: uniqueName()),
      throwsA(isA<InviteInvalid>()),
    );
    final expires = DateTime.now().add(const Duration(seconds: 2));
    final expired = await newInviteCode(expires: expires);
    await waitFor(
      () => DateTime.now().isAfter(expires.add(const Duration(seconds: 1))),
      what: 'the code to expire',
    );
    await expectLater(
      register(client, expired, username: uniqueName()),
      throwsA(isA<InviteInvalid>()),
    );
    expect(client.userId, isNull);
  });

  test('continues a registration after the token stage', () async {
    final proxy = await startProxy();
    final code = await newInviteCode();
    var client = await device.start();
    await client.connect(proxy.url);
    proxy.dropNext((r, _) => isStage(r, 'm.login.registration_token'));
    await expectLater(
      register(client, code),
      throwsA(isA<ServerUnreachable>()),
    );
    expect(proxy.dropped, 1);

    // Also after the app was restarted.
    client = await device.start();
    await client.connect(proxy.url);
    await register(client, code);
    expect(client.userId, '@$name:localhost');
  });

  group('when the final answer was lost', () {
    late String code;
    late TalkClient client;
    late DroppingProxy proxy;
    setUp(() async {
      proxy = await startProxy();
      code = await newInviteCode();
      client = await device.start();
      await client.connect(proxy.url);
      proxy.dropNext((r, status) => isStage(r, 'm.login.dummy'));
      await expectLater(
        register(client, code),
        throwsA(isA<ServerUnreachable>()),
      );
      expect(proxy.dropped, 1);
      expect(proxy.log.last, endsWith('/register 200'));
    });

    test('signs in to the account that was created', () async {
      await register(client, code);
      expect(client.userId, '@$name:localhost');
    });

    test('the password of the last attempt is the one that counts', () async {
      await register(client, code, password: 'another password');
      await client.logout();
      await client.login(name, 'another password');
      expect(client.userId, '@$name:localhost');
    });

    test('also after several interrupted changes of it', () async {
      bool isChange(http.Request r) => r.url.path.endsWith('/account/password');
      // The server makes this change, but not the next one.
      proxy.dropNext((r, status) => isChange(r) && status == 200);
      await expectLater(
        register(client, code, password: 'second password'),
        throwsA(isA<ServerUnreachable>()),
      );
      proxy.refuseNext(isChange);
      await expectLater(
        register(client, code, password: 'third password'),
        throwsA(isA<ServerUnreachable>()),
      );
      expect(proxy.dropped, 3);

      await register(client, code, password: 'fourth password');
      await client.logout();
      await client.login(name, 'fourth password');
      expect(client.userId, '@$name:localhost');
    });

    test('tells the name of the account when asked for another', () async {
      await expectLater(
        register(client, code, username: uniqueName()),
        throwsA(
          isA<AlreadyRegistered>().having((e) => e.username, 'username', name),
        ),
      );
      await register(client, code);
      expect(client.userId, '@$name:localhost');
    });
  });

  test('starts over when the server has forgotten the attempt', () async {
    final code = await newInviteCode();
    var client = await device.start();
    await client.connect(testServer);
    await device.close();
    await inStore(
      (db) => db.insert('talk_pending_registration', {
        'server': testServer,
        'code': code,
        'session': 'forgotten',
        'password': testPassword,
        'created': DateTime.now().millisecondsSinceEpoch,
      }),
    );

    client = await device.start();
    await client.connect(testServer);
    await register(client, code);
    expect(client.userId, '@$name:localhost');
  });

  for (final online in [true, false]) {
    test(
      'logout deletes local data, ${online ? 'online' : 'offline'}',
      () async {
        final proxy = await startProxy();
        final client = await device.start();
        await client.connect(proxy.url);
        await register(client, await newInviteCode());
        final states = <SessionState>[];
        client.onSessionState.listen(states.add);
        final token = client.raw.accessToken!;
        if (!online) await proxy.stop();
        await client.logout();
        expect(client.userId, isNull);
        final whoami = apiWith(token).getTokenOwner();
        await expectLater(whoami, online ? throwsUnknownToken : completes);
        expect(states, [SessionState.signedOut]);
        await device.close();

        expect(await storedRows(), 0);
        expect(await (await device.start()).restore(), isFalse);
      },
    );
  }

  test('secrets are not readable on disk, in errors or in logs', () async {
    final printed = <String>[];
    final secrets = <String>[testPassword];
    // Of the sign-ups. The server ties the invite code to them.
    final sessions = <String>{};
    await runZoned(
      () async {
        final proxy = await startProxy();
        proxy.onAnswer = (request, answer) {
          if (!request.url.path.endsWith('/register')) return;
          final json = jsonDecode(answer) as Map<String, Object?>;
          if (json['access_token'] case final String token) secrets.add(token);
          if (json['session'] case final String id) sessions.add(id);
        };
        final code = await newInviteCode();
        secrets.add(code);
        final client = await device.start();
        await client.connect(proxy.url);

        Future<void> failing(Future<void> Function() action) async {
          try {
            await action();
            fail('should not succeed');
          } on TalkAuthError catch (e, stackTrace) {
            printed.add('$e $stackTrace');
          }
        }

        await failing(() => client.login(name, testPassword));
        proxy.dropNext((r, _) => isStage(r, 'm.login.registration_token'));
        await failing(() => register(client, code));
        // The SDK fails with the new access token in hand.
        proxy.dropNext((r, _) => r.url.path.endsWith('/keys/upload'));
        await failing(() => register(client, code));
        expect(proxy.dropped, 2);
        await register(client, code);
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => printed.add(line),
      ),
    );
    // Of the attempt that failed in the SDK, and of the last one.
    final tokens = secrets.skip(2).toList();
    expect(tokens, hasLength(2));
    expect(tokens.last, device.client.raw.accessToken);

    final onDisk = [
      for (final file in device.directory.listSync(recursive: true))
        if (file is File) latin1.decode(file.readAsBytesSync()),
    ];
    expect(onDisk, isNotEmpty);
    // The failed key upload was logged, so this did look at the SDK's log.
    expect(printed.join('\n'), contains('initialization failed'));
    expect(sessions, isNotEmpty);
    for (final secret in [...secrets, ...sessions]) {
      expect([...onDisk, ...printed].any((t) => t.contains(secret)), isFalse);
    }
  });
}
