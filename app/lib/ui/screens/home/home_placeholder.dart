import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/boot.dart';
import '../../shell.dart';
import '../../theme/emblem.dart';
import '../onboarding/parts.dart';

/// Stands in for the chat list.
class HomePlaceholder extends ConsumerWidget {
  const HomePlaceholder({super.key, required this.userId});

  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    return TalkShell(
      chatId: null,
      list: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const TalkEmblem(size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Novrin Talk', style: text.titleLarge),
                      Text(userId, style: text.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Text('Your chats will be here.', style: text.bodyLarge),
            const SizedBox(height: 24),
            OutlinedButton(
              onPressed: () async {
                final boot = ref.read(bootProvider.notifier);
                if (await confirmDeleting(
                  context,
                  title: 'Sign out?',
                  action: 'Sign out and delete',
                )) {
                  await boot.signOut();
                }
              },
              child: const Text('Sign out'),
            ),
          ],
        ),
      ),
    );
  }
}
