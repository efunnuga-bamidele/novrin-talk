import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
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

  group('how long to wait after too many attempts:', () {
    Duration? wait({Object? inBody, String? inHeader}) {
      final error = mapAuthError(
        MatrixException(
          http.Response(
            jsonEncode({
              'errcode': 'M_LIMIT_EXCEEDED',
              'error': 'Too Many Requests',
              'retry_after_ms': ?inBody,
            }),
            429,
            headers: {'retry-after': ?inHeader},
          ),
        ),
      );
      return (error as TooManyAttempts).retryAfter;
    }

    test('what the server says, in either place', () {
      expect(wait(inBody: 2500), const Duration(milliseconds: 2500));
      expect(wait(inBody: 2500.4), const Duration(milliseconds: 2500));
      expect(wait(inHeader: '90'), const Duration(seconds: 90));
      expect(wait(inBody: 2500, inHeader: '90'), wait(inBody: 2500));
      expect(wait(inBody: 'soon', inHeader: '90'), wait(inHeader: '90'));
    });

    test('the header can be a date', () {
      final date = DateTime.now().add(const Duration(minutes: 10));
      expect(
        wait(inHeader: HttpDate.format(date))!.inSeconds,
        closeTo(600, 30),
      );
      expect(
        wait(inHeader: 'Wed, 21 Oct 2215 07:28:00 GMT'),
        const Duration(hours: 1),
      );
    });

    test('from nothing to an hour', () {
      const hour = Duration(hours: 1);
      final huge = '9' * 400;
      expect(wait(inBody: 0), Duration.zero);
      expect(wait(inBody: 3600001), hour);
      expect(wait(inBody: 9223372036854775807), hour);
      expect(wait(inHeader: '0'), Duration.zero);
      expect(wait(inHeader: '3601'), hour);
      expect(wait(inHeader: huge), hour);
      final infinite = jsonDecode(
        '{"errcode": "M_LIMIT_EXCEEDED", "retry_after_ms": $huge}',
      );
      expect(
        (mapAuthError(
          MatrixException.fromJson(infinite),
        ) as TooManyAttempts).retryAfter,
        hour,
      );
    });

    test('unknown when the server says nothing or nothing sensible', () {
      expect(wait(), isNull);
      expect(wait(inBody: '2500'), isNull);
      expect(wait(inBody: [2500]), isNull);
      for (final header in ['', 'soon', '-5', '1.5', '0x10', '5 minutes']) {
        expect(wait(inHeader: header), isNull, reason: header);
      }
      expect(const TooManyAttempts().retryAfter, isNull);
    });

    test('a negative time is as good as none', () {
      const past = 'Wed, 21 Oct 2015 07:28:00 GMT';
      expect(wait(inBody: -5000), isNull);
      expect(wait(inBody: -0.5), isNull);
      expect(wait(inHeader: past), isNull);
      expect(wait(inBody: -5000, inHeader: '90'), wait(inHeader: '90'));
      expect(wait(inBody: -5000, inHeader: past), isNull);
    });
  });

  test('any other refusal keeps its error code', () {
    expect(
      mapAuthError(refusal('M_USER_DEACTIVATED', 'Deactivated')),
      isA<AuthRefused>().having((e) => e.code, 'code', 'M_USER_DEACTIVATED'),
    );
  });
}
