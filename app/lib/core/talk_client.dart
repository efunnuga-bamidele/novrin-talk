import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as flutter_vodozemac;
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as matrix;
// ignore: implementation_imports, the SDK throws it but does not export it.
import 'package:matrix/src/utils/client_init_exception.dart' as matrix;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vodozemac/vodozemac.dart' as vodozemac;

import 'pending_registration.dart';
import 'server_address.dart';
import 'store.dart';
import 'talk_auth_error.dart';
import 'talk_room_error.dart';

export 'store.dart' show TalkStoreError;
export 'talk_auth_error.dart';

enum SessionState {
  signedOut,
  signedIn,

  /// The server no longer accepts this device's session, for example because
  /// another device ended it or the server was restored from a backup. The
  /// messages and their keys are still here. [TalkClient.login] as the same
  /// user continues with them, [TalkClient.logout] deletes them.
  signedOutByServer,
}

/// The app's connection to its homeserver: one account on one device.
///
/// Methods that talk to the server throw a [TalkAuthError]. Neither those nor
/// the logs contain a password, an access token or an invite code.
///
/// Calls that change something run one after the other, in the order they were
/// made. All but [logout] do what [restore] does first, if nobody called it.
class TalkClient {
  TalkClient._(this._raw, this._pending, this._http) {
    _raw.onRejected = () {
      // The sync may notice that the token is gone before logout() is done.
      if (!_loggingOut) _updateState();
    };
  }

  /// The clients that are open or being opened, by the path of their store. One
  /// that was closed stays until the next [open].
  static final _clients = <String, Future<TalkClient>>{};

  /// The path of each [open] that has not returned yet, once per call. It may
  /// not have the lock of the store so far, or be waiting for a [dispose].
  static final _opening = <String>[];

  final _SdkClient _raw;
  final PendingRegistrations _pending;
  final SecureHttpClient _http;

  /// Kept here because the SDK forgets its own when a session ends.
  Uri? _server;

  var _sessionState = SessionState.signedOut;
  final _sessionStates = StreamController<SessionState>.broadcast();

  /// Completes when every call made so far has ended. Never fails.
  Future<void> _lastCall = Future.value();
  Future<void>? _restored;
  Future<void>? _disposed;
  var _loggingOut = false;

  /// Opens the store, without contacting any server. Call [restore] next.
  ///
  /// There is one client for a store at a time. While it is being opened or in
  /// use, further calls return the same one, whatever else they are given, and
  /// a [dispose] closes it for all of them. While it is being closed, they wait
  /// and then open a new one.
  ///
  /// Throws a [TalkStoreError], or [EncryptionUnavailable]. The store is in
  /// the app's own data directory unless [directory] is given.
  static Future<TalkClient> open({
    String name = 'novrin_talk',
    StoreKeyProvider? keys,
    Directory? directory,
    @visibleForTesting
    Future<void> Function() initEncryption = flutter_vodozemac.init,
    @visibleForTesting http.Client? transport,
  }) async {
    String? path;
    try {
      directory ??= await getApplicationSupportDirectory();
      path = '${directory.path}/$name.db';
      _opening.add(path);
      while (_clients.containsKey(path)) {
        final current = _clients[path]!;
        final client = await current;
        final closed = client._disposed ?? client._raw.closing;
        if (closed == null) return client;
        // Whoever closed it gets the error, if there is one.
        await closed.then((_) {}, onError: (_) {});
        if (identical(_clients[path], current)) _clients.remove(path);
      }

      final client = _open(name, keys, directory, initEncryption, transport);
      _clients[path] = client;
      try {
        return await client;
      } catch (_) {
        if (identical(_clients[path], client)) _clients.remove(path);
        rethrow;
      }
    } on FileSystemException {
      throw const StorageUnavailable();
    } on MissingPlatformDirectoryException {
      throw const StorageUnavailable();
    } on DatabaseException {
      throw const StorageUnavailable();
    } finally {
      _opening.remove(path);
    }
  }

