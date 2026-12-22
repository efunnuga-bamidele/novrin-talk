import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:novrin_talk/core/profile_photo.dart';

/// Stands in for the system's dialog.
class FakePlatform extends ImagePickerPlatform {
  FakePlatform(this.file);

  final XFile? file;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => source == ImageSource.gallery ? file : null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Uint8List?> pick(Uint8List? bytes) {
    ImagePickerPlatform.instance = FakePlatform(
      bytes == null ? null : XFile.fromData(bytes),
    );
    return const SystemPhotoPicker().pick();
  }

  /// Red, green and blue from left to right, the middle one a square.
  img.Image stripes(int width, int height) {
    final image = img.Image(width: width, height: height);
    final side = (width - height) ~/ 2;
    for (final pixel in image) {
      final part = pixel.x < side ? 0 : (pixel.x < width - side ? 1 : 2);
      pixel.setRgb(
        part == 0 ? 255 : 0,
        part == 1 ? 255 : 0,
        part == 2 ? 255 : 0,
      );
    }
    return image;
  }

  void expectGreen(img.Image image) {
    final last = image.width - 1;
    for (final (x, y) in [
      (4, 4),
      (last - 4, 4),
      (4, last - 4),
      (last ~/ 2, 9),
    ]) {
      final pixel = image.getPixel(x, y);
      expect(pixel.g, greaterThan(200), reason: '$x, $y');
      expect(pixel.r, lessThan(60), reason: '$x, $y');
      expect(pixel.b, lessThan(60), reason: '$x, $y');
    }
  }

  test('is the middle, 512 wide, without what the camera wrote', () async {
    final original = stripes(1800, 1200);
    original.exif.imageIfd
      ..make = 'SecretCamera'
      // Lies on its side.
      ..orientation = 6;
    original.exif.gpsIfd.gpsLatitude = 12.5;
    final jpeg = img.encodeJpg(original);
    expect(latin1.decode(jpeg), contains('SecretCamera'));
    expect(img.decodeJpgExif(jpeg)!.gpsIfd.gpsLatitude, isNotNull);

    final photo = (await pick(jpeg))!;
    expect(photo.sublist(0, 2), [0xFF, 0xD8]);
    expect(latin1.decode(photo), isNot(contains('Exif')));
    expect(latin1.decode(photo), isNot(contains('SecretCamera')));
    final image = img.decodeJpg(photo)!;
    expect((image.width, image.height), (512, 512));
    expectGreen(image);
  });

  test('is turned the way the camera held it', () async {
    final original = img.Image(width: 600, height: 600);
    for (final pixel in original) {
      pixel.setRgb(pixel.x < 300 ? 255 : 0, 0, 0);
    }
    original.exif.imageIfd.orientation = 6;
    final image = img.decodeJpg((await pick(img.encodeJpg(original)))!)!;
    // Its left side is up.
    expect(image.getPixel(400, 60).r, greaterThan(200));
    expect(image.getPixel(100, 450).r, lessThan(60));
  });

  test('a small one keeps its size, and white shows through', () async {
    final faint = img.Image(width: 90, height: 60, numChannels: 4)
      ..clear(img.ColorRgba8(255, 0, 0, 128));
    final image = img.decodeJpg((await pick(img.encodePng(faint)))!)!;
    expect((image.width, image.height), (60, 60));
    expect(image.getPixel(30, 30).r, greaterThan(240));
    expect(image.getPixel(30, 30).g, closeTo(127, 10));
  });

  test('none picked, or something else than a picture', () async {
    expect(await pick(null), isNull);
    await expectLater(pick(utf8.encode('not a picture')), throwsA(anything));
    await expectLater(
      pick(File('pubspec.yaml').readAsBytesSync()),
      throwsA(anything),
    );
  });
}
