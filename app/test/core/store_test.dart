// These run against the SQLite build that ships in the app (see `hooks` in
// pubspec.yaml), on real files.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' hide Level;
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/store_lock.dart';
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

/// A working SQLite that takes until [finishClosing] to close.
class SlowSqlite extends FakeSqlite {
  SlowSqlite()
    : super([
        {'cipher_version': '4'},
      ]);

  final finishClosing = Completer<void>();

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {}

  @override
  Future<void> close() => finishClosing.future;
}

/// A keystore that can be made to answer in any order: each access waits until
/// [step] lets it through.
class SteppedKeystore implements StoreKeyProvider {
  Uint8List? stored;
  var created = 0;
  final _waiting = <Completer<void>>[];

  Future<void> _access() {
    _waiting.add(Completer());
    return _waiting.last.future;
  }

  /// Lets everything that waits now go one access further.
  Future<void> step() async {
    final waiting = [..._waiting];
    _waiting.clear();
    for (final access in waiting) {
      access.complete();
    }
    await pumpEventQueue();
  }

  @override
  Future<Uint8List> key({bool createIfMissing = true}) async {
    await _access();
    if (stored case final key?) return key;
    if (!createIfMissing) throw const StoreKeyMissing();
    final key = Uint8List(32)..fillRange(0, 32, ++created);
    await _access();
    return stored = key;
  }

  @override
  Future<void> delete() async {
    await _access();
    stored = null;
  }
}

/// A keystore in memory. Unlike the real one it can fail at will.
class MemoryKeystore implements StoreKeyProvider {
  Uint8List? stored;
  var created = 0;
  var works = true;
  var deletes = true;

  @override
  Future<Uint8List> key({bool createIfMissing = true}) async {
    if (!works) throw const KeystoreUnavailable();
    if (stored == null && !createIfMissing) throw const StoreKeyMissing();
    return stored ??= Uint8List(32)..fillRange(0, 32, ++created);
  }

  @override
  Future<void> delete() async {
    if (!works || !deletes) throw const KeystoreUnavailable();
    stored = null;
  }
}

/// A disk on which the file at [path] can't be deleted.
base class StubbornDisk extends IOOverrides {
  StubbornDisk(this.path);

  final String path;

  @override
  File createFile(String path) =>
      path == this.path ? _StubbornFile() : super.createFile(path);
}

class _StubbornFile extends Fake implements File {
  @override
  Future<File> delete({bool recursive = false}) =>
      throw const FileSystemException('stubborn');
}

/// What flutter_secure_storage 11.2.0 reports on Android: always this code, and
/// the Java stack trace as details.
PlatformException androidError(List<String> causes) => PlatformException(
  code: 'Exception encountered',
  message: causes.first.split(': ').skip(1).join(': '),
  details:
      '${causes.join('\n\tat android.os.Handler.dispatchMessage'
      '(Handler.java:106)\n\t... 12 more\nCaused by: ')}\n\t... 9 more\n',
);

/// The plugin gives any InvalidKeyException this message, also that of a
/// keystore that is locked.
const _invalidKey =
    'java.lang.Exception: Key mismatch after algorithm change (Invalid key, '
    'key type incompatible with cipher). Enable migrateOnAlgorithmChange=true '
    'to preserve data, or resetOnError=true to delete.';

/// The key that wraps the plugin's own was replaced.
final wrappingKeyLost = androidError([
  _invalidKey,
  'java.security.InvalidKeyException: Failed to unwrap key',
  'javax.crypto.BadPaddingException',
  'android.security.KeyStoreException: Invalid argument',
]);

