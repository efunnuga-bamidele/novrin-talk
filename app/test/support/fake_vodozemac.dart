import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports, the only way to fake the library.
import 'package:vodozemac/src/generated/bindings.dart';
// ignore: implementation_imports
import 'package:vodozemac/src/generated/frb_generated.dart';

/// What the store holds as the account of a device.
const storedOlmAccount = 'stored olm account';

/// The encryption library is built with the app only. This stands in for it
/// where a store is opened: it loads a stored account, and can do nothing else.
///
/// There is one per test file, since the library is loaded once.
class FakeVodozemac extends Fake implements RustLibApi {
  static final instance = FakeVodozemac();

  /// For `initEncryption` of `TalkClient.open`.
  static Future<void> load() async => RustLib.initMock(api: instance);

  /// Everything the library was asked to do.
  final calls = <String>[];

  @override
  VodozemacAccount crateBindingsVodozemacAccountFromPickleEncrypted({
    required String pickle,
    required Object? pickleKey,
  }) {
    calls.add('load account');
    return _FakeAccount();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add('${invocation.memberName}');
    return super.noSuchMethod(invocation);
  }
}

class _FakeAccount extends Fake implements VodozemacAccount {
  @override
  String pickleEncrypted({required Object? pickleKey}) => storedOlmAccount;
}
