import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/profile_photo.dart';
import '../../theme/tokens.dart';
import 'onboarding_controller.dart';
import 'parts.dart';

/// Picks the optional profile photo, and says who will see it.
class PhotoField extends ConsumerStatefulWidget {
  const PhotoField({super.key, required this.photo, required this.onChanged});

  final Uint8List? photo;
  final ValueChanged<Uint8List?> onChanged;

  @override
  ConsumerState<PhotoField> createState() => _PhotoFieldState();
}

class _PhotoFieldState extends ConsumerState<PhotoField> {
  var _picking = false;
  var _failed = false;

  Future<void> _pick() async {
    setState(() {
      _picking = true;
      _failed = false;
    });
    Uint8List? photo;
    var failed = false;
    try {
      photo = await ref.read(photoPickerProvider).pick();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _picking = false;
      _failed = failed;
    });
    if (photo != null) widget.onChanged(photo);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    final photo = widget.photo;
    final idle = !_picking && ref.watch(onboardingProvider).sending == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            ClipOval(
              child: SizedBox.square(
                dimension: 72,
                child: photo == null
                    ? ColoredBox(
                        color: t.accentText.withValues(alpha: 0.14),
                        child: Icon(
                          Icons.person_outline_rounded,
                          size: 36,
                          color: t.accentText,
                        ),
                      )
                    : Image.memory(
                        photo,
                        fit: BoxFit.cover,
                        semanticLabel: 'Your photo',
                      ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: idle ? _pick : null,
                    child: Text(
                      photo == null
                          ? 'Add a photo (optional)'
                          : 'Choose another photo',
                    ),
                  ),
                  if (photo != null)
                    TextButton(
                      onPressed: idle ? () => widget.onChanged(null) : null,
                      child: const Text('Remove photo'),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (_failed)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Notice(
              "That picture can't be used. Choose another one, or join "
              'without.',
            ),
          ),
        const Fact(
          Icons.visibility_outlined,
          'The server, and the people on it, can see your photo.',
        ),
      ],
    );
  }
}