  /// Deletes the store that [open] opens with the same arguments, and its key:
  /// the account's session, messages and message keys on this device. They are
  /// lost for good, so ask the person first. This is the way out when the store
  /// can't be opened any more; nothing in core calls it. If it opens, use
  /// [logout], which also tells the server.
  ///
  /// Afterwards [open] gives a new, signed-out client.
  ///
  /// Throws [StoreInUse] while there is a client for the store, here or in
  /// another process, [KeystoreUnavailable] or [StorageUnavailable]. Nothing
  /// was deleted then. Throws [StoreNotDeleted] if it stopped halfway: [open]
  /// may work already, and calling this again finishes it.
  static Future<void> deleteStore({
    String name = 'novrin_talk',
    StoreKeyProvider? keys,
    Directory? directory,
  }) async {
    try {
      directory ??= await getApplicationSupportDirectory();
      if (_opening.contains('${directory.path}/$name.db')) {
        throw const StoreInUse();
      }
      await deleteTalkStore(
        name,
        keys ?? SecureStorageKeyProvider(),
        directory: directory,
      );
    } on FileSystemException {
      throw const StorageUnavailable();
    } on MissingPlatformDirectoryException {
      throw const StorageUnavailable();
    }
  }

  static Future<TalkClient> _open(
    String name,
    StoreKeyProvider? keys,
    Directory directory,
    Future<void> Function() initEncryption,
    http.Client? transport,
  ) async {
    if (!vodozemac.isInitialized()) {
      try {
        await initEncryption();
      } catch (_) {
        // A library that can't be loaded is an Error, not an Exception.
        throw const EncryptionUnavailable();
      }
    }
    // Without the library the SDK runs unencrypted and says nothing. It would
    // also overwrite the encryption keys in the store.
    if (!vodozemac.isInitialized()) throw const EncryptionUnavailable();

    final database = await openTalkStore(
      name,
      keys ?? SecureStorageKeyProvider(),
      directory: directory,
    );
    final httpClient = SecureHttpClient(transport);
    try {
      return TalkClient._(
        _SdkClient(
          name,
          // No fileStorageLocation: the SDK writes files there unencrypted.
          database: await matrix.MatrixSdkDatabase.init(
            name,
            database: database,
            sqfliteFactory: databaseFactoryFfi,
          ),
          httpClient: httpClient,
          logLevel: matrix.Level.warning,
        ),
        await PendingRegistrations.open(database),
        httpClient,
      );
    } catch (_) {
      httpClient.close();
      await database.close();
      rethrow;
    }
  }

  /// The Matrix SDK's client, for rooms, messages and devices. Signing in and
  /// out goes through this class only.
  matrix.Client get raw => _raw;

  Stream<matrix.SyncUpdate> get onSync => _raw.onSync.stream;

  SessionState get sessionState => _sessionState;

  /// Every change of [sessionState].
  Stream<SessionState> get onSessionState => _sessionStates.stream;

  /// `@name:server`, or null in [SessionState.signedOut].
  String? get userId =>
      _sessionState == SessionState.signedOut ? null : _raw.userID;

  /// Finds the server and checks that it answers. Needed before [register] and
  /// [login], but not before [restore], nor after the server ended the session.
  ///
  /// In [SessionState.signedOutByServer] only the server of that account is
  /// accepted: the one its session came from, or the one that the domain of its
  /// user ID points to. Throws [OtherServer] for any other.
  ///
  /// Throws a [StateError] while signed in.
  Future<void> connect(String serverName) => _exclusive(() async {
    await _requireNoSession();
    final url = await discoverHomeserver(parseServerAddress(serverName), _http);
    if (_raw.rejected) await _requireOwnServer(url);
    // Not with the SDK's client, which would take over the address and so send
    // it the token of a session.
    final api = _Api(homeserver: url, httpClient: _http);
    if (!await _supportsVersionOf(api)) throw const ServerUnreachable();
    _server = url;
  });

  static Future<bool> _supportsVersionOf(matrix.MatrixApi api) async {
    try {
      final answer = await api.getVersions();
      return answer.versions.any(matrix.Client.supportedVersions.contains);
    } on TypeError {
      // JSON, but not what a Matrix server answers.
      return false;
    }
  }

