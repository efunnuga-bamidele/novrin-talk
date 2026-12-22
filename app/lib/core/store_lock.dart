import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

@Native<Pointer<Void> Function(Pointer<Uint8>, Pointer<Uint8>)>(isLeaf: true)
external Pointer<Void> fopen(Pointer<Uint8> path, Pointer<Uint8> mode);

@Native<Void Function(Pointer<Void>)>(isLeaf: true)
external void fclose(Pointer<Void> file);

@Native<Int Function(Pointer<Void>)>(isLeaf: true)
external int fileno(Pointer<Void> file);

@Native<Int Function(Int, Int)>(isLeaf: true)
external int flock(int descriptor, int operation);

@Native<Int Function(Int)>(isLeaf: true)
external int fsync(int descriptor);

/// Makes the deletions in the directory at [path] last through a power cut,
/// where the file system can do that.
void syncDirectory(String path) {
  final directory = fopen(_cString(path).address, _cString('re').address);
  if (directory == nullptr) return;
  fsync(fileno(directory));
  fclose(directory);
}

Uint8List _cString(String text) =>
    Uint8List.fromList([...utf8.encode(text), 0]);

/// An exclusive lock that one holder on this machine can have at a time. The
/// OS releases it when the holder's process ends, however it ends.
///
/// This is `flock` and not the lock of `dart:io`, which belongs to the whole
/// process: a second isolate would be given it as well, and closing any other
/// handle to the file would drop it.
class StoreLock implements Finalizable {
  StoreLock._(this._file) {
    _closer.attach(this, _file, detach: this);
  }

  // Runs when the isolate ends without a release.
  static final _closer = NativeFinalizer(Native.addressOf(fclose));

  final Pointer<Void> _file;
  var _held = true;

  /// The lock on the file at [path], or null while another holder has it.
  /// Never waits. Throws a [FileSystemException] when there can be no file.
  ///
  /// The file stays behind when the lock is released. Deleting it would let
  /// two holders each lock a file of that name.
  static StoreLock? tryAcquire(String path) {
    // "e" keeps the lock from being inherited by programs the app starts.
    final file = fopen(_cString(path).address, _cString('ae').address);
    if (file == nullptr) {
      throw FileSystemException("Can't open the lock file", path);
    }
    const exclusive = 2, withoutWaiting = 4;
    if (flock(fileno(file), exclusive | withoutWaiting) != 0) {
      fclose(file);
      return null;
    }
    return StoreLock._(file);
  }

  void release() {
    if (!_held) return;
    _held = false;
    _closer.detach(this);
    fclose(_file);
  }
}
