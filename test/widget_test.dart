// Documents what an indeterminate indicator does on every frame.
//
// Run with: flutter test
//
// The stock CircularProgressIndicator rebuilds through an AnimatedBuilder and
// creates a new CustomPainter on every frame. The repaint-only prototype is
// built once and only repaints.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spinner_repro/main.dart';

class _Counts {
  int rebuilds = 0;
  int newPainters = 0;
}

const int _frames = 60;

Future<_Counts> _countPerFrameWork(
  WidgetTester tester,
  Widget subject,
  Type subjectType,
) async {
  await tester.pumpWidget(
    MaterialApp(home: Scaffold(body: Center(child: subject))),
  );
  final Finder customPaint = find.descendant(
    of: find.byType(subjectType),
    matching: find.byType(CustomPaint),
  );
  expect(customPaint, findsOneWidget);

  final _Counts counts = _Counts();
  // Only count rebuilds inside the subject, so that unrelated one-off
  // rebuilds elsewhere in the app can't affect the result.
  debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
    bool insideSubject = element.widget.runtimeType == subjectType;
    if (!insideSubject) {
      element.visitAncestorElements((Element ancestor) {
        insideSubject = ancestor.widget.runtimeType == subjectType;
        return !insideSubject;
      });
    }
    if (insideSubject) {
      counts.rebuilds += 1;
    }
  };
  try {
    CustomPainter? previous = tester.widget<CustomPaint>(customPaint).painter;
    for (int i = 0; i < _frames; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
      final CustomPainter? current =
          tester.widget<CustomPaint>(customPaint).painter;
      if (!identical(current, previous)) {
        counts.newPainters += 1;
      }
      previous = current;
    }
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return counts;
}

void main() {
  testWidgets('stock indicator rebuilds and allocates a painter every frame', (
    WidgetTester tester,
  ) async {
    final _Counts counts = await _countPerFrameWork(
      tester,
      const CircularProgressIndicator(),
      CircularProgressIndicator,
    );
    debugPrint(
      'Stock: ${counts.rebuilds} rebuilds and '
      '${counts.newPainters} new painters in $_frames frames',
    );
    expect(counts.newPainters, _frames);
    expect(counts.rebuilds, greaterThanOrEqualTo(_frames));
  });

  testWidgets('repaint-only prototype does neither', (
    WidgetTester tester,
  ) async {
    final _Counts counts = await _countPerFrameWork(
      tester,
      const RepaintOnlyProgressIndicator(),
      RepaintOnlyProgressIndicator,
    );
    debugPrint(
      'Prototype: ${counts.rebuilds} rebuilds and '
      '${counts.newPainters} new painters in $_frames frames',
    );
    expect(counts.newPainters, 0);
    expect(counts.rebuilds, 0);
  });
}