  /// Creates an account with a single-use [inviteCode] and signs in.
  ///
  /// After an error, call it again with the same code: it continues where the
  /// last attempt stopped, also when the account was created but the answer
  /// got lost, and also after a restart of the app.
  ///
  /// Throws [OtherAccountOnDevice] in [SessionState.signedOutByServer].
  Future<void> register({
    required String inviteCode,
    required String username,
    required String password,
    required String displayName,
  }) => _exclusive(() async {
    final code = inviteCode.trim();
    final server = await _serverForSignIn();
    if (_raw.rejected) throw OtherAccountOnDevice(_raw.userID!.localpart);
    final api = _Api(homeserver: server, httpClient: _http);

    final account = await _createAccount(api, server, code, username, password);
    api.accessToken = account.accessToken;
    // Everything up to here can be repeated, so the profile comes before the
    // session: afterwards a failure could no longer be retried.
    await _settlePassword(api, server, code, account.userId, password);
    await api.setProfileField(account.userId, 'displayname', {
      'displayname': displayName,
    });
    await _startSession(
      api,
      userId: account.userId,
      deviceId: matrix.DeviceId(account.deviceId!),
    );
  });

  /// In [SessionState.signedOutByServer] this continues on the same device,
  /// with all its messages and keys, and throws [OtherAccountOnDevice] if it is
  /// another user who signs in.
  Future<void> login(String username, String password) => _exclusive(() async {
    final api = _Api(homeserver: await _serverForSignIn(), httpClient: _http);
    final keptUser = _raw.rejected ? _raw.userID : null;
    final account = await api.login(
      matrix.AuthenticationTypes.password,
      identifier: matrix.AuthenticationUserIdentifier(user: username.trim()),
      password: password,
      deviceId: keptUser == null ? null : _raw.deviceID,
      initialDeviceDisplayName: _deviceName,
    );
    api.accessToken = account.accessToken;
    if (keptUser == null) {
      await _startSession(
        api,
        userId: account.userId,
        deviceId: matrix.DeviceId(account.deviceId),
      );
    } else if (account.userId == keptUser) {
      await _continueSession(api);
    } else {
      _abandonDevice(api);
      throw OtherAccountOnDevice(keptUser.localpart);
    }
  });

  /// Continues the session in the store and returns whether there was one.
  /// Works without a connection; the sync starts when the server is back. Only
  /// then does it show if the server still accepts the session.
  ///
  /// Throws [SessionUnreadable] or [EncryptionUnavailable], after which this
  /// client is closed. The store is left as it was.
  Future<bool> restore() => _exclusive(() async {
    await _ensureRestored();
    return _raw.userID != null;
  });

  /// Signs out and deletes everything this device has stored of the account,
  /// and of sign-ups that were not finished.
  ///
  /// Without a connection the server can't be told, and goes on listing this
  /// device; what is stored here is deleted all the same. That is also so when
  /// called before [restore], which is the way out of [SessionUnreadable].
  Future<void> logout() => _exclusive(() async {
    if (_raw.closed) throw StateError('closed');
    _loggingOut = true;
    try {
      if (_raw.isLogged()) {
        await _raw.logout();
      } else {
        await _raw.clear(reason: matrix.SessionClearReason.logout);
      }
    } on Exception {
      // The SDK has emptied the store before passing on the server's error.
    } finally {
      _loggingOut = false;
      await _pending.clear();
    }
  });

  Future<void> setProfile({String? displayName, Uint8List? avatar}) =>
      _exclusive(() async {
        if (displayName != null) {
          await _raw.setProfileField(_raw.userID!, 'displayname', {
            'displayname': displayName,
          });
        }
        if (avatar != null) {
          await _raw.setAvatar(
            matrix.MatrixFile(bytes: avatar, name: 'avatar'),
          );
        }
      });

  /// Stops syncing and closes the store. The account stays signed in. A call
  /// that is still running fails, as without a connection.
  Future<void> dispose() => _disposed ??= _dispose();

