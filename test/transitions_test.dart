import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/transitions.dart';

Widget _app({bool reduced = false}) => MaterialApp(
  theme: ThemeData(pageTransitionsTheme: lucidPageTransitionsTheme()),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: child!,
  ),
  home: Builder(
    builder: (context) => Scaffold(
      body: TextButton(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('second')),
          ),
        ),
        child: const Text('go'),
      ),
    ),
  ),
);

void main() {
  testWidgets('page transition runs and settles', (tester) async {
    await tester.pumpWidget(_app());
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // Mid-transition the new page is partly transparent.
    expect(find.text('second'), findsOneWidget);
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
  });

  testWidgets('reduced motion shows the page at once', (tester) async {
    await tester.pumpWidget(_app(reduced: true));
    await tester.tap(find.text('go'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('second'), findsOneWidget);
  });

  testWidgets('TabFade fades in on index change, instantly when reduced', (
    tester,
  ) async {
    Widget build(int i, bool reduced) => MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: TabFade(index: i, child: Text('tab$i')),
    );
    double opacity() => tester
        .widget<FadeTransition>(find.byType(FadeTransition).last)
        .opacity
        .value;

    await tester.pumpWidget(build(0, false));
    await tester.pumpWidget(build(1, false));
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(), lessThan(1));
    await tester.pumpAndSettle();
    expect(opacity(), 1);

    await tester.pumpWidget(build(0, true));
    expect(opacity(), 1);
  });

  testWidgets('PressScale shrinks while pressed and taps through', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: PressScale(
            onTap: () => taps++,
            child: const SizedBox(width: 50, height: 50),
          ),
        ),
      ),
    );
    final g = await tester.startGesture(tester.getCenter(find.byType(PressScale)));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 0.92);
    await g.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
  });
}
