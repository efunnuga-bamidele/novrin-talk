import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/boot.dart';
import '../../../core/profile_photo.dart';
import '../../shell.dart';
import '../../theme/emblem.dart';
import '../../theme/glass.dart';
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
            if (ref.watch(photoUploadProvider) case final upload?
                when upload.userId == userId)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: PhotoUploadCard(upload),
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

/// What became of the photo picked at sign-up. The account works without it.
class PhotoUploadCard extends ConsumerWidget {
  const PhotoUploadCard(this.upload, {super.key});

  final PhotoUpload upload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final photo = ref.read(photoUploadProvider.notifier);
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Notice(
            upload.failed
                ? "Your account is ready, but your photo couldn't be sent."
                : 'Sending your photo',
            isError: upload.failed,
          ),
          if (upload.failed)
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: photo.retry,
                  child: const Text('Try again'),
                ),
                TextButton(
                  onPressed: photo.skip,
                  child: const Text('Go on without a photo'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