  Future<void> _dispose() async {
    _http.close();
    // The SDK deletes the store if it is closed while a session starts.
    await _lastCall;
    await _raw.dispose();
    await _sessionStates.close();
  }

  /// Runs [action] when the calls before it have ended.
  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _lastCall.then((_) async {
      if (_disposed != null) throw StateError('closed');
      try {
        return await _mapErrors(action);
      } finally {
        _updateState();
      }
    });
    _lastCall = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _updateState() {
    final state = _raw.rejected
        ? SessionState.signedOutByServer
        // A session that could not be opened is not one.
        : _raw.isLogged() && !_raw.closed
        ? SessionState.signedIn
        : SessionState.signedOut;
    if (state == _sessionState || _disposed != null) return;
    _sessionState = state;
    _sessionStates.add(state);
  }

  /// Also fails again when it did: the client is closed then.
  Future<void> _ensureRestored() => _restored ??= _restore();

  Future<void> _restore() async {
    try {
      final stored = await _raw.database.getClient(_raw.clientName);
      if (stored?['token'] != null && stored?['olm_account'] == null) {
        // The SDK would make new keys and overwrite those of this device.
        throw const SessionUnreadable();
      }
      await _raw.init(
        waitForFirstSync: false,
        onInitStateChanged: _requireEncryption,
      );
      if (_raw.userID == null) return;
      _server = _raw.homeserver;
      // The app may have been closed before the sign-in could do it.
      await _pending.clear();
    } catch (e) {
      await _raw.dispose();
      if (_cause(e) is EncryptionUnavailable) throw _cause(e);
      throw const SessionUnreadable();
    }
  }

  /// Without encryption the SDK would go on, send everything readable and
  /// overwrite this device's keys in the store. This stops it before that.
  void _requireEncryption(matrix.InitState state) {
    if (state == matrix.InitState.settingUpEncryption &&
        _raw.encryption == null) {
      throw const EncryptionUnavailable();
    }
  }

  Future<void> _requireNoSession() async {
    await _ensureRestored();
    if (_raw.isLogged()) throw StateError('already signed in');
  }

  /// The next sign-in sends a password to [url], and hands it the kept session
  /// if it answers with the same user ID. Any server can do that.
  Future<void> _requireOwnServer(Uri url) async {
    if (url == _raw.homeserver) return;
    final domain = _raw.userID!.domain!;
    final own = await discoverHomeserver(parseServerAddress(domain), _http);
    if (url != own) throw OtherServer(domain);
  }

  Future<Uri> _serverForSignIn() async {
    // The server would create the account or device before the SDK refuses.
    await _requireNoSession();
    return _server ?? (throw StateError('connect() was not called'));
  }

  /// Goes through the stages of the registration, continuing an earlier
  /// attempt with the same code.
  Future<matrix.RegisterResponse> _createAccount(
    matrix.MatrixApi api,
    Uri server,
    String code,
    String username,
    String password,
  ) async {
    var pending = await _pending.find(server, code);
    var mayRestart = pending != null;
    // Posting only the session makes the server say which stages are done.
    var auth = pending == null
        ? null
        : matrix.AuthenticationData(session: pending.session);

    while (true) {
      try {
        return await api.register(
          username: username,
          password: pending?.password ?? password,
          initialDeviceDisplayName: _deviceName,
          auth: auth,
        );
      } on matrix.MatrixException catch (e) {
        final session = e.session;
        if (e.requireAdditionalAuthentication && session != null) {
          if (e.raw.containsKey('errcode')) {
            await _pending.remove(server, code);
            rethrow;
          }
          final next = _nextStage(e);
          if (next == null) {
            // It can't be finished, so nothing of it is kept.
            await _pending.remove(server, code);
            throw const AuthRefused('M_UNRECOGNIZED');
          }
          // Saved before the code is sent: from then on the server accepts the
          // code in this session only.
          pending ??= await _pending.add(
            server,
            code,
            session: session,
            password: password,
          );
          // Not accepted. The session may hold the code all the same.
          if (next == auth?.type) throw const AuthRefused('M_UNRECOGNIZED');
          auth = matrix.AuthenticationData(
            type: next,
            session: session,
            additionalFields: next == _tokenStage ? {'token': code} : null,
          );
          continue;
        }

        // Synapse gives these two no code of their own.
        if (mayRestart && e.errorMessage.startsWith('Unknown session ID')) {
          mayRestart = false;
          await _pending.remove(server, code);
          pending = auth = null;
          continue;
        }
        if (pending != null &&
            e.errorMessage.startsWith('A different user ID')) {
          // Without a name the server returns the account of the session.
          final existing = await api.register(
            password: pending.password,
            inhibitLogin: true,
            auth: matrix.AuthenticationData(session: pending.session),
          );
          throw AlreadyRegistered(existing.userId.localpart);
        }
        // Otherwise it would be read as a wrong password.
        if (e.errcode == 'M_FORBIDDEN') throw const AuthRefused('M_FORBIDDEN');
        rethrow;
      }
    }
  }

