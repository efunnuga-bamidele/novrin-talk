import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/ui/debug/look_gallery.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/talk_app.dart';

void main() {
  testWidgets('in-app reduce motion stops theme fades, routes and ripples', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'look.reduceMotion': true});
    await tester.pumpWidget(await talkApp());
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeAnimationDuration, Duration.zero);
    final theme = Theme.of(tester.element(find.text('Novrin Talk')));
    expect(theme.splashFactory, NoSplash.splashFactory);

    await tester.tap(find.text('See the look'));
    await tester.pump();
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.byType(LookGallery)))!;
    expect(route.animation!.isCompleted, isTrue);
  });
}
