import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Opens a database whose errors say nothing about its contents.
///
/// The errors of sqflite print the SQL and its arguments, which here are the
/// store's key, the access token and message texts. They would end up in logs.
///
/// The sqflite extensions that cast to its own classes, such as `getVersion`,
/// do not work on the returned database.
///
/// [onClose] is called once, when the database is to be closed, and has to
/// call the function it is given to do so.
Future<Database> openRedacted(
  DatabaseFactory factory,
  String path,
  OpenDatabaseOptions options, {
  required Future<void> Function(Future<void> Function() close) onClose,
}) async => _Database(
  await _redacting(() => factory.openDatabase(path, options: options)),
  onClose,
);

class _RedactedException extends DatabaseException {
  _RedactedException(this._code) : super('SQLite result code $_code');

  final int? _code;

  @override
  int? getResultCode() => _code;

  @override
  Object? get result => null;
}

Object? _redacted(Object? value) =>
    value is DatabaseException && value is! _RedactedException
    ? _RedactedException(value.getResultCode())
    : value;

Future<T> _redacting<T>(Future<T> Function() action) async {
  try {
    return await action();
  } on DatabaseException catch (e, stackTrace) {
    Error.throwWithStackTrace(_redacted(e)!, stackTrace);
  }
}

class _Executor<E extends DatabaseExecutor> implements DatabaseExecutor {
  _Executor(this._inner, [this._database]);

  final E _inner;
  final Database? _database;

  @override
  Database get database => _database!;

  @override
  Batch batch() => _Batch(_inner.batch());

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      _redacting(() => _inner.execute(sql, arguments));

  @override
  Future<int> rawInsert(String sql, [List<Object?>? arguments]) =>
      _redacting(() => _inner.rawInsert(sql, arguments));

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _redacting(
    () => _inner.insert(
      table,
      values,
      nullColumnHack: nullColumnHack,
      conflictAlgorithm: conflictAlgorithm,
    ),
  );

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) => _redacting(
    () => _inner.query(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      whereArgs: whereArgs,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    ),
  );

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) => _redacting(() => _inner.rawQuery(sql, arguments));

  @override
  Future<QueryCursor> rawQueryCursor(
    String sql,
    List<Object?>? arguments, {
    int? bufferSize,
  }) => _redacting(
    () async => _Cursor(
      await _inner.rawQueryCursor(sql, arguments, bufferSize: bufferSize),
    ),
  );

  @override
  Future<QueryCursor> queryCursor(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
    int? bufferSize,
  }) => _redacting(
    () async => _Cursor(
      await _inner.queryCursor(
        table,
        distinct: distinct,
        columns: columns,
        where: where,
        whereArgs: whereArgs,
        groupBy: groupBy,
        having: having,
        orderBy: orderBy,
        limit: limit,
        offset: offset,
        bufferSize: bufferSize,
      ),
    ),
  );

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) =>
      _redacting(() => _inner.rawUpdate(sql, arguments));

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _redacting(
    () => _inner.update(
      table,
      values,
      where: where,
      whereArgs: whereArgs,
      conflictAlgorithm: conflictAlgorithm,
    ),
  );

  @override
  Future<int> rawDelete(String sql, [List<Object?>? arguments]) =>
      _redacting(() => _inner.rawDelete(sql, arguments));

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      _redacting(
        () => _inner.delete(table, where: where, whereArgs: whereArgs),
      );
}

class _Transaction extends _Executor<Transaction> implements Transaction {
  _Transaction(super.inner, super.database);
}

class _Database extends _Executor<Database> implements Database {
  _Database(super.inner, this._onClose);

  final Future<void> Function(Future<void> Function() close) _onClose;
  late final _closed = _redacting(() => _onClose(_inner.close));

  @override
  Database get database => this;

  @override
  String get path => _inner.path;

  @override
  bool get isOpen => _inner.isOpen;

  @override
  Future<void> close() => _closed;

  @override
  Future<T> transaction<T>(
    Future<T> Function(Transaction txn) action, {
    bool? exclusive,
  }) => _redacting(
    () => _inner.transaction(
      (txn) => action(_Transaction(txn, this)),
      exclusive: exclusive,
    ),
  );

  @override
  Future<T> readTransaction<T>(Future<T> Function(Transaction txn) action) =>
      _redacting(
        () => _inner.readTransaction((txn) => action(_Transaction(txn, this))),
      );

  @override
  Future<T> devInvokeMethod<T>(String method, [Object? arguments]) =>
      throw UnsupportedError('devInvokeMethod');

  @override
  Future<T> devInvokeSqlMethod<T>(
    String method,
    String sql, [
    List<Object?>? arguments,
  ]) => throw UnsupportedError('devInvokeSqlMethod');
}

class _Cursor implements QueryCursor {
  _Cursor(this._inner);

  final QueryCursor _inner;

  @override
  Map<String, Object?> get current => _inner.current;

  @override
  Future<bool> moveNext() => _redacting(_inner.moveNext);

  @override
  Future<void> close() => _redacting(_inner.close);
}

class _Batch implements Batch {
  _Batch(this._inner);

  final Batch _inner;

  @override
  int get length => _inner.length;

  @override
  Future<List<Object?>> commit({
    bool? exclusive,
    bool? noResult,
    bool? continueOnError,
  }) => _results(
    () => _inner.commit(
      exclusive: exclusive,
      noResult: noResult,
      continueOnError: continueOnError,
    ),
  );

  @override
  Future<List<Object?>> apply({bool? noResult, bool? continueOnError}) =>
      _results(
        () =>
            _inner.apply(noResult: noResult, continueOnError: continueOnError),
      );

  /// With `continueOnError`, errors are among the results.
  Future<List<Object?>> _results(Future<List<Object?>> Function() run) =>
      _redacting(() async => (await run()).map(_redacted).toList());

  @override
  void execute(String sql, [List<Object?>? arguments]) =>
      _inner.execute(sql, arguments);

  @override
  void rawInsert(String sql, [List<Object?>? arguments]) =>
      _inner.rawInsert(sql, arguments);

  @override
  void insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _inner.insert(
    table,
    values,
    nullColumnHack: nullColumnHack,
    conflictAlgorithm: conflictAlgorithm,
  );

  @override
  void rawUpdate(String sql, [List<Object?>? arguments]) =>
      _inner.rawUpdate(sql, arguments);

  @override
  void update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) => _inner.update(
    table,
    values,
    where: where,
    whereArgs: whereArgs,
    conflictAlgorithm: conflictAlgorithm,
  );

  @override
  void rawDelete(String sql, [List<Object?>? arguments]) =>
      _inner.rawDelete(sql, arguments);

  @override
  void delete(String table, {String? where, List<Object?>? whereArgs}) =>
      _inner.delete(table, where: where, whereArgs: whereArgs);

  @override
  void query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) => _inner.query(
    table,
    distinct: distinct,
    columns: columns,
    where: where,
    whereArgs: whereArgs,
    groupBy: groupBy,
    having: having,
    orderBy: orderBy,
    limit: limit,
    offset: offset,
  );

  @override
  void rawQuery(String sql, [List<Object?>? arguments]) =>
      _inner.rawQuery(sql, arguments);
}
