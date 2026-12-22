// Opening the client and deleting its store, with a fake encryption library.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' hide Level;
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/store_lock.dart';
import 'package:novrin_talk/core/talk_client.dart';

import '../support/fake_vodozemac.dart';

class FailingKeyProvider implements StoreKeyProvider {
  FailingKeyProvider(this.error);

  final TalkStoreError error;

  @override
  Future<Uint8List> key({bool createIfMissing = true}) async => throw error;

  @override
  Future<void> delete() async => throw error;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('talk_open_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  final keys = FixedKeyProvider(Uint8List(32));

  Future<TalkClient> open({StoreKeyProvider? using, Directory? at}) async {
    final client = await TalkClient.open(
      name: 'talk',
      keys: using ?? keys,
      directory: at ?? dir,
      initEncryption: FakeVodozemac.load,
    );
    addTearDown(client.dispose);
    return client;
  }

  Future<void> expectWorking(TalkClient client) async =>
      expect(await client.restore(), isFalse);

  void expectUnlocked() {
    final lock = StoreLock.tryAcquire('${dir.path}/talk.db.lock');
    expect(lock, isNotNull);
    lock!.release();
  }

  group('storage that cannot be used is reported:', () {
    final unavailable = throwsA(
      isA<StorageUnavailable>().having(
        (e) => '$e',
        'text',
        isNot(contains(Directory.systemTemp.path)),
      ),
    );

    test('no directory can be made', () async {
      final file = File('${dir.path}/file')..createSync();
      final below = Directory('${file.path}/below');
      await expectLater(open(at: below), unavailable);

      file.deleteSync();
      await expectWorking(await open(at: below));
    });

    test('the database cannot be opened', () async {
      final inTheWay = Directory('${dir.path}/talk.db')..createSync();
      await expectLater(open(), unavailable);
      expectUnlocked();

      inTheWay.deleteSync();
      await expectWorking(await open());
    });
  });

  group('one client at a time:', () {
    test('opening again returns the client that is there', () async {
      final [first, second] = await Future.wait([open(), open()]);
      expect(second, same(first));
      expect(await open(), same(first));
      await expectWorking(first);

      await first.dispose();
      final next = await open();
      expect(next, isNot(same(first)));
      await expectWorking(next);
    });

    test('opening while one is being closed waits for that', () async {
      final first = await open();
      final closed = first.dispose();
      final next = await open();
      expect(next, isNot(same(first)));
      await expectWorking(next);
      await closed;
      await expectWorking(next);
    });

    test('a client whose session is unreadable is not returned', () async {
      final database = await MatrixSdkDatabase.init(
        'talk',
        database: await openTalkStore('talk', keys, directory: dir),
      );
      await database.storeClient(
        homeserverUrl: 'https://matrix.example.org',
        token: 'token',
        userId: UserId('@ada:example.org'),
        deviceId: DeviceId('DEVICE'),
      );
      await database.close();
      final first = await open();
      await expectLater(first.restore(), throwsA(isA<SessionUnreadable>()));

      final next = await open();
      expect(next, isNot(same(first)));
      // Belongs to the next one by now.
      await first.dispose();
      expect(await open(), same(next));
      await next.logout();
      await expectWorking(next);
    });
  });

  group('deleting the store:', () {
    final wrongKeys = FixedKeyProvider(Uint8List(32)..[0] = 1);

    Future<void> deleteStore({StoreKeyProvider? using, Directory? at}) =>
        TalkClient.deleteStore(
          name: 'talk',
          keys: using ?? keys,
          directory: at ?? dir,
        );

    test('one that cannot be opened makes way for a new one', () async {
      await (await open(using: wrongKeys)).dispose();
      await expectLater(open(), throwsA(isA<StoreKeyWrong>()));

      await deleteStore();

      final client = await open();
      await expectWorking(client);
      expect(client.sessionState, SessionState.signedOut);
      expect(client.userId, isNull);
    });

    test('refused while a client is being opened or in use', () async {
      final refused = throwsA(isA<StoreInUse>());
      final opening = open();
      await expectLater(deleteStore(), refused);
      final client = await opening;
      await expectLater(deleteStore(), refused);
      await expectWorking(client);
      await expectLater(deleteStore(), refused);

      await client.dispose();
      await deleteStore();
      expect(File('${dir.path}/talk.db').existsSync(), isFalse);
      await expectWorking(await open());
    });

    test('refused while opening waits for a client to be closed', () async {
      final first = await open();
      final closed = first.dispose();
      var opened = false;
      final opening = Future.wait([open(), open()])
          .whenComplete(() => opened = true);
      // At every moment until then: the store is free for part of the time.
      while (!opened) {
        await expectLater(deleteStore(), throwsA(isA<StoreInUse>()));
        await Future<void>.delayed(Duration.zero);
      }
      await closed;
      await expectWorking((await opening).first);
    });

    test('errors are typed', () async {
      await (await open()).dispose();
      await expectLater(
        deleteStore(using: FailingKeyProvider(const KeystoreUnavailable())),
        throwsA(isA<KeystoreUnavailable>()),
      );
      expect(File('${dir.path}/talk.db').existsSync(), isTrue);

      final file = File('${dir.path}/file')..createSync();
      await expectLater(
        deleteStore(at: Directory('${file.path}/below')),
        throwsA(isA<StorageUnavailable>()),
      );
      expectUnlocked();
    });
  });

  group('after an error the store can be opened:', () {
    test('another process had it', () async {
      final lock = StoreLock.tryAcquire('${dir.path}/talk.db.lock')!;
      await expectLater(open(), throwsA(isA<StoreInUse>()));
      lock.release();
      expectUnlocked();
      await expectWorking(await open());
    });

    test('the keystore did not work', () async {
      await expectLater(
        open(using: FailingKeyProvider(const KeystoreUnavailable())),
        throwsA(isA<KeystoreUnavailable>()),
      );
      expectUnlocked();
      await expectWorking(await open());
    });

    test('the key was missing', () async {
      await (await open()).dispose();
      await expectLater(
        open(using: FailingKeyProvider(const StoreKeyMissing())),
        throwsA(isA<StoreKeyMissing>()),
      );
      expectUnlocked();
      await expectWorking(await open());
    });
  });
}
