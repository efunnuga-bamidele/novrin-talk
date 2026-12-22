import 'package:flutter_test/flutter_test.dart';
import 'package:novrin_talk/core/pending_registration.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('a sign-up is forgotten after 48 hours, also while open', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    final pending = await PendingRegistrations.open(db);
    final server = Uri.parse('https://talk.example.org');
    await pending.add(server, 'code', session: 's', password: 'p');

    Future<void> age(Duration age) => db.update('talk_pending_registration', {
      'created': DateTime.now().subtract(age).millisecondsSinceEpoch,
    });
    await age(const Duration(hours: 47));
    expect((await pending.find(server, 'code'))?.password, 'p');
    await age(const Duration(hours: 49));
    expect(await pending.find(server, 'code'), isNull);
    expect(await db.query('talk_pending_registration'), isEmpty);
  });
}
