import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:novrin_talk/config.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/talk_app.dart';

void main() {
  testWidgets('the app shows its name', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(await talkApp());
    await tester.pump();

    expect(find.text('Novrin Talk'), findsOneWidget);
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
      'Novrin Talk',
    );
  });

  test('the server defaults to the placeholder name', () {
    expect(kDefaultServer, 'talk.example.org');
  });
}
