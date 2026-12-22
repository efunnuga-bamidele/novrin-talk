import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:novrin_talk/ui/debug/look_gallery.dart';

/// Compiles `lib/main.dart` the way `flutter build` does and returns the
/// program with everything unused already taken out.
Future<String> _compile(Directory out, {required bool release}) async {
  // The tests run on the Flutter tool's own engine, inside its cache.
  final cache = Platform.resolvedExecutable.split('/artifacts/').first;
  final engine = '$cache/artifacts/engine';
  final dill = '${out.path}/$release.dill';
  final result = await Process.run('$cache/dart-sdk/bin/dartaotruntime', [
    '$cache/dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot',
    '--sdk-root=$engine/common/flutter_patched_sdk_product/',
    '--target=flutter',
    '--aot',
    '--tfa',
    // The sources would be found by the search too.
    '--no-embed-source-text',
    '-Ddart.vm.product=$release',
    '--packages=.dart_tool/package_config.json',
    '--output-dill=$dill',
    'lib/main.dart',
  ]);
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  return latin1.decode(File(dill).readAsBytesSync());
}

void main() {
  test('a release build has no look gallery in it', () async {
    final out = Directory.systemTemp.createTempSync('novrin_talk_release');
    addTearDown(() => out.deleteSync(recursive: true));

    // Proves the search finds the gallery where it does exist.
    final debug = await _compile(out, release: false);
    expect(debug.contains(LookGallery.sampleMessage), isTrue);
    expect(debug.contains('look_gallery.dart'), isTrue);
    final release = await _compile(out, release: true);
    expect(release.contains('Novrin Talk'), isTrue);
    expect(release.contains(LookGallery.sampleMessage), isFalse);
    expect(release.contains('look_gallery.dart'), isFalse);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
