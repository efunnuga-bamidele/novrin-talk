import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/ui/theme/talk_theme.dart';

/// [child] under the app theme, without the app around it.
Widget themed(
  Widget child, {
  Brightness brightness = Brightness.dark,
  bool reduceMotion = false,
  double textScale = 1,
}) => MaterialApp(
  theme: talkTheme(TalkStyle.navyTeal, brightness),
  builder: (context, app) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      disableAnimations: reduceMotion,
      textScaler: TextScaler.linear(textScale),
    ),
    child: app!,
  ),
  home: Scaffold(
    backgroundColor: Colors.transparent,
    body: Center(child: child),
  ),
);

/// The pixels a [RepaintBoundary] painted, in logical coordinates.
class Pixels {
  Pixels._(this._data, this._width, this._scale);

  final ByteData _data;
  final int _width;
  final double _scale;

  static Future<Pixels> of(
    WidgetTester tester,
    Finder boundary, {
    double scale = 1,
  }) async {
    final render = tester.renderObject<RenderRepaintBoundary>(boundary);
    return (await tester.runAsync(() async {
      final image = await render.toImage(pixelRatio: scale);
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      final pixels = Pixels._(data!, image.width, scale);
      image.dispose();
      return pixels;
    }))!;
  }

  Color at(double x, double y) {
    final i = ((y * _scale).floor() * _width + (x * _scale).floor()) * 4;
    return Color.fromARGB(
      _data.getUint8(i + 3),
      _data.getUint8(i),
      _data.getUint8(i + 1),
      _data.getUint8(i + 2),
    );
  }

  double alpha(double x, double y) => at(x, y).a;

  List<int> get bytes => _data.buffer.asUint8List();
}
