import 'dart:typed_data';

import 'talk_client.dart';

/// What starting up and signing in need of [TalkClient], so that both can be
/// tested without a store or a server.
abstract interface class TalkSession {
  SessionState get sessionState;
  Stream<SessionState> get onSessionState;
  String? get userId;

  Future<bool> restore();
  Future<void> connect(String serverName);
  Future<void> register({
    required String inviteCode,
    required String username,
    required String password,
    required String displayName,
  });
  Future<void> login(String username, String password);
  Future<void> setProfile({String? displayName, Uint8List? avatar});
  Future<void> logout();
  Future<void> dispose();
}

/// Where the app's one [TalkSession] comes from.
abstract interface class SessionSource {
  /// Fails like [TalkClient.open].
  Future<TalkSession> open();

  /// Deletes a store that can't be opened, and its key. Fails like
  /// [TalkClient.deleteStore].
  Future<void> deleteStore();
}

class TalkClientSource implements SessionSource {
  const TalkClientSource();

  @override
  Future<TalkSession> open() async =>
      TalkClientSession(await TalkClient.open());

  @override
  Future<void> deleteStore() => TalkClient.deleteStore();
}

class TalkClientSession implements TalkSession {
  TalkClientSession(this.client);

  final TalkClient client;

  @override
  SessionState get sessionState => client.sessionState;

  @override
  Stream<SessionState> get onSessionState => client.onSessionState;

  @override
  String? get userId => client.userId;

  @override
  Future<bool> restore() => client.restore();

  @override
  Future<void> connect(String serverName) => client.connect(serverName);

  @override
  Future<void> register({
    required String inviteCode,
    required String username,
    required String password,
    required String displayName,
  }) => client.register(
    inviteCode: inviteCode,
    username: username,
    password: password,
    displayName: displayName,
  );

  @override
  Future<void> login(String username, String password) =>
      client.login(username, password);

  @override
  Future<void> setProfile({String? displayName, Uint8List? avatar}) =>
      client.setProfile(displayName: displayName, avatar: avatar);

  @override
  Future<void> logout() => client.logout();

  @override
  Future<void> dispose() => client.dispose();
}
