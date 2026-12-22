import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/boot.dart';
import '../../theme/glass.dart';
import 'account_form.dart';
import 'onboarding_controller.dart';
import 'parts.dart';
import 'photo_field.dart';

enum _Step { welcome, create, signIn }

/// From the first start to a signed-in account. Holds all that is typed, so
/// going back and forth between the pages loses nothing.
class Onboarding extends ConsumerStatefulWidget {
  const Onboarding({super.key, this.footer});

  /// Under the welcome page; for debug builds.
  final Widget? footer;

  @override
  ConsumerState<Onboarding> createState() => _OnboardingState();
}

class _OnboardingState extends ConsumerState<Onboarding> {
  late final _offered = ref.read(offeredServerProvider);
  late final _server = TextEditingController(text: _offered);
  final _inviteCode = TextEditingController();
  final _username = TextEditingController();
  final _displayName = TextEditingController();
  final _newPassword = TextEditingController();
  final _password = TextEditingController();
  Uint8List? _photo;

  late var _serverShown = _offered.isEmpty;
  var _step = _Step.welcome;

  @override
  void dispose() {
    for (final text in [
      _server,
      _inviteCode,
      _username,
      _displayName,
      _newPassword,
      _password,
    ]) {
      text.dispose();
    }
    super.dispose();
  }

  void _go(_Step step) => setState(() => _step = step);

  /// Not while a form is being sent: what comes of it is only shown there.
  void _back() {
    if (ref.read(onboardingProvider).sending == null) _go(_Step.welcome);
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: _step == _Step.welcome,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _back();
    },
    child: KeyedSubtree(key: ValueKey(_step), child: _page()),
  );

  Widget _page() {
    final controller = ref.read(onboardingProvider.notifier);
    final hiddenServer = _serverShown ? null : _offered;
    void showServer() => setState(() => _serverShown = true);
    final canGoBack = ref.watch(onboardingProvider).sending == null;

    switch (_step) {
      case _Step.welcome:
        return StartPage(
          title: 'Novrin Talk',
          lead: 'For family and friends, on a server run by someone you know.',
          children: [
            const GlassCard(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Column(
                children: [
                  Fact(
                    Icons.lock_outline_rounded,
                    'Only the people in a chat can read it. The person who '
                    "runs the server can't.",
                  ),
                  Fact(
                    Icons.key_off_outlined,
                    'That also means nobody can bring old messages back for '
                    'you. If you lose every device you use, they are gone.',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            FilledButton(
              onPressed: () => _go(_Step.create),
              child: const Text(
                'Join with an invite code',
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => _go(_Step.signIn),
              child: const Text(
                'I already have an account',
                textAlign: TextAlign.center,
              ),
            ),
            ?widget.footer,
          ],
        );
      case _Step.create:
        return StartPage(
          title: 'Join your family and friends',
          lead: _offered.isEmpty
              ? 'The person who runs the server can give you its address and '
                    'a code.'
              : 'The person who runs the server can give you a code.',
          onBack: _back,
          canGoBack: canGoBack,
          children: [
            AccountForm(
              form: OnboardingForm.create,
              texts: {
                OnboardingField.server: _server,
                OnboardingField.inviteCode: _inviteCode,
                OnboardingField.username: _username,
                OnboardingField.displayName: _displayName,
                OnboardingField.password: _newPassword,
              },
              hiddenServer: hiddenServer,
              onShowServer: showServer,
              action: 'Join',
              sending: 'Creating your account',
              note: Column(
                children: [
                  PhotoField(
                    photo: _photo,
                    onChanged: (photo) => setState(() => _photo = photo),
                  ),
                  const Fact(
                    Icons.info_outline_rounded,
                    'Keep your password somewhere safe. A new password would not '
                    'open your old messages, and nobody can reset that for you.',
                  ),
                ],
              ),
              onSend: () => controller.createAccount(
                server: _server.text,
                inviteCode: _inviteCode.text,
                username: _username.text,
                displayName: _displayName.text,
                password: _newPassword.text,
                photo: _photo,
              ),
            ),
          ],
        );
      case _Step.signIn:
        return StartPage(
          title: 'Welcome back',
          lead: 'Sign in with the username and password you chose.',
          onBack: _back,
          canGoBack: canGoBack,
          children: [
            AccountForm(
              form: OnboardingForm.signIn,
              texts: {
                OnboardingField.server: _server,
                OnboardingField.username: _username,
                OnboardingField.password: _password,
              },
              hiddenServer: hiddenServer,
              onShowServer: showServer,
              action: 'Sign in',
              sending: 'Signing in',
              note: const Fact(
                Icons.info_outline_rounded,
                'Older messages may stay locked on this device. Their keys are '
                'on the devices you used before, and nobody can reset that '
                'for you.',
              ),
              onSend: () => controller.signIn(
                server: _server.text,
                username: _username.text,
                password: _password.text,
              ),
            ),
          ],
        );
    }
  }
}

/// The server ended this device's session; what is stored here is intact.
class SignInAgain extends ConsumerStatefulWidget {
  const SignInAgain({super.key, required this.userId});

  final String userId;

  @override
  ConsumerState<SignInAgain> createState() => _SignInAgainState();
}

class _SignInAgainState extends ConsumerState<SignInAgain> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _signOut() async {
    final boot = ref.read(bootProvider.notifier);
    if (await confirmDeleting(
      context,
      title: 'Sign out fully?',
      action: 'Sign out and delete',
    )) {
      await boot.signOut();
    }
  }

  @override
  Widget build(BuildContext context) => StartPage(
    title: 'Sign in again',
    lead:
        'The server signed this device out. Your messages are still here. '
        'Sign in as ${widget.userId} to carry on.',
    children: [
      AccountForm(
        form: OnboardingForm.signInAgain,
        texts: {OnboardingField.password: _password},
        action: 'Sign in',
        sending: 'Signing in',
        onSend: () => ref
            .read(onboardingProvider.notifier)
            .signInAgain(userId: widget.userId, password: _password.text),
      ),
      TextButton(
        onPressed: ref.watch(onboardingProvider).sending != null
            ? null
            : _signOut,
        child: const Text(
          'Sign out fully and delete my messages here',
          textAlign: TextAlign.center,
        ),
      ),
    ],
  );
}
