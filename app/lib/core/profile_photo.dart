import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import 'boot.dart';

/// Lets the person pick a picture for their profile.
abstract interface class PhotoPicker {
  /// The picked picture as [profilePhotoFrom] makes it, or null if none was
  /// picked. Throws if it can't be read or is not a picture.
  Future<Uint8List?> pick();
}

final photoPickerProvider = Provider<PhotoPicker>(
  (ref) => const SystemPhotoPicker(),
);

/// The system's own photo picker or file dialog.
class SystemPhotoPicker implements PhotoPicker {
  const SystemPhotoPicker();

  static const _maxBytes = 50 * 1024 * 1024;

  @override
  Future<Uint8List?> pick() async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null) return null;
    if (await file.length() > _maxBytes) {
      throw const FormatException('The picture is too large');
    }
    return profilePhotoFrom(await file.readAsBytes());
  }
}

/// The longest side of a profile photo.
const profilePhotoSize = 512;

/// The square in the middle of [original], at most [profilePhotoSize] wide, as
/// a new JPEG. It is drawn from the pixels alone, so nothing else that a camera
/// writes into a picture, such as the place, is in it.
///
/// Throws if [original] is not a picture this device can read.
Future<Uint8List> profilePhotoFrom(Uint8List original) async {
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(original),
    // Twice the size is enough to draw it well, and a large photo would
    // otherwise take hundreds of megabytes.
    getTargetSize: (width, height) {
      final scale = 2 * profilePhotoSize / math.min(width, height);
      return scale >= 1
          ? const ui.TargetImageSize()
          : ui.TargetImageSize(
              width: (width * scale).round(),
              height: (height * scale).round(),
            );
    },
  );
  final picture = (await codec.getNextFrame()).image;
  codec.dispose();

  final crop = math.min(picture.width, picture.height);
  final size = math.min(crop, profilePhotoSize);
  final target = ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble());
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    // JPEG has no transparency.
    ..drawRect(target, ui.Paint()..color = const ui.Color(0xFFFFFFFF))
    ..drawImageRect(
      picture,
      ui.Rect.fromLTWH(
        (picture.width - crop) / 2,
        (picture.height - crop) / 2,
        crop.toDouble(),
        crop.toDouble(),
      ),
      target,
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
  final drawing = recorder.endRecording();
  final square = await drawing.toImage(size, size);
  final pixels = await square.toByteData();
  drawing.dispose();
  square.dispose();
  picture.dispose();
  return img.encodeJpg(
    img.Image.fromBytes(
      width: size,
      height: size,
      bytes: pixels!.buffer,
      numChannels: 4,
    ),
    quality: 88,
  );
}

/// A photo on its way to the server after signing up. Null when there is none,
/// or it has arrived.
final photoUploadProvider = NotifierProvider<PhotoUploadNotifier, PhotoUpload?>(
  PhotoUploadNotifier.new,
);

@immutable
class PhotoUpload {
  const PhotoUpload(this.userId, this.photo, {this.failed = false});

  /// Whose photo it is. Someone else may be signed in by now.
  final String userId;
  final Uint8List photo;

  /// Whether it is waiting for [PhotoUploadNotifier.retry].
  final bool failed;
}

class PhotoUploadNotifier extends Notifier<PhotoUpload?> {
  @override
  PhotoUpload? build() => null;

  /// Sets the photo of the signed-in account. Never fails: see
  /// [PhotoUpload.failed].
  Future<void> send(Uint8List photo) async {
    final session = ref.read(bootProvider.notifier).session;
    final userId = session?.userId;
    if (userId == null) return;
    final upload = PhotoUpload(userId, photo);
    state = upload;
    PhotoUpload? left;
    try {
      await session!.setProfile(avatar: photo);
    } catch (_) {
      left = PhotoUpload(userId, photo, failed: true);
    }
    if (ref.mounted && identical(state, upload)) state = left;
  }

  Future<void> retry() async {
    if (state case PhotoUpload(failed: true, :final photo)) await send(photo);
  }

  void skip() => state = null;
}