  static const _tokenStage = 'm.login.registration_token';

  /// The first stage that is left, if the app knows how to do it.
  static String? _nextStage(matrix.MatrixException e) {
    final done = e.completedAuthenticationFlows;
    for (final flow in e.authenticationFlows ?? const []) {
      final left = flow.stages.where((stage) => !done.contains(stage));
      if (left.isNotEmpty &&
          left.every(
            const {_tokenStage, matrix.AuthenticationTypes.dummy}.contains,
          )) {
        return left.first;
      }
    }
    return null;
  }

  /// Gives the account the [password] of this attempt if an earlier one had
  /// another. Nobody could sign in again otherwise: the user only knows this.
  Future<void> _settlePassword(
    matrix.MatrixApi api,
    Uri server,
    String code,
    matrix.UserId userId,
    String password,
  ) async {
    final pending = await _pending.find(server, code);
    if (pending == null) return;
    // Any change may have been interrupted, before or after the server made it,
    // so each of these can be the account's password now.
    final candidates = {...pending.laterPasswords.reversed, pending.password};
    if (candidates.length == 1 && candidates.contains(password)) return;
    await _pending.addPassword(server, code, password);
    for (final old in candidates) {
      try {
        await api.changePassword(
          password,
          auth: matrix.AuthenticationPassword(
            identifier: matrix.AuthenticationUserIdentifier(user: userId),
            password: old,
          ),
        );
        return;
      } on matrix.MatrixException catch (e) {
        if (e.errcode != 'M_FORBIDDEN') rethrow;
      }
    }
    throw const AuthRefused('M_FORBIDDEN');
  }

  /// Hands a new session to the SDK, which publishes this device's encryption
  /// keys and starts the sync.
  Future<void> _startSession(
    matrix.MatrixApi api, {
    required matrix.UserId userId,
    required matrix.DeviceId deviceId,
  }) async {
    _raw.startingNew = true;
    try {
      await _raw.init(
        newToken: api.accessToken,
        newUserID: userId,
        newHomeserver: api.homeserver,
        newDeviceID: deviceId,
        newDeviceName: _deviceName,
        onInitStateChanged: _requireEncryption,
      );
    } catch (_) {
      // Its token is gone from the store by now.
      _abandonDevice(api);
      rethrow;
    } finally {
      _raw.startingNew = false;
    }
    await _pending.clear();
  }

