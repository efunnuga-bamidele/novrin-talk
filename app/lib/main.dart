import 'package:material_ui/material_ui.dart';

void main() {
  runApp(const TalkApp());
}

class TalkApp extends StatelessWidget {
  const TalkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'Novrin Talk',
      home: Scaffold(body: Center(child: Text('Novrin Talk'))),
    );
  }
}