/// Another process that holds the lock on [path] until it is killed.
Future<Process> holdLockElsewhere(String path) async {
  final process = await Process.start(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/dart',
    [
      '--packages=.dart_tool/package_config.json',
      'test/core/hold_store_lock.dart',
      path,
    ],
  );
  addTearDown(() => process.kill(ProcessSignal.sigkill));
  final errors = process.stderr.transform(utf8.decoder).join();
  final said = await process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first
      .catchError((_) async => errors);
  if (said != 'held') throw StateError(said);
  return process;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('talk_store_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<Database> open([StoreKeyProvider? keys]) =>
      openTalkStore('alice', keys ?? FixedKeyProvider(key), directory: dir);

  /// Everything on disk, with the bytes of each file as Latin-1 text. The lock
  /// file, which is always there and always empty, is left out.
  Map<String, String> filesOnDisk() => {
    for (final file in dir.listSync(recursive: true).whereType<File>())
      if (!(file.path.endsWith('/alice.db.lock') && file.lengthSync() == 0))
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

  test('the journal of an open transaction is not readable', () async {
    final database = await open();
    addTearDown(database.close);
    await database.execute('CREATE TABLE t (v TEXT)');
    await database.insert('t', {'v': 'findable before'});

    await database.transaction((txn) async {
      await txn.update('t', {'v': 'findable after'});
      // The journal holds the page as it was before.
      final files = filesOnDisk();
      expect(
        files['${dir.path}/alice.db-journal'],
        hasLength(greaterThan(4096)),
      );
      for (final MapEntry(key: path, value: content) in files.entries) {
        expect(content, isNot(contains('findable')), reason: path);
      }
    });
  });

  test('temporary tables and sorting stay in memory', () async {
    // SQLCipher does not encrypt temporary files.
    final database = await open();
    addTearDown(database.close);

    final options = await database.rawQuery('PRAGMA compile_options');

    expect(options.map((row) => row.values.single), contains('TEMP_STORE=2'));
  });

  group('only one at a time:', () {
    test('opening twice at once creates one key and one store', () async {
      final keystore = SteppedKeystore();
      final opening = [open(keystore), open(keystore)];
      await pumpEventQueue();
      await keystore.step(); // Both would have found no key.
      await keystore.step();
      await keystore.step();
      final [first, second] = await Future.wait(opening);

      expect(keystore.created, 1);
      expect(second, same(first));
      await first.execute('CREATE TABLE t (v TEXT)');
      await first.close();
      await (await open(FixedKeyProvider(keystore.stored!))).close();
    });

    test('a store that is being closed is opened after that', () async {
      final slow = SlowSqlite();
      final first = await openTalkStore(
        'alice',
        FixedKeyProvider(key),
        directory: dir,
        factory: slow,
      );
      final closing = first.close();
      final opening = open();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      slow.finishClosing.complete();
      final second = await opening;
      await closing;
      expect(second, isNot(same(first)));
      await second.execute('CREATE TABLE t (v TEXT)');

      await first.close();
      expect(await open(), same(second), reason: 'closing twice is harmless');
      await second.close();
    });

    test('an attempt that failed does not block the next one', () async {
      for (final wrong in [Uint8List(16), otherKey]) {
        await (await open()).close();
        await expectLater(
          open(FixedKeyProvider(wrong)),
          throwsA(isA<StoreKeyWrong>()),
        );
        final database = await open();
        await database.execute('CREATE TABLE IF NOT EXISTS t (v TEXT)');
        await database.close();
      }
    });

    test('another process has it: typed error, no key made', () async {
      final other = await holdLockElsewhere('${dir.path}/alice.db.lock');
      final keystore = SteppedKeystore();

      await expectLater(
        open(keystore).timeout(const Duration(seconds: 5)),
        throwsA(
          isA<StoreInUse>().having(
            (e) => e.message,
            'message',
            contains('already running'),
          ),
        ),
      );
      expect(keystore._waiting, isEmpty, reason: 'keystore never asked');
      expect(filesOnDisk(), isEmpty);

      // As after a crash: nothing was cleaned up, and the file is still there.
      other.kill(ProcessSignal.sigkill);
      await other.exitCode;
      expect(File('${dir.path}/alice.db.lock').existsSync(), isTrue);
      await (await open()).close();
    });

    test('no other process gets it from opening until closing', () async {
      final path = '${dir.path}/alice.db.lock';
      final inUse = throwsA(
        isA<StateError>().having((e) => e.message, 'message', 'in use'),
      );
      final keystore = SteppedKeystore();
      final opening = open(keystore);
      await pumpEventQueue();
      await expectLater(holdLockElsewhere(path), inUse, reason: 'key lookup');
      await keystore.step();
      await expectLater(holdLockElsewhere(path), inUse, reason: 'key created');
      await keystore.step();
      final database = await opening;
      // This would drop a lock of dart:io.
      File(path).openSync().closeSync();
      await expectLater(holdLockElsewhere(path), inUse, reason: 'open');

      await database.close();
      await holdLockElsewhere(path);
    });

    test('nor does another isolate, until this one is gone', () async {
      final path = '${dir.path}/alice.db.lock';
      final database = await open();
      expect(
        await Isolate.run(() => StoreLock.tryAcquire(path) == null),
        isTrue,
      );
      await database.close();

      // Ends without a release, like the app's isolate on Android.
      expect(
        await Isolate.run(() => StoreLock.tryAcquire(path) != null),
        isTrue,
      );
      final reopened = await open();
      await reopened.close();
    });
  });

  group('deleting:', () {
    late MemoryKeystore keystore;
    setUp(() => keystore = MemoryKeystore());

    Future<void> delete() => deleteTalkStore('alice', keystore, directory: dir);

    /// A store as a crash leaves it: a change that was not finished, and the
    /// files that belong to it, in the journal [mode].
    Future<void> crashedStore(String mode) async {
      final database = await open(keystore);
      await database.rawQuery('PRAGMA journal_mode = $mode');
      await database.execute('CREATE TABLE t (v TEXT)');
      await database.insert('t', {'v': 'old'});
      final files = <String, List<int>>{};
      await database.transaction((txn) async {
        await txn.update('t', {'v': 'unfinished'});
        for (final file in dir.listSync().whereType<File>()) {
          files[file.path] = file.readAsBytesSync();
        }
      });
      await database.close();
      files.forEach((path, bytes) => File(path).writeAsBytesSync(bytes));
    }

    Future<List<Object?>> tables() async {
      final database = await open(keystore);
      final rows = await database.rawQuery('SELECT name FROM sqlite_master');
      // Also that it can be written to.
      await database.execute('CREATE TABLE IF NOT EXISTS n (v TEXT)');
      await database.close();
      return [for (final row in rows) row['name']];
    }

    test('only the files of the store go, and the key', () async {
      await crashedStore('DELETE');
      final own = ['', '-wal', '-shm', '-journal'].map((s) => 'alice.db$s');
      final others = [
        'alice.db.lock',
        'alice.db-backup',
        'alice.db-wal2',
        'alice.dbx',
        'alice',
        'malice.db',
        'bob.db',
        'bob.db-journal',
      ];
      for (final name in [...own, ...others]) {
        final file = File('${dir.path}/$name');
        if (!file.existsSync()) file.createSync();
      }
      Directory('${dir.path}/alice.db.d').createSync();

      await delete();

      expect(
        dir.listSync().map((e) => e.uri.pathSegments.lastWhere((s) => s != '')),
        unorderedEquals([...others, 'alice.db.d']),
      );
      expect(keystore.stored, isNull);
      expect(await tables(), isEmpty);
      expect(keystore.created, 2);
    });

    test('of a symbolic link only the link goes', () async {
      final elsewhere = Directory('${dir.path}/elsewhere')..createSync();
      final target = File('${elsewhere.path}/precious')
        ..writeAsStringSync('precious');
      Link('${dir.path}/alice.db').createSync(target.path);
      Link('${dir.path}/alice.db-wal').createSync(elsewhere.path);
      Link('${dir.path}/alice.db-shm').createSync('${dir.path}/nowhere');

      await delete();

      expect(target.readAsStringSync(), 'precious');
      expect(
        dir.listSync(followLinks: false).map((e) => e.path),
        unorderedEquals([elsewhere.path, '${dir.path}/alice.db.lock']),
      );
    });

    test('a directory in the way is not deleted', () async {
      final inside = File('${dir.path}/alice.db/file')
        ..createSync(recursive: true);
      await expectLater(delete(), throwsA(isA<FileSystemException>()));
      expect(inside.existsSync(), isTrue);
    });

    test('works with no store, no directory, and no key', () async {
      dir.deleteSync();
      await delete();
      await delete();
      expect(await tables(), isEmpty);
    });

    test('works without the key or with a damaged one', () async {
      await crashedStore('DELETE');
      keystore.stored = null;
      await delete();
      expect(await tables(), isEmpty);

      keystore.stored = Uint8List(5);
      await expectLater(open(keystore), throwsA(isA<StoreKeyWrong>()));
      await delete();
      expect(await tables(), isEmpty);
    });

    test('a keystore that fails: typed error, nothing is deleted', () async {
      await crashedStore('DELETE');
      final before = filesOnDisk();
      expect(before, hasLength(2));
      keystore.works = false;

      await expectLater(delete(), throwsA(isA<KeystoreUnavailable>()));

      expect(filesOnDisk(), before);
      keystore.works = true;
      expect(await tables(), ['t']);
      await delete();
      expect(await tables(), isEmpty);
    });

    for (final mode in ['DELETE', 'WAL']) {
      test('stopped anywhere, it is the old store or none ($mode)', () async {
        for (final stop in ['', '-wal', '-shm', '-journal', 'key']) {
          await crashedStore(mode);
          final before = filesOnDisk();
          final key = keystore.stored;
          final path = '${dir.path}/alice.db$stop';
          if (stop != 'key') File(path).createSync();
          keystore.deletes = stop != 'key';

          await expectLater(
            IOOverrides.runWithIOOverrides(delete, StubbornDisk(path)),
            throwsA(
              stop == '' ? isA<FileSystemException>() : isA<StoreNotDeleted>(),
            ),
            reason: stop,
          );
          expect(keystore.stored, same(key), reason: stop);
          if (stop == '') expect(filesOnDisk(), before);
          expect(await tables(), stop == '' ? ['t'] : isEmpty, reason: stop);

          keystore.deletes = true;
          await delete();
          expect(filesOnDisk(), isEmpty, reason: stop);
          expect(keystore.stored, isNull, reason: stop);
        }
      });
    }

    test('refused while the store is open or being opened', () async {
      final stepped = SteppedKeystore();
      final opening = open(stepped);
      while (stepped._waiting.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await expectLater(delete(), throwsA(isA<StoreInUse>()));
      await stepped.step();
      await stepped.step();
      final database = await opening;
      keystore.stored = stepped.stored;
      await database.execute('CREATE TABLE t (v TEXT)');
      await expectLater(delete(), throwsA(isA<StoreInUse>()));
      expect(keystore.stored, isNotNull);
      await database.insert('t', {'v': 'still works'});
      await database.close();
      expect(await tables(), ['t']);
      await delete();
      expect(await tables(), isEmpty);
    });

    test('refused while another process has the store', () async {
      await crashedStore('DELETE');
      final before = filesOnDisk();
      final other = await holdLockElsewhere('${dir.path}/alice.db.lock');

      await expectLater(delete(), throwsA(isA<StoreInUse>()));

      expect(filesOnDisk(), before);
      expect(keystore.stored, isNotNull);
      other.kill(ProcessSignal.sigkill);
      await other.exitCode;
      expect(await tables(), ['t']);
    });

    test('opening waits for it, and nobody else gets the store', () async {
      final stepped = SteppedKeystore()..stored = key;
      await (await open()).close();
      final deleting = deleteTalkStore('alice', stepped, directory: dir);
      final opening = open(keystore);
      await pumpEventQueue();
      await expectLater(
        holdLockElsewhere('${dir.path}/alice.db.lock'),
        throwsStateError,
      );
      expect(keystore.created, 0);

      await stepped.step();
      while (stepped._waiting.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await stepped.step();
      await deleting;
      await (await opening).close();
      expect(stepped.stored, isNull);
      expect(keystore.created, 1);
    });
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
          case 'delete':
            keystore.remove(name);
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

    test('deletes its key and nothing else', () async {
      keystore['other'] = 'value';
      final first = await SecureStorageKeyProvider().key();
      await SecureStorageKeyProvider().delete();
      expect(keystore, {'other': 'value'});
      await SecureStorageKeyProvider().delete();
      expect(await SecureStorageKeyProvider().key(), isNot(first));
    });

    test('a key that is not deleted is reported', () async {
      final unavailable = throwsA(isA<KeystoreUnavailable>());
      final stored = base64Encode(key);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'read' ? stored : null,
      );
      await expectLater(SecureStorageKeyProvider().delete(), unavailable);
      messenger.setMockMethodCallHandler(
        channel,
        (_) => throw PlatformException(code: 'Libsecret error'),
      );
      await expectLater(SecureStorageKeyProvider().delete(), unavailable);
    });

    group('on Android,', () {
      /// Fails like the plugin: before every call it unwraps its own key, so
      /// while that throws [error] a deletion fails too, unless it may reset.
      void failWith(PlatformException error) {
        var broken = true;
        messenger.setMockMethodCallHandler(channel, (call) async {
          final arguments = call.arguments as Map;
          if (broken) {
            if ((arguments['options'] as Map)['resetOnError'] != 'true') {
              throw error;
            }
            keystore.clear();
            broken = false;
          }
          final name = arguments['key'] as String;
          switch (call.method) {
            case 'read':
              return keystore[name];
            case 'write':
              keystore[name] = arguments['value'] as String;
            case 'delete':
              keystore.remove(name);
          }
          return null;
        });
      }

      Future<void> delete() =>
          deleteTalkStore('alice', SecureStorageKeyProvider(), directory: dir);

      Future<void> storeWithTable() async {
        final database = await open(SecureStorageKeyProvider());
        await database.execute('CREATE TABLE t (v TEXT)');
        await database.close();
      }

      final unreadable = {
        'the wrapping key was replaced': wrappingKeyLost,
        'the same, reported directly': androidError([
          _invalidKey.replaceFirst(
            'Invalid key, key type incompatible with cipher',
            'Bad padding, wrong key for cipher algorithm',
          ),
          'javax.crypto.BadPaddingException',
        ]),
        'the wrapping key is gone for good': androidError([
          _invalidKey,
          'android.security.keystore.KeyPermanentlyInvalidatedException: '
              'Key permanently invalidated',
        ]),
        'the value does not fit the key': androidError([
          'javax.crypto.AEADBadTagException: error:1e000065:Cipher '
              'functions:OPENSSL_internal:BAD_DECRYPT',
        ]),
      };
      for (final MapEntry(key: reason, value: error) in unreadable.entries) {
        test('$reason: typed, kept by opening, can be deleted', () async {
          await storeWithTable();
          final before = filesOnDisk();
          final stored = {...keystore};
          failWith(error);

          await expectLater(
            open(SecureStorageKeyProvider()),
            throwsA(
              isA<StoreKeyUnreadable>().having(
                (e) => e.message,
                'message',
                allOf(contains('Nothing was deleted'), contains('restart')),
              ),
            ),
          );
          expect(filesOnDisk(), before);
          expect(keystore, stored);

          await delete();
          expect(filesOnDisk(), isEmpty);
          expect(keystore, isEmpty);
          final database = await open(SecureStorageKeyProvider());
          expect(await database.rawQuery('SELECT * FROM sqlite_master'), []);
          await database.close();
        });
      }

      test(
        'without a store an unreadable key is not replaced either',
        () async {
          keystore['talk_store_key'] = 'unreadable';
          failWith(wrappingKeyLost);
          await expectLater(
            open(SecureStorageKeyProvider()),
            throwsA(isA<StoreKeyUnreadable>()),
          );
          expect(filesOnDisk(), isEmpty);
          expect(keystore, {'talk_store_key': 'unreadable'});
        },
      );

      final unavailable = {
        'the phone is locked': androidError([
          _invalidKey,
          'android.security.keystore.UserNotAuthenticatedException: '
              'User not authenticated',
        ]),
        'the keystore service fails': androidError([
          _invalidKey,
          'java.security.InvalidKeyException: Keystore operation failed',
          'android.security.KeyStoreException: System error',
        ]),
        'unwrapping fails for an unknown reason': androidError([
          _invalidKey,
          'java.security.InvalidKeyException: Failed to unwrap key',
          'javax.crypto.IllegalBlockSizeException',
          'android.security.KeyStoreException: Unknown error',
        ]),
        'the keystore cannot be loaded': androidError([
          'java.security.UnrecoverableKeyException: Failed to obtain '
              'information about key',
          'android.security.KeyStoreException: System error',
        ]),
        'only a message names the error': androidError([
          'java.lang.Exception: no javax.crypto.BadPaddingException',
        ]),
        'there is no stack trace': PlatformException(
          code: 'Exception encountered',
          message: 'javax.crypto.BadPaddingException',
        ),
      };
      for (final MapEntry(key: reason, value: error) in unavailable.entries) {
        test('$reason: unavailable, nothing is deleted', () async {
          await storeWithTable();
          final before = filesOnDisk();
          final stored = {...keystore};
          failWith(error);

          final refused = throwsA(isA<KeystoreUnavailable>());
          await expectLater(open(SecureStorageKeyProvider()), refused);
          await expectLater(delete(), refused);
          await expectLater(SecureStorageKeyProvider().delete(), refused);

          expect(filesOnDisk(), before);
          expect(keystore, stored);
        });
      }
    });

    test('Android never wipes or rewrites the key after an error', () {
      final options = SecureStorageKeyProvider.androidOptions.toMap();
      expect(options['resetOnError'], 'false');
      expect(options['migrateOnAlgorithmChange'], 'false');
      // Without migration, a key stored with other ones could not be read.
      expect(
        options['keyCipherAlgorithm'],
        'RSA_ECB_OAEPwithSHA_256andMGF1Padding',
      );
      expect(options['storageCipherAlgorithm'], 'AES_GCM_NoPadding');
    });
  });
}