  /// Continues the session that the server had ended, on the same device: the
  /// message keys stay, and others go on encrypting to the identity they know.
  ///
  /// After an error it can be tried again. The device is not removed from the
  /// server then, which would delete the messages waiting for it there.
  Future<void> _continueSession(matrix.MatrixApi api) async {
    final userId = _raw.userID!;
    final deviceId = _raw.deviceID!;
    final olm = _raw.encryption?.olmManager;
    if (olm == null || !olm.enabled) throw const EncryptionUnavailable();
    // The SDK publishes these for a new device only, but the server may have
    // deleted them with the old session.
    await api.uploadKeys(
      deviceKeys: matrix.MatrixDeviceKeys.fromJson(
        olm.signJson({
          'user_id': userId,
          'device_id': deviceId,
          'algorithms': [
            matrix.AlgorithmTypes.olmV1Curve25519AesSha2,
            matrix.AlgorithmTypes.megolmV1AesSha2,
          ],
          'keys': {
            'curve25519:$deviceId': olm.identityKey,
            'ed25519:$deviceId': olm.fingerprintKey,
          },
        }),
      ),
    );
    // A server restored from a backup may not know the stored filter, and then
    // refuses every sync.
    await _raw.database.storeSyncFilterId(
      await api.defineFilter(userId, _raw.syncFilter),
    );

    _raw.rejected = false;
    try {
      await _raw.init(
        newToken: api.accessToken,
        newUserID: userId,
        newHomeserver: api.homeserver,
        newDeviceID: deviceId,
        newDeviceName: _deviceName,
        newOlmAccount: _raw.encryption!.pickledOlmAccount,
        onInitStateChanged: _requireEncryption,
      );
    } catch (_) {
      _raw.rejected = true;
      rethrow;
    }
    // Off since the session was rejected.
    _raw.backgroundSync = true;
  }

  /// Not to leave a device behind that nobody can use, if the server can be
  /// told.
  static void _abandonDevice(matrix.MatrixApi api) =>
      unawaited(api.logout().then((_) {}, onError: (_) {}));

  static final _deviceName = switch (Platform.operatingSystem) {
    'android' => 'Novrin Talk on Android',
    'macos' => 'Novrin Talk on macOS',
    _ => 'Novrin Talk on Linux',
  };

  static Future<T> _mapErrors<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e) {
      final cause = _cause(e);
      throw switch (cause) {
        TalkAuthError() ||
        TalkStoreError() ||
        Error() ||
        DatabaseException() => cause,
        matrix.MatrixException() => mapAuthError(cause),
        // No connection, no answer in time, or an answer that isn't Matrix,
        // such as the error page of a proxy in front of the server.
        _ => const ServerUnreachable(),
      };
    }
  }

  /// ClientInitException has the access token in a field.
  static Object _cause(Object error) =>
      error is matrix.ClientInitException ? error.originalException : error;
}

/// Keeps the headers of a refusal for asking too often, which the SDK drops:
/// [mapAuthError] looks there for the time to wait.
mixin _KeepsRetryAfter on matrix.MatrixApi {
  @override
  Never unexpectedResponse(http.BaseResponse response, Uint8List body) {
    try {
      super.unexpectedResponse(response, body);
    } on matrix.MatrixException catch (e) {
      if (response.statusCode == 429) {
        e.response = http.Response('', 429, headers: response.headers);
      }
      rethrow;
    }
  }
}

class _Api extends matrix.MatrixApi with _KeepsRetryAfter {
  _Api({super.homeserver, super.httpClient});
}

/// The SDK empties the store whenever a session fails to start or the server
/// rejects it, and with it the only copy of the account's message keys. This
/// one does so only for a new session, which has none yet, and at logout.
class _SdkClient extends matrix.Client with _KeepsRetryAfter {
  _SdkClient(
    super.clientName, {
    required super.database,
    required http.Client super.httpClient,
    super.logLevel,
  }) : super(onSoftLogout: (client) => (client as _SdkClient)._reject()) {
    httpClient = _EncryptedRoomsOnly(httpClient, _isEncrypted);
  }

  /// False too if the room or its encryption isn't known.
  bool _isEncrypted(String roomId) =>
      getRoomById(matrix.RoomId(roomId))?.encryptionAlgorithm ==
      matrix.AlgorithmTypes.megolmV1AesSha2;

  /// Sending waits for [userDeviceKeysLoading], which the SDK only sets at the
  /// start. While it fetches the devices of someone new, it takes them to have
  /// none, and they could never read what is sent in that moment.
  @override
  Future<void> updateUserDeviceKeys({Set<String>? additionalUsers}) {
    final update = super.updateUserDeviceKeys(additionalUsers: additionalUsers);
    userDeviceKeysLoading = Future.wait([?userDeviceKeysLoading, update]);
    return update;
  }

