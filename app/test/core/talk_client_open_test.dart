// Opening the client, with a fake encryption library.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/store_lock.dart';
import 'package:novrin_talk/core/talk_client.dart';

import '../support/fake_vodozemac.dart';

class FailingKeyProvider implements StoreKeyProvider {
  FailingKeyProvider(this.error);

  final TalkStoreError error;

  @override
  Future<Uint8List> key({bool createIfMissing = true}) async => throw error;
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
}
