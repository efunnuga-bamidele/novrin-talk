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
  const TooManyAttempts()
    : super('Too many attempts. Wait a few minutes and try again.');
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
  'M_LIMIT_EXCEEDED' => const TooManyAttempts(),
  final code => AuthRefused(
    code.length <= 64 && _errorCode.hasMatch(code) ? code : 'M_UNKNOWN',
  ),
};

/// The server can send any text as a code, and [AuthRefused] shows it.
final _errorCode = RegExp(r'^M_[A-Z_]+$');
