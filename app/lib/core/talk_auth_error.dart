import 'dart:io' show HttpDate, HttpException;

import 'package:matrix/matrix.dart' show MatrixException;

/// Why connecting, registering or logging in failed, with a [message] that can
/// be shown to the user as it is.
sealed class TalkAuthError implements Exception {
  const TalkAuthError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The code is used, expired, unknown, or held by another registration that
/// was not finished. Synapse does not say which.
class InviteInvalid extends TalkAuthError {
  const InviteInvalid()
    : super(
        "This invite code isn't valid. It may have been used already or have "
        'expired. Ask for a new one.',
      );
}

class UsernameTaken extends TalkAuthError {
  const UsernameTaken()
    : super('This username is already taken. Choose another one.');
}

class UsernameInvalid extends TalkAuthError {
  const UsernameInvalid()
    : super(
        'A username can only have small letters, numbers and the signs '
        '. _ = - / +',
      );
}

class WrongPassword extends TalkAuthError {
  const WrongPassword() : super('The username or password is wrong.');
}

class TooManyAttempts extends TalkAuthError {
  const TooManyAttempts({this.retryAfter})
    : super('Too many attempts. Wait a few minutes and try again.');

  /// How long the server asks to wait, from nothing to an hour. Null if it did
  /// not say.
  final Duration? retryAfter;
}

class ServerUnreachable extends TalkAuthError {
  const ServerUnreachable()
    : super(
        "The server can't be reached. Check your connection and the server "
        'name.',
      );
}

class ServerAddressInvalid extends TalkAuthError {
  const ServerAddressInvalid()
    : super("This isn't a server name. It should look like talk.example.org.");
}

/// The server, or something on the way to it, asked for a connection without
/// encryption.
class ServerNotSecure extends TalkAuthError {
  const ServerNotSecure()
    : super(
        "This server doesn't offer a secure connection, so nothing was sent "
        'to it.',
      );
}

/// An earlier attempt with this code did create the account, under another
/// name than the one asked for now.
class AlreadyRegistered extends TalkAuthError {
  const AlreadyRegistered(this.username)
    : super('Your account was already created, with the username $username.');

  final String username;
}

/// The encryption library did not load. Without it the Matrix SDK would go on
/// and send everything readable.
class EncryptionUnavailable extends TalkAuthError {
  const EncryptionUnavailable()
    : super(
        "Encryption doesn't work on this device, so Novrin Talk can't be "
        'used here.',
      );
}

/// The server ended the session of [username] on this device, and someone else
/// wants to sign in. That would delete the messages, so it takes a logout.
class OtherAccountOnDevice extends TalkAuthError {
  const OtherAccountOnDevice(this.username)
    : super(
        'This device still has the messages of $username. Sign in as '
        '$username, or log out first to delete them.',
      );

  final String username;
}

/// The server ended the session on this device, and `TalkClient.connect` was
/// given a server that the account does not belong to.
class OtherServer extends TalkAuthError {
  const OtherServer(this.serverName)
    : super(
        'The account on this device belongs to $serverName. Connect to that '
        'server, or log out first to delete its messages.',
      );

  /// The domain of the account's user ID.
  final String serverName;
}

/// A refusal without a class of its own.
class AuthRefused extends TalkAuthError {
  const AuthRefused(this.code) : super('The server refused this ($code).');

  /// The Matrix error code, such as `M_USER_DEACTIVATED`.
  final String code;
}

/// Maps a refusal by the homeserver. `M_FORBIDDEN` is read as a refused login;
/// during registration it means something else and must be handled first.
TalkAuthError mapAuthError(MatrixException e) => switch (e.errcode) {
  'M_UNAUTHORIZED' => const InviteInvalid(),
  'M_USER_IN_USE' => const UsernameTaken(),
  'M_INVALID_USERNAME' => const UsernameInvalid(),
  'M_FORBIDDEN' => const WrongPassword(),
  'M_LIMIT_EXCEEDED' => TooManyAttempts(retryAfter: _retryAfter(e)),
  final code => AuthRefused(
    code.length <= 64 && _errorCode.hasMatch(code) ? code : 'M_UNKNOWN',
  ),
};

Duration? _retryAfter(MatrixException e) {
  final milliseconds = switch (e.raw['retry_after_ms']) {
    final num inBody when inBody >= 0 => inBody,
    _ => _parseRetryAfter(e.response?.headers['retry-after']),
  };
  // A date in the header can be over.
  if (milliseconds == null || milliseconds < 0) return null;
  // Before it is rounded: a number in JSON can be infinite.
  final limited = milliseconds.clamp(0, Duration.millisecondsPerHour);
  return Duration(milliseconds: limited.round());
}

/// The milliseconds that the header, a number of seconds or a date, stands for.
num? _parseRetryAfter(String? header) {
  if (header == null) return null;
  if (_digits.hasMatch(header)) return num.parse(header) * 1000.0;
  try {
    return HttpDate.parse(header).difference(DateTime.now()).inMilliseconds;
  } on HttpException {
    return null;
  }
}

final _digits = RegExp(r'^[0-9]+$');

/// The server can send any text as a code, and [AuthRefused] shows it.
final _errorCode = RegExp(r'^M_[A-Z_]+$');
