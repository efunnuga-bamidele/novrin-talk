import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import 'onboarding_controller.dart';
import 'parts.dart';

/// The fields of one [OnboardingForm] with the button that sends them.
///
/// What is typed is in [texts], which the caller owns, so that it outlives the
/// form.
class AccountForm extends ConsumerStatefulWidget {
  const AccountForm({
    super.key,
    required this.form,
    required this.texts,
    required this.action,
    required this.sending,
    required this.onSend,
    this.note,
    this.hiddenServer,
    this.onShowServer,
  });

  final OnboardingForm form;

  /// In the order they are shown.
  final Map<OnboardingField, TextEditingController> texts;

  /// On the button.
  final String action;

  /// Shown while the server is being asked.
  final String sending;
  final Future<bool> Function() onSend;

  /// Between the fields and the button.
  final Widget? note;

  /// The server used while its field is hidden.
  final String? hiddenServer;
  final VoidCallback? onShowServer;

  @override
  ConsumerState<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends ConsumerState<AccountForm> {
  final _focus = {for (final f in OnboardingField.values) f: FocusNode()};
  var _showPassword = false;

  List<OnboardingField> get _shown => [
    for (final field in widget.texts.keys)
      if (field != OnboardingField.server || widget.hiddenServer == null) field,
  ];

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  Future<void> _send() async {
    setState(() => _showPassword = false);
    // Offers to keep the password only once the server took it.
    if (await widget.onSend()) TextInput.finishAutofillContext();
  }

  /// Enter goes on to what is still empty, and sends the form when nothing is.
  void _enter(OnboardingField from) {
    final shown = _shown;
    final empty = shown
        .skip(shown.indexOf(from) + 1)
        .where((field) => widget.texts[field]!.text.isEmpty)
        .firstOrNull;
    empty == null ? _send() : _focus[empty]!.requestFocus();
  }

  void _onProblem(FormProblem? problem) {
    if (problem == null || problem.form != widget.form) return;
    final field = problem.field;
    if (field == null) return;
    if (field == OnboardingField.server) widget.onShowServer?.call();
    announce(context, problem.message);
    // The field may only appear with the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus[field]!.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      onboardingProvider.select((s) => s.problem),
      (_, problem) => _onProblem(problem),
    );
    final state = ref.watch(onboardingProvider);
    final busy = state.sending != null;
    final problem = state.problem?.form == widget.form ? state.problem : null;
    final shown = _shown;
    return AutofillGroup(
      onDisposeAction: AutofillContextAction.cancel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.hiddenServer case final server?)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Server: $server',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  TextButton(
                    onPressed: busy ? null : widget.onShowServer,
                    child: const Text('Use another server'),
                  ),
                ],
              ),
            ),
          for (final field in shown)
            Padding(
              key: ValueKey(field),
              padding: const EdgeInsets.only(bottom: 14),
              child: _field(
                field,
                busy: busy,
                last: field == shown.last,
                error: problem?.field == field ? problem!.message : null,
              ),
            ),
          if (problem?.existingUsername case final name?)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: OutlinedButton(
                onPressed: busy
                    ? null
                    : () {
                        widget.texts[OnboardingField.username]!.text = name;
                        _send();
                      },
                child: Text('Go on as $name', textAlign: TextAlign.center),
              ),
            ),
          ?widget.note,
          if (problem != null && problem.field == null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Notice(_words(context, problem)),
            ),
          if (busy)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Notice(widget.sending, isError: false),
            ),
          const SizedBox(height: 26),
          Center(
            child: OrbButton(
              label: widget.action,
              size: 92,
              onPressed: busy ? null : _send,
              child: Text(widget.action),
            ),
          ),
          const SizedBox(height: 18),
        ],
      ),
    );
  }

  static String _words(BuildContext context, FormProblem problem) {
    final after = problem.tryAfter;
    if (after == null) return problem.message;
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(after),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return '${problem.message} You can try again after $time.';
  }

  Widget _field(
    OnboardingField field, {
    required bool busy,
    required bool last,
    required String? error,
  }) {
    final creating = widget.form == OnboardingForm.create;
    final secret = field == OnboardingField.password;
    final isName = field == OnboardingField.displayName;
    final (label, icon, keyboard, hints) = switch (field) {
      OnboardingField.server => (
        'Server address',
        Icons.dns_outlined,
        TextInputType.url,
        const [AutofillHints.url],
      ),
      // No hint: nothing the system could fill in is ever right here.
      OnboardingField.inviteCode => (
        'Invite code',
        Icons.confirmation_number_outlined,
        TextInputType.text,
        null,
      ),
      OnboardingField.username => (
        'Username',
        Icons.alternate_email_rounded,
        TextInputType.text,
        [creating ? AutofillHints.newUsername : AutofillHints.username],
      ),
      OnboardingField.displayName => (
        'Display name',
        Icons.person_outline_rounded,
        TextInputType.name,
        const [AutofillHints.name],
      ),
      OnboardingField.password => (
        'Password',
        Icons.key_outlined,
        TextInputType.visiblePassword,
        [creating ? AutofillHints.newPassword : AutofillHints.password],
      ),
    };
    final private = secret || field == OnboardingField.inviteCode;
    // No restorationId, so the system never keeps what is typed.
    return TextField(
      controller: widget.texts[field],
      focusNode: _focus[field],
      readOnly: busy,
      obscureText: secret && !_showPassword,
      keyboardType: keyboard,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      textCapitalization: isName
          ? TextCapitalization.words
          : TextCapitalization.none,
      autocorrect: false,
      enableSuggestions: isName,
      enableIMEPersonalizedLearning: !private,
      autofillHints: hints,
      inputFormatters: [
        if (creating && field == OnboardingField.username)
          TextInputFormatter.withFunction(
            (_, value) => value.copyWith(text: value.text.toLowerCase()),
          ),
      ],
      style: Theme.of(context).textTheme.bodyLarge,
      decoration: InputDecoration(
        labelText: label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        // Drawn at three quarters of its size.
        floatingLabelStyle: Theme.of(context).textTheme.bodySmall!
            .copyWith(fontSize: 16),
        prefixIcon: Icon(icon, color: context.talk.accentText),
        helperText: secret && creating
            ? 'At least ${OnboardingController.minPassword} characters.'
            : null,
        helperStyle: Theme.of(context).textTheme.bodySmall,
        helperMaxLines: 4,
        errorText: error,
        errorMaxLines: 12,
        suffixIcon: secret
            ? IconButton(
                tooltip: _showPassword ? 'Hide password' : 'Show password',
                onPressed: () => setState(() => _showPassword = !_showPassword),
                icon: Icon(
                  _showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              )
            : null,
      ),
      onChanged: (_) => ref.read(onboardingProvider.notifier).edited(field),
      onEditingComplete: () => _enter(field),
    );
  }
}
