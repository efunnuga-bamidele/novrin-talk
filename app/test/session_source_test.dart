import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novrin_talk/core/session.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  testWidgets('deletes the store that the app opens', (tester) async {
    final dir = Directory.systemTemp.createTempSync('talk_source_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    await tester.runAsync(() async {
      // Never the real one.
      expect((await getApplicationSupportDirectory()).path, dir.path);
      final store = File('${dir.path}/novrin_talk.db')..writeAsStringSync('x');
      await const TalkClientSource().deleteStore();
      expect(store.existsSync(), isFalse);
    });
  });
}
