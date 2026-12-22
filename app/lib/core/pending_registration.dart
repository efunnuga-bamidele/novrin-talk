import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// A sign-up that was started and is not known to have finished.
///
/// The server ties a single-use invite code to the session that used it, for
/// up to 48 hours, so another attempt has to continue in the same [session].
class PendingRegistration {
  const PendingRegistration(this.session, this.password, this.laterPasswords);

  final String session;

  /// Sent with every attempt in this session, also when the user has chosen
  /// another one since: the account may exist already, with this one.
  final String password;

  /// What the password was going to be changed to since, the last one at the
  /// end. Any of those changes may have been interrupted, or have worked.
  final List<String> laterPasswords;
}

/// Keeps them in the encrypted store, in a table that the Matrix SDK does not
/// know and so does not empty when it fails to start a session.
class PendingRegistrations {
  PendingRegistrations._(this._database);

  static const _table = 'talk_pending_registration';

  final Database _database;

  static Future<PendingRegistrations> open(Database database) async {
    await database.execute(
      'CREATE TABLE IF NOT EXISTS $_table (server TEXT, code TEXT, '
      'session TEXT NOT NULL, password TEXT NOT NULL, later_passwords TEXT, '
      'created INTEGER NOT NULL, PRIMARY KEY (server, code))',
    );
    final registrations = PendingRegistrations._(database);
    await registrations._deleteExpired();
    return registrations;
  }

  /// The server has forgotten these sessions.
  Future<void> _deleteExpired() async {
    final expired = DateTime.now().subtract(const Duration(hours: 48));
    await _database.delete(
      _table,
      where: 'created < ?',
      whereArgs: [expired.millisecondsSinceEpoch],
    );
  }

  Future<PendingRegistration?> find(Uri server, String code) async {
    await _deleteExpired();
    final rows = await _database.query(
      _table,
      where: 'server = ? AND code = ?',
      whereArgs: ['$server', code],
    );
    if (rows.isEmpty) return null;
    return PendingRegistration(
      rows.first['session']! as String,
      rows.first['password']! as String,
      switch (rows.first['later_passwords']) {
        final String json => (jsonDecode(json) as List).cast(),
        _ => const [],
      },
    );
  }

  Future<PendingRegistration> add(
    Uri server,
    String code, {
    required String session,
    required String password,
  }) async {
    await _database.insert(_table, {
      'server': '$server',
      'code': code,
      'session': session,
      'password': password,
      'created': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return PendingRegistration(session, password, const []);
  }

  /// Records that the password is about to be changed to [password].
  Future<void> addPassword(Uri server, String code, String password) async {
    final later = (await find(server, code))?.laterPasswords ?? const [];
    await _database.update(
      _table,
      {
        'later_passwords': jsonEncode([
          ...later.where((earlier) => earlier != password),
          password,
        ]),
      },
      where: 'server = ? AND code = ?',
      whereArgs: ['$server', code],
    );
  }

  Future<void> remove(Uri server, String code) => _database.delete(
    _table,
    where: 'server = ? AND code = ?',
    whereArgs: ['$server', code],
  );

  Future<void> clear() => _database.delete(_table);
}
