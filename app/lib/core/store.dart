import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'redacted_database.dart';
import 'store_lock.dart';

/// Why the store could not be opened or deleted, with a [message] for the user.
/// The store and its key are left as they were, except after [StoreNotDeleted].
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

/// The OS keystore works, but can't decrypt the key any more, for example
/// because its own key was replaced. Only Android reports this clearly; whatever
/// may be temporary is [KeystoreUnavailable].
class StoreKeyUnreadable extends TalkStoreError {
  const StoreKeyUnreadable()
    : super(
        "The key that opens your messages can't be read. Nothing was deleted. "
        'Try again, and if that does not help, restart the phone.',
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

/// Deleting the store stopped halfway. The messages are gone; what is left does
/// not keep a new store from being opened, and deleting again finishes it.
class StoreNotDeleted extends TalkStoreError {
  const StoreNotDeleted()
    : super(
        'Your messages were deleted from this device, but some files or their '
        'key are still here. Try again.',
      );
}

const _keyLength = 32;

/// Where the 32-byte key of the encrypted store comes from.
abstract class StoreKeyProvider {
  /// Throws [StoreKeyMissing] when there is no key and [createIfMissing] is
  /// false. A key that is there but can't be read is never replaced.
  Future<Uint8List> key({bool createIfMissing = true});

  /// Deletes the key, if there is one. What it encrypted can't be read again.
  Future<void> delete();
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

  /// For [delete] only. The plugin unwraps its own key before it does anything,
  /// a deletion included. When it can't, it has to throw away all it holds,
  /// which is nothing but our key.
  static const _resetOptions = AndroidOptions(
    resetOnError: true,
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
    } on PlatformException catch (e) {
      throw _cannotDecrypt(e)
          ? const StoreKeyUnreadable()
          : const KeystoreUnavailable();
    } on Exception {
      throw const KeystoreUnavailable();
    }
  }

  @override
  Future<void> delete() async {
    try {
      try {
        await _storage.delete(key: _name);
      } on PlatformException catch (e) {
        if (!_cannotDecrypt(e)) rethrow;
        await _storage.delete(key: _name, aOptions: _resetOptions);
      }
      // As in [key]: success may be reported for nothing.
      if (await _storage.read(key: _name) == null) return;
    } on Exception {
      // Reported below.
    }
    throw const KeystoreUnavailable();
  }

  /// Whether [e] says that what is stored can't be decrypted. The Android plugin
  /// has one code for everything, and one message for a wrong key and a locked
  /// keystore, so only the classes in the stack trace tell them apart.
  ///
  /// Not an InvalidKeyException as such, nor an IllegalBlockSizeException:
  /// Android also throws those when the keystore is locked or fails.
  static bool _cannotDecrypt(PlatformException e) {
    final trace = e.details;
    return e.code == 'Exception encountered' &&
        trace is String &&
        _thrown.allMatches(trace).any((m) => _undecryptable.contains(m[1]));
  }

  /// The class of an exception or of a cause of it, in a Java stack trace.
  static final _thrown = RegExp(
    r'^(?:Caused by: )?([\w.$]+)(?=:|$)',
    multiLine: true,
  );

  static const _undecryptable = {
    'javax.crypto.AEADBadTagException',
    'javax.crypto.BadPaddingException',
    'android.security.keystore.KeyPermanentlyInvalidatedException',
  };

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

  /// Does nothing: the key is the caller's.
  @override
  Future<void> delete() async {}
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

/// Completes when a store that is being closed or deleted can be opened again.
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

/// Deletes the store that [openTalkStore] opens with the same arguments, and
/// its key. All the messages in it are lost for good, so this is for a person
/// who was asked and has agreed. Nothing in core calls it.
///
/// Throws [StoreInUse] if anyone has the store open or is opening it,
/// [KeystoreUnavailable] if the key could not be deleted later, or a
/// [FileSystemException]. Nothing is deleted then. Throws [StoreNotDeleted]
/// when it stopped after that.
///
/// [keys] has one key for all names, so another store would lose its key too.
Future<void> deleteTalkStore(
  String clientName,
  StoreKeyProvider keys, {
  Directory? directory,
}) async {
  directory ??= await getApplicationSupportDirectory();
  final path = '${directory.path}/$clientName.db';
  while (_closing.containsKey(path)) {
    await _closing[path];
  }
  if (_stores.containsKey(path)) throw const StoreInUse();

  final deleted = Completer<void>();
  _closing[path] = deleted.future;
  try {
    await directory.create(recursive: true);
    final lock = StoreLock.tryAcquire('$path.lock');
    if (lock == null) throw const StoreInUse();
    try {
      await _delete(path, directory, keys);
    } finally {
      lock.release();
    }
  } finally {
    _closing.remove(path);
    deleted.complete();
  }
}

/// The order matters, since this can be interrupted anywhere:
///
/// 1. The database, in one step. Before it nothing has changed. After it there
///    is no store, and the next one opens empty, with the key that is still
///    there.
/// 2. The files beside it. SQLite discards them when it finds no database. If
///    they went first, the database would lose the changes and the undo log in
///    them, and be damaged under a key that still fits.
/// 3. The key. If it went first, the old database would be left without one,
///    and could never be read again although nobody had finished deleting it.
///
/// A new key is only ever made when there is no database, so the deletions have
/// to be on the disk before the key goes: a power cut could otherwise bring the
/// old database back beside a new key, which looks like a damaged store.
///
/// A key that was damaged or unreadable before is the exception to 1: until it
/// is deleted too, opening goes on failing with [StoreKeyWrong] or
/// [StoreKeyUnreadable].
Future<void> _delete(
  String path,
  Directory directory,
  StoreKeyProvider keys,
) async {
  try {
    await keys.key(createIfMissing: false);
  } on StoreKeyMissing {
    // The keystore answered, which is all that matters here.
  } on StoreKeyWrong {
    // Likewise.
  } on StoreKeyUnreadable {
    // Likewise. Not so KeystoreUnavailable, which may be over soon.
  }

  await _deleteFile(path);
  try {
    for (final suffix in const ['-wal', '-shm', '-journal']) {
      await _deleteFile('$path$suffix');
    }
    syncDirectory(directory.path);
    await keys.delete();
  } on Exception {
    throw const StoreNotDeleted();
  }
}

/// Deletes the file at [path], if there is one. Of a symbolic link only the
/// link goes, not what it points to. A directory is an error.
Future<void> _deleteFile(String path) async {
  switch (await FileSystemEntity.type(path, followLinks: false)) {
    case FileSystemEntityType.notFound:
      return;
    case FileSystemEntityType.link:
      await Link(path).delete();
    default:
      await File(path).delete();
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
