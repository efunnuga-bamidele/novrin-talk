import 'dart:async';
import 'dart:typed_data';

import 'package:novrin_talk/core/profile_photo.dart';
import 'package:novrin_talk/core/session.dart';
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';

/// Stands in for the store and the server. Each entry of [opens] is the error
/// of one attempt to open, or null for one that works.
class FakeSource implements SessionSource {
  FakeSource({
    FakeSession? session,
    this.opens = const [],
    this.deletes = const [],
  }) : session = session ?? FakeSession();

  final FakeSession session;
  final List<Object?> opens;

  /// Like [opens], for deleting the store.
  final List<Object?> deletes;

  var opened = 0;

  /// How often the store was asked to be deleted.
  var storesDeleted = 0;

  @override
  Future<TalkSession> open() async {
    final error = opens.elementAtOrNull(opened++);
    if (error != null) throw error;
    return session;
  }

  @override
  Future<void> deleteStore() async {
    final error = deletes.elementAtOrNull(storesDeleted++);
    if (error != null) throw error;
  }
}

class FakeSession implements TalkSession {
  FakeSession({this.stored = SessionState.signedOut, this.restoreErrors = 0});

  /// What [restore] finds.
  SessionState stored;

  /// How often [restore] fails first.
  int restoreErrors;

  /// The names of the calls, with what was passed to those that sign in.
  final calls = <String>[];

  /// The errors of the next calls to the server; null for one that works.
  final answers = <Object?>[];

  /// The errors of the next calls to [setProfile]; null for one that works.
  final photoAnswers = <Object?>[];

  Object? connectError;
  Object? logoutError;

  /// Holds up the calls to the server.
  Completer<void>? gate;

  final _states = StreamController<SessionState>.broadcast();

  @override
  var sessionState = SessionState.signedOut;

  @override
  String? get userId =>
      sessionState == SessionState.signedOut ? null : '@ada:talk.example.org';

  @override
  Stream<SessionState> get onSessionState => _states.stream;

  void become(SessionState state) {
    sessionState = state;
    _states.add(state);
  }

  @override
  Future<bool> restore() async {
    calls.add('restore');
    if (restoreErrors-- > 0) throw const SessionUnreadable();
    become(stored);
    return stored != SessionState.signedOut;
  }

  Future<void> _signIn(String call) async {
    calls.add(call);
    await gate?.future;
    final error = answers.isEmpty ? null : answers.removeAt(0);
    if (error != null) throw error;
    become(SessionState.signedIn);
  }

  @override
  Future<void> connect(String serverName) async {
    calls.add('connect $serverName');
    if (connectError case final error?) throw error;
  }

  @override
  Future<void> register({
    required String inviteCode,
    required String username,
    required String password,
    required String displayName,
  }) => _signIn('register $inviteCode $username $password $displayName');

  @override
  Future<void> login(String username, String password) =>
      _signIn('login $username $password');

  @override
  Future<void> setProfile({String? displayName, Uint8List? avatar}) async {
    calls.add('photo $avatar');
    final error = photoAnswers.isEmpty ? null : photoAnswers.removeAt(0);
    if (error != null) throw error;
  }

  @override
  Future<void> logout() async {
    calls.add('logout');
    if (logoutError case final error?) throw error;
    stored = SessionState.signedOut;
    become(SessionState.signedOut);
  }

  @override
  Future<void> dispose() async => calls.add('dispose');
}

/// Each entry of [picks] is what comes of one time: a photo, null for none, or
/// an error.
class FakePhotoPicker implements PhotoPicker {
  FakePhotoPicker(this.picks);

  final List<Object?> picks;

  @override
  Future<Uint8List?> pick() async {
    final pick = picks.removeAt(0);
    if (pick is Exception) throw pick;
    return pick as Uint8List?;
  }
}
