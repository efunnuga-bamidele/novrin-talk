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

  test('a second launch on Linux shows the window that is open', () {
    final runner = read('linux/runner/my_application.cc');
    expect(runner, isNot(contains('"flags"')));
    expect(runner, contains('gtk_window_present(GTK_WINDOW(windows->data))'));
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

  test('release builds may use the network', () {
    expect(
      read('android/app/src/main/AndroidManifest.xml'),
      contains('<uses-permission android:name="android.permission.INTERNET"/>'),
    );
    for (final build in ['DebugProfile', 'Release']) {
      expect(
        read('macos/Runner/$build.entitlements'),
        contains('<key>com.apple.security.network.client</key>\n\t<true/>'),
        reason: build,
      );
    }
  });

  // The store's key never leaves the device's keystore, so a store restored
  // from a backup could not be opened.
  test('Android keeps the store out of backups and device transfers', () {
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('android:allowBackup="false"'));
    expect(
      manifest,
      contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
    );
    final rules = read(
      'android/app/src/main/res/xml/data_extraction_rules.xml',
    );
    for (final section in ['cloud-backup', 'device-transfer']) {
      final body = rules.split('<$section>')[1].split('</$section>')[0];
      for (final domain in ['root', 'file', 'database', 'sharedpref']) {
        expect(
          body,
          contains('<exclude domain="$domain" path="."/>'),
          reason: section,
        );
      }
    }
  });
}
