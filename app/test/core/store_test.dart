// These run against the SQLite build that ships in the app (see `hooks` in
// pubspec.yaml), on real files.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' hide Level;
import 'package:novrin_talk/core/store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final key = Uint8List.fromList(List.generate(32, (i) => i * 7 % 256));
final otherKey = Uint8List.fromList(List.generate(32, (i) => 255 - i));

class FakeSqliteError extends DatabaseException {
  FakeSqliteError(this.result) : super('failed: $result');

  @override
  final String result;

  @override
  int? getResultCode() => 1;
}

/// A SQLite whose answer to `PRAGMA cipher_version` is [cipherVersion], and
/// which fails on anything it is told to execute.
class FakeSqlite extends Fake implements DatabaseFactory, Database {
  FakeSqlite(this.cipherVersion);

  final List<Map<String, Object?>> cipherVersion;
  final ran = <String>[];
  var closed = false;

  @override
  Future<Database> openDatabase(
    String path, {
    OpenDatabaseOptions? options,
  }) async => this;

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    ran.add(sql);
    return cipherVersion;
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    ran.add(sql);
    throw FakeSqliteError(sql);
  }

  @override
  Future<void> close() async => closed = true;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('talk_store_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<Database> open([StoreKeyProvider? keys]) =>
      openTalkStore('alice', keys ?? FixedKeyProvider(key), directory: dir);

  /// Everything on disk, with the bytes of each file as Latin-1 text.
  Map<String, String> filesOnDisk() => {
    for (final file in dir.listSync(recursive: true).whereType<File>())
      file.path: latin1.decode(file.readAsBytesSync()),
  };

  test('nothing the SDK stores is readable on disk', () async {
    const username = '@findable-username:example.org';
    const token = 'syt_findable_access_token';
    const message = 'findable message text';
    final database = await open();
    final sdk = await MatrixSdkDatabase.init('alice', database: database);
    await sdk.storeClient(
      homeserverUrl: 'https://findable-server.example.org',
      token: token,
      userId: UserId(username),
      deviceId: DeviceId('FINDABLEDEVICE'),
      olmAccount: 'findable olm account',
    );
    await sdk.storeAccountData('findable.type', {'body': message});
    await sdk.storeFile(
      Uri.parse('mxc://example.org/findable-media'),
      utf8.encode('findable media bytes'),
      0,
    );

    // While open, so the journal counts too, and after closing.
    void expectUnreadable() {
      final files = filesOnDisk();
      expect(files, isNotEmpty);
      for (final MapEntry(key: path, value: content) in files.entries) {
        expect(content, isNot(startsWith('SQLite format 3')), reason: path);
        expect(content, isNot(contains('findable')), reason: path);
        expect(content, isNot(contains('CREATE TABLE')), reason: path);
        expect(path, isNot(contains('findable')));
      }
    }

    expectUnreadable();
    await sdk.close();
    expectUnreadable();

    // The search above would find them: with the key they are there.
    final reopened = await MatrixSdkDatabase.init(
      'alice',
      database: await open(),
    );
    expect((await reopened.getClient('alice'))?['token'], token);
    expect(
      (await reopened.getAccountData())['findable.type']?.content['body'],
      message,
    );
    await reopened.close();
  });

  test('a wrong key does not open the store, and leaves it alone', () async {
    final database = await open();
    await database.execute('CREATE TABLE t (v TEXT)');
    await database.close();
    final before = filesOnDisk();

    await expectLater(
      open(FixedKeyProvider(otherKey)),
      throwsA(isA<StoreKeyWrong>()),
    );

    expect(filesOnDisk(), before);
    await (await open()).close();
  });

  test('an unencrypted database is refused, not opened', () async {
    final path = '${dir.path}/alice.db';
    final plain = await databaseFactoryFfi.openDatabase(path);
    await plain.execute('CREATE TABLE t (v TEXT)');
    await plain.close();
    expect(filesOnDisk()[path], startsWith('SQLite format 3'));

    await expectLater(open(), throwsA(isA<StoreKeyWrong>()));
  });

  test('a SQLite without encryption is refused', () {
    expect(() => requireSqlCipher([]), throwsA(isA<StoreNotEncrypted>()));
    expect(
      () => requireSqlCipher([
        {'cipher_version': ''},
      ]),
      throwsA(isA<StoreNotEncrypted>()),
    );
  });

  test('the store is not opened by a SQLite without encryption', () async {
    final plain = FakeSqlite([]);

    await expectLater(
      openTalkStore(
        'alice',
        FixedKeyProvider(key),
        directory: dir,
        factory: plain,
      ),
      throwsA(isA<StoreNotEncrypted>()),
    );

    expect(plain.ran, ['PRAGMA cipher_version'], reason: 'never got the key');
    expect(plain.closed, isTrue);
  });

  test('an error while the key is set does not carry the key', () async {
    final failing = FakeSqlite([
      {'cipher_version': '4'},
    ]);

    await expectLater(
      openTalkStore(
        'alice',
        FixedKeyProvider(key),
        directory: dir,
        factory: failing,
      ),
      throwsA(
        isA<DatabaseException>().having(
          (e) => '$e ${e.result}',
          'text',
          isNot(anyOf(contains('PRAGMA'), contains('00070e15'))),
        ),
      ),
    );
    expect(failing.ran.last, contains('00070e15'));
  });

  test('a key that is not 32 bytes is refused', () async {
    await expectLater(
      open(FixedKeyProvider(Uint8List(16))),
      throwsA(isA<StoreKeyWrong>()),
    );
    expect(filesOnDisk(), isEmpty);
  });

  test('database errors do not carry what was being stored', () async {
    final database = await open();
    addTearDown(database.close);
    await database.execute('CREATE TABLE t (k TEXT PRIMARY KEY, v TEXT)');
    Future<void> insert() =>
        database.insert('t', {'k': 'secret key', 'v': 'secret value'});
    await insert();

    final batch = database.batch()
      ..insert('t', {'k': 'secret key', 'v': 'secret value'});
    for (final attempt in [
      insert,
      () => batch.commit(noResult: true),
      () => database.transaction(
        (txn) => txn.insert('t', {'k': 'secret key', 'v': 'secret value'}),
      ),
    ]) {
      await expectLater(
        attempt(),
        throwsA(
          isA<DatabaseException>()
              .having((e) => '$e', 'text', isNot(contains('secret')))
              .having((e) => '$e', 'text', contains('1555')),
        ),
      );
    }
  });

  test('errors among the results of a batch are redacted too', () async {
    final database = await open();
    addTearDown(database.close);
    final batch = database.batch()
      ..rawInsert('INSERT INTO missing VALUES (?)', ['secret value']);

    final results = await batch.commit(continueOnError: true);

    expect(results.single, isA<DatabaseException>());
    expect('${results.single}', isNot(contains('missing')));
    expect('${results.single}', isNot(contains('secret')));
  });

  group('SecureStorageKeyProvider', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Map<String, String> keystore;
    setUp(() {
      keystore = {};
      messenger.setMockMethodCallHandler(channel, (call) async {
        final name = (call.arguments as Map)['key'] as String?;
        switch (call.method) {
          case 'read':
            return keystore[name];
          case 'write':
            keystore[name!] = (call.arguments as Map)['value'] as String;
        }
        return null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('creates one random 32-byte key and keeps it', () async {
      final first = await SecureStorageKeyProvider().key();

      expect(first, hasLength(32));
      expect(first.toSet().length, greaterThan(8));
      expect(await SecureStorageKeyProvider().key(), first);
      expect(keystore.keys, ['talk_store_key']);
    });

    test('without an OS keystore: typed error, nothing on disk', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) => throw PlatformException(code: 'Libsecret error'),
      );

      await expectLater(
        open(SecureStorageKeyProvider()),
        throwsA(isA<KeystoreUnavailable>()),
      );
      expect(filesOnDisk(), isEmpty);

      messenger.setMockMethodCallHandler(channel, null);
      await expectLater(
        open(SecureStorageKeyProvider()),
        throwsA(isA<KeystoreUnavailable>()),
        reason: 'no plugin at all',
      );
    });

    test('a keystore that forgets what it is given is unavailable', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);

      await expectLater(
        open(SecureStorageKeyProvider()),
        throwsA(isA<KeystoreUnavailable>()),
      );
      expect(filesOnDisk(), isEmpty);
    });

    test('a store whose key is gone is reported and kept', () async {
      final database = await open(SecureStorageKeyProvider());
      await database.execute('CREATE TABLE t (v TEXT)');
      await database.close();
      final before = filesOnDisk();
      keystore.clear();

      await expectLater(
        open(SecureStorageKeyProvider()),
        throwsA(isA<StoreKeyMissing>()),
      );

      expect(filesOnDisk(), before);
      expect(keystore, isEmpty, reason: 'no new key over the old store');
    });

    test('a damaged key is reported, not replaced', () async {
      keystore['talk_store_key'] = 'not base64!';

      await expectLater(
        open(SecureStorageKeyProvider()),
        throwsA(isA<StoreKeyWrong>()),
      );
      expect(keystore['talk_store_key'], 'not base64!');
    });

    test('Android never wipes the key after a keystore error', () {
      expect(
        SecureStorageKeyProvider.androidOptions.toMap()['resetOnError'],
        'false',
      );
    });
  });
}
