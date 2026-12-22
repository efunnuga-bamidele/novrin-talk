// What needs a server is in integration_test/auth_test.dart.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('talk_client_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<TalkClient> open(Future<void> Function() initEncryption) =>
      TalkClient.open(
        keys: FixedKeyProvider(Uint8List(32)),
        directory: dir,
        initEncryption: initEncryption,
      );

  test('does not open when the encryption library did not load', () async {
    await expectLater(open(() async {}), throwsA(isA<EncryptionUnavailable>()));
    expect(dir.listSync(), isEmpty);
  });

  test('does not open when loading the encryption library fails', () async {
    await expectLater(
      open(() async => throw ArgumentError('Failed to load dynamic library')),
      throwsA(isA<EncryptionUnavailable>()),
    );
    expect(dir.listSync(), isEmpty);
  });
}
