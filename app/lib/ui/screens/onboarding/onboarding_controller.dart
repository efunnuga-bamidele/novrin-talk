import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../config.dart';
import '../../../core/boot.dart';
import '../../../core/session.dart';
import '../../../core/store.dart';
import '../../../core/talk_auth_error.dart';

/// The server this build is for, or empty when the person has to type one: the
/// placeholder of an unconfigured build is nobody's server.
final offeredServerProvider = Provider<String>(
  (ref) => kDefaultServer == 'talk.example.org' ? '' : kDefaultServer,
);

final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final onboardingProvider =
    NotifierProvider<OnboardingController, OnboardingState>(
      OnboardingController.new,
    );

enum OnboardingForm { create, signIn, signInAgain }

enum OnboardingField { server, inviteCode, username, displayName, password }

@immutable
class OnboardingState {
  const OnboardingState({this.sending, this.problem});

  /// The form that is being sent.
  final OnboardingForm? sending;
  final FormProblem? problem;
}

/// Why [form] could not be sent. Never contains what was typed, except for the
/// username.
@immutable
class FormProblem {
  const FormProblem(
    this.form,
    this.message, {
    this.field,
    this.tryAfter,
    this.existingUsername,
  });

  final OnboardingForm form;
  final String message;

  /// What to change; null when it is not about one field.
  final OnboardingField? field;

  /// When the server is likely to listen again.
  final DateTime? tryAfter;

  /// The name an earlier attempt already created the account with.
  final String? existingUsername;
}

class OnboardingController extends Notifier<OnboardingState> {
  static const minPassword = 8;

  /// The "few minutes" of [TooManyAttempts], which does not carry the time the
  /// server asked for.
  static const _tooManyWait = Duration(minutes: 5);

  static final _username = RegExp(r'^[a-z0-9._=\-/+]+$');

  @override
  OnboardingState build() => const OnboardingState();

  Future<bool> createAccount({
    required String server,
    required String inviteCode,
    required String username,
    required String displayName,
    required String password,
  }) => _send(
    OnboardingForm.create,
    {
      OnboardingField.server: _serverMissing(server),
      OnboardingField.inviteCode: inviteCode.trim().isEmpty
          ? 'Type the invite code you were given.'
          : null,
      OnboardingField.username: username.trim().isEmpty
          ? 'Choose a username.'
          : _username.hasMatch(username.trim())
          ? null
          : const UsernameInvalid().message,
      OnboardingField.displayName: displayName.trim().isEmpty
          ? 'Type the name your family will see.'
          : null,
      OnboardingField.password: password.length < minPassword
          ? 'Use at least $minPassword characters.'
          : null,
    },
    (session) async {
      await session.connect(server);
      // After a lost connection the same code continues the same registration.
      await session.register(
        inviteCode: inviteCode,
        username: username.trim(),
        password: password,
        displayName: displayName.trim(),
      );
    },
  );

  Future<bool> signIn({
    required String server,
    required String username,
    required String password,
  }) => _send(
    OnboardingForm.signIn,
    {
      OnboardingField.server: _serverMissing(server),
      OnboardingField.username: username.trim().isEmpty
          ? 'Type your username.'
          : null,
      OnboardingField.password: _passwordMissing(password),
    },
    (session) async {
      await session.connect(server);
      await session.login(username.trim(), password);
    },
  );

  /// Continues as [userId] after the server ended the session.
  Future<bool> signInAgain({
    required String userId,
    required String password,
  }) => _send(OnboardingForm.signInAgain, {
    OnboardingField.password: _passwordMissing(password),
  }, (session) => session.login(userId, password));

  /// Called when [field] is edited: what was wrong with it may no longer be.
  void edited(OnboardingField field) {
    if (state.problem?.field == field) {
      state = OnboardingState(sending: state.sending);
    }
  }

  static String? _serverMissing(String server) => server.trim().isEmpty
      ? "Type the address of your family's server."
      : null;

  static String? _passwordMissing(String password) =>
      password.isEmpty ? 'Type your password.' : null;

  /// Returns whether it worked. Does nothing while a form is being sent.
  Future<bool> _send(
    OnboardingForm form,
    Map<OnboardingField, String?> checks,
    Future<void> Function(TalkSession session) action,
  ) async {
    if (state.sending != null) return false;
    for (final MapEntry(key: field, value: message) in checks.entries) {
      if (message == null) continue;
      state = OnboardingState(
        problem: FormProblem(form, message, field: field),
      );
      return false;
    }
    final session = ref.read(bootProvider.notifier).session;
    if (session == null) return false;
    state = OnboardingState(sending: form);
    FormProblem? problem;
    try {
      await action(session);
    } catch (e) {
      problem = _problem(form, e);
    }
    if (ref.mounted) state = OnboardingState(problem: problem);
    return problem == null;
  }

  FormProblem _problem(OnboardingForm form, Object error) {
    FormProblem at(OnboardingField field, String message) =>
        FormProblem(form, message, field: field);
    return switch (error) {
      InviteInvalid(:final message) => at(OnboardingField.inviteCode, message),
      AlreadyRegistered(:final message, :final username) => FormProblem(
        form,
        message,
        field: OnboardingField.username,
        existingUsername: username,
      ),
      UsernameTaken(:final message) ||
      UsernameInvalid(:final message) => at(OnboardingField.username, message),
      WrongPassword(:final message) => at(OnboardingField.password, message),
      ServerAddressInvalid(:final message) ||
      ServerNotSecure(:final message) => at(OnboardingField.server, message),
      TooManyAttempts() => FormProblem(
        form,
        'Too many attempts.',
        tryAfter: ref.read(clockProvider)().add(_tooManyWait),
      ),
      ServerUnreachable(:final message) when form == OnboardingForm.create =>
        FormProblem(
          form,
          '$message What you typed is still here, and your invite code still '
          'works on this device. Join again to carry on.',
        ),
      TalkAuthError(:final message) ||
      TalkStoreError(:final message) => FormProblem(form, message),
      _ => FormProblem(form, 'Something went wrong on this device. Try again.'),
    };
  }
}
