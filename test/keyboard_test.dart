import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/keyboard.dart';

Widget _app({Widget? home, List<NavigatorObserver>? observers}) {
  return MaterialApp(
    builder: (context, child) => KeyboardDismisser(child: child!),
    navigatorObservers: observers ?? [KeyboardNavigatorObserver()],
    home: home,
  );
}

class _FieldPage extends StatelessWidget {
  const _FieldPage({required this.node});

  final FocusNode node;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          TextField(focusNode: node, key: const Key('field')),
          const Expanded(
            child: ColoredBox(key: Key('empty'), color: Colors.transparent),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('druga')),
              ),
            ),
            child: const Text('dalej'),
          ),
        ],
      ),
    );
  }
}

void main() {
  testWidgets('tap outside a text field closes the keyboard', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));

    await tester.tap(find.byKey(const Key('field')));
    await tester.pump();
    expect(node.hasFocus, isTrue);

    await tester.tap(find.byKey(const Key('empty')), warnIfMissed: false);
    await tester.pump();
    expect(node.hasFocus, isFalse);
  });

  testWidgets('tapping inside the text field keeps it open', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));

    await tester.tap(find.byKey(const Key('field')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('field')));
    await tester.pump();
    expect(node.hasFocus, isTrue);
  });

  testWidgets('dragging a list closes the keyboard', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      _app(
        home: Scaffold(
          body: Column(
            children: [
              TextField(focusNode: node),
              Expanded(
                child: ListView(
                  children: [
                    for (var i = 0; i < 40; i++)
                      SizedBox(height: 60, child: Text('wiersz $i')),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    node.requestFocus();
    await tester.pump();
    expect(node.hasFocus, isTrue);

    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pump();
    expect(node.hasFocus, isFalse);
  });

  testWidgets('a route change closes the keyboard', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));

    node.requestFocus();
    await tester.pump();
    expect(node.hasFocus, isTrue);

    // Push by code: the tap on the button would unfocus by itself, so the
    // observer is what is proven here.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('b'))),
    );
    await tester.pumpAndSettle();
    expect(node.hasFocus, isFalse);
  });

  testWidgets('a dialog closing leaves no keyboard behind', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));
    final context = tester.element(find.byType(Scaffold));

    showDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
    );
    await tester.pumpAndSettle();
    expect(isEditingText(), isTrue);

    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(isEditingText(), isFalse);
  });

  testWidgets('first back closes the keyboard, second back pops the screen', (
    tester,
  ) async {
    final handler = KeyboardBackHandler.attach();
    addTearDown(handler.detach);
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));

    await tester.tap(find.text('dalej'));
    await tester.pumpAndSettle();
    expect(find.text('druga'), findsOneWidget);

    // Open keyboard on the first (covered) page's node is not possible, so
    // use a global focus node on a field of the top page via a new push.
    final top = FocusNode();
    addTearDown(top.dispose);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(body: TextField(focusNode: top)),
      ),
    );
    await tester.pumpAndSettle();
    top.requestFocus();
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(top.hasFocus, isTrue);

    await tester.binding.handlePopRoute(); // closes the keyboard only
    await tester.pumpAndSettle();
    expect(top.hasFocus, isFalse);
    expect(find.byType(TextField), findsOneWidget); // still on that screen

    await tester.binding.handlePopRoute(); // now the screen pops
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('druga'), findsOneWidget);
  });

  testWidgets('resuming the app does not open the keyboard', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(node.hasFocus, isFalse);
  });

  testWidgets('resuming closes a stray keyboard unless the user was typing', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));

    // Typing when the app left: the keyboard stays.
    node.requestFocus();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(node.hasFocus, isTrue);

    // Not typing when it left, a field grabbed focus meanwhile: closed.
    node.unfocus();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    node.requestFocus();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(node.hasFocus, isFalse);
  });

  testWidgets('showKeyboardFor focuses the node after the frame', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(_app(home: _FieldPage(node: node)));
    expect(node.hasFocus, isFalse);

    showKeyboardFor(node);
    await tester.pump();
    expect(node.hasFocus, isTrue);
  });
}
