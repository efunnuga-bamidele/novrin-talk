// Against a real server; start with tool/integration_test.sh.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/talk_test.dart';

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
    setUp(() async {
      final proxy = await startProxy();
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
    test('logout deletes local data, ${online ? 'online' : 'offline'}', () async {
      final proxy = await startProxy();
      final client = await device.start();
      await client.connect(proxy.url);
      await register(client, await newInviteCode());
      if (!online) await proxy.stop();
      await client.logout();
      expect(client.userId, isNull);
      await device.close();

      expect(await storedRows(), 0);
      expect(await (await device.start()).restore(), isFalse);
    });
  }

  test('secrets are not readable on disk, in errors or in logs', () async {
    final printed = <String>[];
    final secrets = <String>[testPassword];
    await runZoned(
      () async {
        final proxy = await startProxy();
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
    secrets.add(device.client.raw.accessToken!);

    final onDisk = [
      for (final file in device.directory.listSync(recursive: true))
        if (file is File) latin1.decode(file.readAsBytesSync()),
    ];
    expect(onDisk, isNotEmpty);
    // The failed key upload was logged, so this did look at the SDK's log.
    expect(printed.join('\n'), contains('initialization failed'));
    for (final secret in secrets) {
      expect([...onDisk, ...printed].any((t) => t.contains(secret)), isFalse);
    }
  });
}
