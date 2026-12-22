import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:novrin_talk/config.dart';
import 'package:novrin_talk/main.dart';

void main() {
  testWidgets('the app shows its name', (tester) async {
    await tester.pumpWidget(const TalkApp());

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
