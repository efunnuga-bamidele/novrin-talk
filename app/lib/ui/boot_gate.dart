import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/boot.dart';
import '../core/store.dart';
import 'screens/home/home_placeholder.dart';
import 'screens/onboarding/onboarding.dart';
import 'screens/onboarding/parts.dart';

/// Shows what [bootProvider] says, and closes the store when the app is quit.
class BootGate extends ConsumerStatefulWidget {
  const BootGate({super.key});

  @override
  ConsumerState<BootGate> createState() => _BootGateState();
}

class _BootGateState extends ConsumerState<BootGate> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        // Quitting must not hang on it; the store survives being cut off.
        await ref
            .read(bootProvider.notifier)
            .close()
            .timeout(const Duration(seconds: 3), onTimeout: () {})
            .catchError((Object _) {});
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (ref.watch(bootProvider)) {
    Opening() => const StartPage(
      title: 'Novrin Talk',
      children: [Notice('Opening your messages', isError: false)],
    ),
    Deleting() => const StartPage(
      title: 'Novrin Talk',
      children: [
        Notice('Deleting what is stored on this device', isError: false),
      ],
    ),
    NeedsOnboarding() => Onboarding(
      footer: kDebugMode
          ? TextButton(
              onPressed: () => Navigator.pushNamed(context, '/look'),
              child: const Text('See the look'),
            )
          : null,
    ),
    SignedIn(:final userId) => HomePlaceholder(userId: userId),
    SignedOutByServer(:final userId) => SignInAgain(userId: userId),
    final Blocked blocked => _BlockedPage(blocked),
  };
}

class _BlockedPage extends ConsumerWidget {
  const _BlockedPage(this.blocked);

  final Blocked blocked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final boot = ref.read(bootProvider.notifier);
    return StartPage(
      title: "Novrin Talk can't start",
      children: [
        Notice(blocked.message),
        // This problem's own message says what was deleted.
        if (blocked.problem is! StoreNotDeleted) ...[
          const SizedBox(height: 10),
          Fact(
            Icons.inventory_2_outlined,
            blocked.mayHaveDeleted
                ? 'The messages on this device may already be deleted.'
                : 'Nothing on this device was deleted.',
          ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: boot.tryAgain,
          child: Text(
            blocked.problem is StoreNotDeleted
                ? 'Finish deleting'
                : 'Try again',
          ),
        ),
        if (blocked.canStartAfresh) ...[
          const SizedBox(height: 22),
          Text(
            'If this keeps happening, you can start afresh and sign in again. '
            'That deletes the messages on this device.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          TextButton(
            onPressed: () async {
              if (await confirmDeleting(
                context,
                title: 'Start afresh on this device?',
                action: 'Delete and start afresh',
              )) {
                await boot.startAfresh();
              }
            },
            child: const Text('Start afresh', textAlign: TextAlign.center),
          ),
        ],
      ],
    );
  }
}
