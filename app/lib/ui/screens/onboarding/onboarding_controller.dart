import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../config.dart';
import '../../../core/boot.dart';
import '../../../core/profile_photo.dart';
import '../../../core/session.dart';
import '../../../core/store.dart';
import '../../../core/talk_auth_error.dart';

/// The server this build is for, or empty when the person has to type one: the
/// placeholder of an unconfigured build is nobody's server.
final offeredServerProvider = Provider<String>(
  (ref) => kDefaultServer == 'talk.example.org' ? '' : kDefaultServer,
);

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
    this.existingUsername,
  });

  final OnboardingForm form;
  final String message;

  /// What to change; null when it is not about one field.
  final OnboardingField? field;

  /// The name an earlier attempt already created the account with.
  final String? existingUsername;
}

class OnboardingController extends Notifier<OnboardingState> {
  static const minPassword = 8;

  static final _username = RegExp(r'^[a-z0-9._=\-/+]+$');

  @override
  OnboardingState build() => const OnboardingState();

  /// The [photo] follows once the account is there: see [photoUploadProvider].
  Future<bool> createAccount({
    required String server,
    required String inviteCode,
    required String username,
    required String displayName,
    required String password,
    Uint8List? photo,
  }) {
    final name = _normalised(username);
    return _send(
      OnboardingForm.create,
      {
        OnboardingField.server: _serverMissing(server),
        OnboardingField.inviteCode: inviteCode.trim().isEmpty
            ? 'Type the invite code you were given.'
            : null,
        OnboardingField.username: name.isEmpty
            ? 'Choose a username.'
            : _username.hasMatch(name)
            ? null
            : const UsernameInvalid().message,
        OnboardingField.displayName: displayName.trim().isEmpty
            ? 'Type the name others will see.'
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
          username: name,
          password: password,
          displayName: displayName.trim(),
        );
        if (photo != null) {
          unawaited(ref.read(photoUploadProvider.notifier).send(photo));
        }
      },
    );
  }

  Future<bool> signIn({
    required String server,
    required String username,
    required String password,
  }) {
    final name = _normalised(username);
    return _send(
      OnboardingForm.signIn,
      {
        OnboardingField.server: _serverMissing(server),
        OnboardingField.username: name.isEmpty ? 'Type your username.' : null,
        OnboardingField.password: _passwordMissing(password),
      },
      (session) async {
        await session.connect(server);
        await session.login(name, password);
      },
    );
  }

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

  /// The server only has small letters, and a keyboard may add a space.
  static String _normalised(String username) => username.trim().toLowerCase();

  static String? _serverMissing(String server) =>
      server.trim().isEmpty ? 'Type the address of the server.' : null;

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
    if (form != OnboardingForm.signInAgain) {
      // One that failed belongs to an account that is no longer signed in.
      ref.read(photoUploadProvider.notifier).skip();
    }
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
    // Under a field that the form does not have, nobody would see it.
    FormProblem at(OnboardingField field, String message) => FormProblem(
      form,
      message,
      field:
          form == OnboardingForm.signInAgain &&
              field != OnboardingField.password
          ? null
          : field,
    );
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
      OtherServer(:final message) ||
      ServerAddressInvalid(:final message) ||
      ServerNotSecure(:final message) => at(OnboardingField.server, message),
      TooManyAttempts(:final retryAfter) => FormProblem(
        form,
        'Too many attempts. Wait ${_wait(retryAfter)} and try again.',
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

  /// Rounded up, so that nobody is told to try again too early.
  static String _wait(Duration? time) {
    if (time == null) return 'a few minutes';
    final minutes = (time.inMilliseconds / Duration.millisecondsPerMinute)
        .ceil();
    return switch (minutes) {
      <= 1 => 'a minute',
      <= 10 => '$minutes minutes',
      <= 55 => '${(minutes / 5).ceil() * 5} minutes',
      _ => 'an hour',
    };
  }
}
