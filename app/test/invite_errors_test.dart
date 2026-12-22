import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:novrin_talk/core/talk_auth_error.dart';

/// Bodies as Synapse 1.167 sends them.
MatrixException refusal(String errcode, String error) =>
    MatrixException.fromJson({'errcode': errcode, 'error': error});

void main() {
  // Synapse gives a used, an expired, an unknown and a held code this answer.
  test('a refused invite code is InviteInvalid', () {
    final error = mapAuthError(
      MatrixException.fromJson({
        'session': 'abc',
        'flows': [
          {
            'stages': ['m.login.registration_token', 'm.login.dummy'],
          },
        ],
        'params': <String, Object?>{},
        'completed': <String>[],
        'error': 'Invalid registration token',
        'errcode': 'M_UNAUTHORIZED',
      }),
    );

    expect(error, isA<InviteInvalid>());
    expect(
      error.message,
      "This invite code isn't valid. It may have been used already or have "
      'expired. Ask for a new one.',
    );
  });

  test('a taken username is UsernameTaken', () {
    expect(
      mapAuthError(refusal('M_USER_IN_USE', 'User ID already taken.')),
      isA<UsernameTaken>(),
    );
  });

  test('a refused login is WrongPassword', () {
    expect(
      mapAuthError(refusal('M_FORBIDDEN', 'Invalid username or password')),
      isA<WrongPassword>(),
    );
  });

  test(
    'a username with characters Matrix does not allow is UsernameInvalid',
    () {
      expect(
        mapAuthError(refusal('M_INVALID_USERNAME', 'User ID can only contain')),
        isA<UsernameInvalid>(),
      );
    },
  );

  test('too many attempts is TooManyAttempts', () {
    expect(
      mapAuthError(refusal('M_LIMIT_EXCEEDED', 'Too Many Requests')),
      isA<TooManyAttempts>(),
    );
  });

  test('any other refusal keeps its error code', () {
    expect(
      mapAuthError(refusal('M_USER_DEACTIVATED', 'Deactivated')),
      isA<AuthRefused>().having((e) => e.code, 'code', 'M_USER_DEACTIVATED'),
    );
  });
}
