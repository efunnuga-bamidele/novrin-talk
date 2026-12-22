import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as flutter_vodozemac;
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as matrix;
// ignore: implementation_imports, the SDK throws it but does not export it.
import 'package:matrix/src/utils/client_init_exception.dart' as matrix;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vodozemac/vodozemac.dart' as vodozemac;

import 'pending_registration.dart';
import 'server_address.dart';
import 'store.dart';
import 'talk_auth_error.dart';

export 'store.dart' show TalkStoreError;
export 'talk_auth_error.dart';

/// The app's connection to its homeserver: one account on one device.
///
/// Methods that talk to the server throw a [TalkAuthError]. Neither those nor
/// the logs contain a password, an access token or an invite code.
class TalkClient {
  TalkClient._(this._raw, this._pending, this._http);

  final _SdkClient _raw;
  final PendingRegistrations _pending;
  final SecureHttpClient _http;

  /// Kept here because the SDK forgets its own when a session ends.
  Uri? _server;

  /// Opens the store, without contacting any server. Call [restore] next.
  ///
  /// Throws a [TalkStoreError], or [EncryptionUnavailable]. The store is in
  /// the app's own data directory unless [directory] is given.
  static Future<TalkClient> open({
    String name = 'novrin_talk',
    StoreKeyProvider? keys,
    Directory? directory,
    @visibleForTesting
    Future<void> Function() initEncryption = flutter_vodozemac.init,
  }) async {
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
    final httpClient = SecureHttpClient();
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

  /// `@name:server`, or null when signed out.
  String? get userId => _raw.userID;

  /// Finds the server and checks that it answers. Needed before [register] and
  /// [login], but not before [restore].
  Future<void> connect(String serverName) => _mapErrors(() async {
    final url = await discoverHomeserver(parseServerAddress(serverName), _http);
    await _raw.checkHomeserver(url, checkWellKnown: false);
    _server = url;
  });

  /// Creates an account with a single-use [inviteCode] and signs in.
  ///
  /// After an error, call it again with the same code: it continues where the
  /// last attempt stopped, also when the account was created but the answer
  /// got lost, and also after a restart of the app.
  Future<void> register({
    required String inviteCode,
    required String username,
    required String password,
    required String displayName,
  }) => _mapErrors(() async {
    final code = inviteCode.trim();
    final server = _signedOutServer();
    final api = matrix.MatrixApi(homeserver: server, httpClient: _http);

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

  Future<void> login(String username, String password) => _mapErrors(() async {
    final api = matrix.MatrixApi(
      homeserver: _signedOutServer(),
      httpClient: _http,
    );
    final account = await api.login(
      matrix.AuthenticationTypes.password,
      identifier: matrix.AuthenticationUserIdentifier(user: username.trim()),
      password: password,
      initialDeviceDisplayName: _deviceName,
    );
    api.accessToken = account.accessToken;
    await _startSession(
      api,
      userId: account.userId,
      deviceId: matrix.DeviceId(account.deviceId),
    );
  });

  /// Continues the session in the store and returns whether there was one.
  /// Works without a connection; the sync starts when the server is back.
  ///
  /// Throws [SessionUnreadable], after which this client is closed. The store
  /// is left as it was.
  Future<bool> restore() async {
    if (_raw.isLogged()) return true;
    _raw.keepStore = true;
    try {
      await _raw.init(waitForFirstSync: false);
    } catch (_) {
      await dispose();
      throw const SessionUnreadable();
    } finally {
      _raw.keepStore = false;
    }
    _server = _raw.homeserver ?? _server;
    return _raw.isLogged();
  }

  /// Signs out and deletes everything this device has stored of the account.
  ///
  /// Without a connection the server can't be told, and goes on listing this
  /// device; what is stored here is deleted all the same.
  Future<void> logout() async {
    try {
      await _raw.logout();
    } on Exception {
      // The SDK has emptied the store before passing on the server's error.
    }
    await _pending.clear();
  }

  Future<void> setProfile({String? displayName, Uint8List? avatar}) =>
      _mapErrors(() async {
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

  /// Stops syncing and closes the store. The account stays signed in.
  Future<void> dispose() async {
    await _raw.dispose();
    _http.close();
  }

  Uri _signedOutServer() {
    // The server would create the account or device before the SDK refuses.
    if (_raw.isLogged()) throw StateError('already signed in');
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
          // Saved before the code is sent: from then on the server accepts the
          // code in this session only.
          pending ??= await _pending.add(
            server,
            code,
            session: session,
            password: password,
          );
          final next = _nextStage(e);
          if (next == null || next == auth?.type) {
            throw const AuthRefused('M_UNRECOGNIZED');
          }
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
    // The change itself may have been interrupted, so any of these can be the
    // account's password now.
    final current = {password, ?pending.nextPassword, pending.password};
    if (current.length == 1) return;
    await _pending.setNextPassword(server, code, password);
    for (final old in current.toList().reversed) {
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
    try {
      await _raw.init(
        newToken: api.accessToken,
        newUserID: userId,
        newHomeserver: api.homeserver,
        newDeviceID: deviceId,
        newDeviceName: _deviceName,
      );
      if (!_raw.encryptionEnabled) {
        await _raw.clear();
        throw const EncryptionUnavailable();
      }
    } catch (_) {
      // Not to leave a device behind that nobody can use. Its token is gone
      // from the store by now.
      unawaited(api.logout().then((_) {}, onError: (_) {}));
      rethrow;
    }
    await _pending.clear();
  }

  static final _deviceName = switch (Platform.operatingSystem) {
    'android' => 'Novrin Talk on Android',
    'macos' => 'Novrin Talk on macOS',
    _ => 'Novrin Talk on Linux',
  };

  static Future<T> _mapErrors<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e) {
      // ClientInitException has the access token in a field.
      final cause = e is matrix.ClientInitException ? e.originalException : e;
      throw switch (cause) {
        TalkAuthError() || Error() || DatabaseException() => cause,
        matrix.MatrixException() => mapAuthError(cause),
        // No connection, no answer in time, or an answer that isn't Matrix,
        // such as the error page of a proxy in front of the server.
        _ => const ServerUnreachable(),
      };
    }
  }
}

class _SdkClient extends matrix.Client {
  _SdkClient(
    super.clientName, {
    required super.database,
    required http.Client super.httpClient,
    super.logLevel,
  });

  /// The SDK empties the store when it fails to start a session. For a stored
  /// one that would delete the account's only copy of its message keys.
  bool keepStore = false;

  @override
  Future<void> clear({
    matrix.SessionClearReason reason = matrix.SessionClearReason.unspecified,
  }) async {
    if (keepStore && reason == matrix.SessionClearReason.initFailed) return;
    await super.clear(reason: reason);
  }
}
