import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'redacted_database.dart';
import 'store_lock.dart';

/// Why the store could not be opened, with a [message] for the user. The store
/// and its key are always left as they were.
sealed class TalkStoreError implements Exception {
  const TalkStoreError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The app was built with a SQLite that can't encrypt.
class StoreNotEncrypted extends TalkStoreError {
  const StoreNotEncrypted()
    : super(
        "This build of Novrin Talk can't encrypt messages, so it won't "
        'store any.',
      );
}

/// The key does not fit the store, or one of them is damaged.
class StoreKeyWrong extends TalkStoreError {
  const StoreKeyWrong()
    : super(
        "The messages on this device can't be unlocked with the stored "
        'key.',
      );
}

/// There is a store, but its key is gone from the OS keystore.
class StoreKeyMissing extends TalkStoreError {
  const StoreKeyMissing()
    : super('The key to the messages on this device is missing.');
}

/// The OS keystore is missing, locked or not working.
class KeystoreUnavailable extends TalkStoreError {
  const KeystoreUnavailable()
    : super(
        "This device's password store can't be used. Unlock it or turn it "
        'on, then try again.',
      );
}

/// The store opened, but the signed-in session in it can't be used.
class SessionUnreadable extends TalkStoreError {
  const SessionUnreadable()
    : super(
        "Your account on this device can't be opened. Nothing was deleted. "
        'Close Novrin Talk and try again.',
      );
}

/// Another running copy of the app has the store open.
class StoreInUse extends TalkStoreError {
  const StoreInUse()
    : super(
        'Novrin Talk is already running. Use the window that is open, or '
        'close it and try again.',
      );
}

/// The files of the store can't be read or written, for example because the
/// disk is full.
class StorageUnavailable extends TalkStoreError {
  const StorageUnavailable()
    : super(
        "Novrin Talk can't use its storage. The disk may be full, or the app "
        'may not have access to it. Nothing was deleted. Try again after '
        'checking that.',
      );
}

const _keyLength = 32;

/// Where the 32-byte key of the encrypted store comes from.
abstract class StoreKeyProvider {
  /// Throws [StoreKeyMissing] when there is no key and [createIfMissing] is
  /// false.
  Future<Uint8List> key({bool createIfMissing = true});
}

/// Keeps the key in the OS keystore, and nowhere else.
class SecureStorageKeyProvider implements StoreKeyProvider {
  static const _name = 'talk_store_key';

  /// By default the plugin deletes everything it holds when it can't read one
  /// value; the store would be lost with it. Its migration rewrites the key in
  /// place, and is tried after such an error too.
  static const androidOptions = AndroidOptions(
    resetOnError: false,
    migrateOnAlgorithmChange: false,
  );

  static const _storage = FlutterSecureStorage(
    aOptions: androidOptions,
    // The other keychain needs an entitlement that only a provisioning profile
    // gives, and drops what it is given without one.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  @override
  Future<Uint8List> key({bool createIfMissing = true}) async {
    try {
      final stored = await _storage.read(key: _name);
      if (stored != null) return _decode(stored);
      if (!createIfMissing) throw const StoreKeyMissing();

      final random = Random.secure();
      final created = base64Encode(
        List.generate(_keyLength, (_) => random.nextInt(256)),
      );
      await _storage.write(key: _name, value: created);
      // Some keystores report success and keep nothing.
      if (await _storage.read(key: _name) != created) {
        throw const KeystoreUnavailable();
      }
      return _decode(created);
    } on TalkStoreError {
      rethrow;
    } on Exception {
      throw const KeystoreUnavailable();
    }
  }

  static Uint8List _decode(String stored) {
    try {
      return base64Decode(stored);
    } on FormatException {
      throw const StoreKeyWrong();
    }
  }
}

/// A key given by the caller. For tests: CI has no keystore.
class FixedKeyProvider implements StoreKeyProvider {
  FixedKeyProvider(this._key);

  final Uint8List _key;

  @override
  Future<Uint8List> key({bool createIfMissing = true}) async => _key;
}

/// Throws [StoreNotEncrypted] unless [rows], the answer to `PRAGMA
/// cipher_version`, comes from SQLCipher. Plain SQLite ignores that and the
/// key alike, and would go on to write everything readable.
void requireSqlCipher(List<Map<String, Object?>> rows) {
  final version = rows.firstOrNull?['cipher_version'];
  if (version is! String || version.isEmpty) throw const StoreNotEncrypted();
}

/// The stores that are open or being opened, by path.
final _stores = <String, Future<Database>>{};

/// Completes when a store that is being closed can be opened again.
final _closing = <String, Future<void>>{};

/// Opens the encrypted database `<clientName>.db`, creating it on first use,
/// in the app's own data directory unless [directory] is given.
///
/// While it is open, further calls return the same database, and any other
/// process gets [StoreInUse]: two of them would each create a key, and would
/// overwrite each other's encryption state.
///
/// Throws a [TalkStoreError], or a [DatabaseException] or
/// [FileSystemException] such as for a full disk. The errors of the returned
/// database carry a result code only.
Future<Database> openTalkStore(
  String clientName,
  StoreKeyProvider keys, {
  Directory? directory,
  @visibleForTesting DatabaseFactory? factory,
}) async {
  directory ??= await getApplicationSupportDirectory();
  final path = '${directory.path}/$clientName.db';
  while (_closing.containsKey(path)) {
    await _closing[path];
  }
  if (_stores[path] case final store?) return store;

  final store = _openLocked(path, keys, factory ?? databaseFactoryFfi);
  _stores[path] = store;
  try {
    return await store;
  } catch (_) {
    if (identical(_stores[path], store)) _stores.remove(path);
    rethrow;
  }
}

/// Holds the lock from before the key is looked up until the store is closed.
Future<Database> _openLocked(
  String path,
  StoreKeyProvider keys,
  DatabaseFactory factory,
) async {
  await File(path).parent.create(recursive: true);
  final lock = StoreLock.tryAcquire('$path.lock');
  if (lock == null) throw const StoreInUse();
  try {
    return await _open(path, keys, factory, (close) async {
      final closed = Completer<void>();
      _closing[path] = closed.future;
      _stores.remove(path);
      try {
        await close();
        // Not after an error: the database may still be open.
        lock.release();
      } finally {
        _closing.remove(path);
        closed.complete();
      }
    });
  } catch (_) {
    lock.release();
    rethrow;
  }
}

Future<Database> _open(
  String path,
  StoreKeyProvider keys,
  DatabaseFactory factory,
  Future<void> Function(Future<void> Function() close) onClose,
) async {
  // A new key could never open a store that is already there.
  final key = await keys.key(createIfMissing: !File(path).existsSync());
  if (key.length != _keyLength) throw const StoreKeyWrong();
  final hex = [for (final b in key) b.toRadixString(16).padLeft(2, '0')].join();

  // No onConfigure or onOpen: sqflite prints the errors of those, SQL included.
  final database = await openRedacted(
    factory,
    path,
    OpenDatabaseOptions(singleInstance: false),
    onClose: onClose,
  );
  try {
    requireSqlCipher(await database.rawQuery('PRAGMA cipher_version'));
    // The bytes are the key itself, not a password to derive one from.
    await database.execute('PRAGMA key = "x\'$hex\'"');
    // The key is first used, and so checked, when something is read.
    await database.rawQuery('SELECT count(*) FROM sqlite_master');
    return database;
  } on Exception catch (e) {
    await database.close();
    const sqliteNotADatabase = 26;
    if (e is DatabaseException && e.getResultCode() == sqliteNotADatabase) {
      throw const StoreKeyWrong();
    }
    rethrow;
  }
}
