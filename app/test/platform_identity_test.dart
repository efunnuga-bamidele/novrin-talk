// The app's identity lives in platform build files that no widget test loads.
// `flutter test` runs with the package root as the working directory.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String read(String path) => File(path).readAsStringSync();

void main() {
  test('Android uses the Novrin Talk id and label', () {
    final gradle = read('android/app/build.gradle.kts');
    expect(gradle, contains('applicationId = "com.bjtm.novrin.talk"'));
    expect(gradle, contains('namespace = "com.bjtm.novrin.talk"'));
    expect(
      read('android/app/src/main/AndroidManifest.xml'),
      contains('android:label="Novrin Talk"'),
    );
    expect(
      read('android/app/src/main/kotlin/com/bjtm/novrin/talk/MainActivity.kt'),
      contains('package com.bjtm.novrin.talk'),
    );
  });

  test('Linux uses the Novrin Talk id and window title', () {
    expect(
      read('linux/CMakeLists.txt'),
      contains('set(APPLICATION_ID "com.bjtm.novrin.talk")'),
    );
    expect(
      read('linux/runner/my_application.cc'),
      contains('gtk_window_set_title(window, "Novrin Talk")'),
    );
  });

  test('macOS uses the Novrin Talk id and name', () {
    expect(
      read('macos/Runner/Configs/AppInfo.xcconfig'),
      contains('PRODUCT_BUNDLE_IDENTIFIER = com.bjtm.novrin.talk\n'),
    );
    expect(
      read('macos/Runner/Info.plist'),
      contains('<key>CFBundleName</key>\n\t<string>Novrin Talk</string>'),
    );
  });
}