  /// The SDK reports what it is about to send as a sync of its own. A file has
  /// to be refused here: it is uploaded, readable, before its message is sent.
  @override
  Future<void> handleSync(
    matrix.SyncUpdate sync, {
    matrix.Direction? direction,
  }) async {
    for (final MapEntry(key: roomId, value: room)
        in (sync.rooms?.join ?? const {}).entries) {
      final sending = (room.timeline?.events ?? const []).any(
        (event) =>
            event.unsigned?[matrix.messageSendingStatusKey] ==
            matrix.EventStatus.sending.intValue,
      );
      if (sync.nextBatch.isEmpty && sending && !_isEncrypted(roomId)) {
        throw _NotSentUnencrypted();
      }
    }
    await super.handleSync(sync, direction: direction);
  }

  /// Whether the session being started is a new one.
  bool startingNew = false;

  /// Whether the server has ended the session. Everything but the sync goes on
  /// as before, so the messages stay readable.
  bool rejected = false;
  void Function()? onRejected;

  /// Completes when the store is closed. Null while the client is in use.
  Future<void>? closing;

  bool get closed => closing != null;

  @override
  bool isLogged() => super.isLogged() && !rejected;

  @override
  Future<void> clear({
    matrix.SessionClearReason reason = matrix.SessionClearReason.unspecified,
  }) async {
    switch (reason) {
      case matrix.SessionClearReason.unknownToken:
      case matrix.SessionClearReason.softLogoutRefreshFailed:
        await _reject();
      case matrix.SessionClearReason.initFailed when !startingNew:
        return;
      default:
        await super.clear(reason: reason);
        rejected = false;
    }
  }

  Future<void> _reject() async {
    if (!isLogged()) return;
    rejected = true;
    await abortSync();
    // Otherwise init() would refuse to continue the session later.
    onLoginStateChanged.add(matrix.LoginState.loggedOut);
    onRejected?.call();
  }

  @override
  Future<void> dispose({bool closeDatabase = true}) =>
      closing ??= super.dispose(closeDatabase: closeDatabase);
}

/// Refuses to send readable text, files, reactions or reasons to a room that
/// isn't known to be encrypted, where the SDK would send them as they are.
///
/// Done on the requests because some calls of the SDK that send to a room are
/// extension methods, which can't be overridden.
class _EncryptedRoomsOnly extends http.BaseClient {
  _EncryptedRoomsOnly(this._inner, this._isEncrypted);

  final http.Client _inner;
  final bool Function(String roomId) _isEncrypted;

  /// What the SDK leaves readable in encrypted rooms as well.
  static const _neverEncrypted = {
    matrix.EventTypes.Reaction,
    matrix.EventTypes.GroupCallMemberReaction,
  };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!_mayBeSent(request)) throw _NotSentUnencrypted();
    return _inner.send(request);
  }

  bool _mayBeSent(http.BaseRequest request) {
    // .../rooms/{room}/send/{type}/{id} or .../rooms/{room}/redact/{event}/{id}
    final path = request.url.pathSegments;
    final at = path.length - 5;
    if (at < 0 || path[at] != 'rooms') return true;
    final [room, action, type, _] = path.sublist(at + 1);
    if (action != 'send' && action != 'redact') return true;
    final content =
        jsonDecode((request as http.Request).body) as Map<String, Object?>;
    if (action == 'redact') {
      return content.keys.every((key) => key == 'with_rel_types') ||
          _isEncrypted(room);
    }
    if (type == matrix.EventTypes.Encrypted) {
      return content['algorithm'] == matrix.AlgorithmTypes.megolmV1AesSha2 &&
          content['ciphertext'] is String;
    }
    return _neverEncrypted.contains(type) && _isEncrypted(room);
  }

  @override
  void close() => _inner.close();
}

/// The SDK tries again for a minute, and then says nothing, unless the error
/// is a refusal by the server.
class _NotSentUnencrypted extends matrix.MatrixException
    implements RoomNotEncrypted {
  _NotSentUnencrypted()
    : super.fromJson({
        'errcode': 'M_FORBIDDEN',
        'error': const RoomNotEncrypted().message,
      });

  @override
  String get message => errorMessage;
}
