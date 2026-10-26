import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// The one place that decides when the soft keyboard is open or closed.
///
/// - [KeyboardDismisser] (wrapped once in `MaterialApp.builder`): a tap on a
///   non-text area, a drag of any scrollable and coming back to the app close
///   the keyboard.
/// - [KeyboardNavigatorObserver] (in `MaterialApp.navigatorObservers`): every
///   route push/pop (screens, dialogs, sheets) closes it.
/// - [KeyboardBackHandler] (attached once before `runApp`): the first Android
///   back press closes an open keyboard before a screen is popped.
/// - [showKeyboardFor] is the only way to open it on purpose. `autofocus: true`
///   is allowed only where the user's own tap opened the field (the title
///   dialogs and the search field); nothing else may open the keyboard.

/// Closes the keyboard (drops the current text focus). Safe to call anywhere.
void closeKeyboard() => FocusManager.instance.primaryFocus?.unfocus();

/// Opens the keyboard for [node]: the only intended way to do so. Call it from
/// a user's tap, never from `initState` or a timer.
void showKeyboardFor(FocusNode node) {
  SchedulerBinding.instance.addPostFrameCallback((_) {
    if (node.context != null) node.requestFocus();
  });
}

/// True while a text field has the focus.
bool isEditingText() {
  final focus = FocusManager.instance.primaryFocus;
  final context = focus?.context;
  if (context == null) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Wrap the whole app once (`MaterialApp.builder`).
class KeyboardDismisser extends StatefulWidget {
  const KeyboardDismisser({super.key, required this.child});

  final Widget child;

  @override
  State<KeyboardDismisser> createState() => _KeyboardDismisserState();
}

class _KeyboardDismisserState extends State<KeyboardDismisser>
    with WidgetsBindingObserver {
  bool _editedBeforePause = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      // Only the first of inactive/paused knows the real answer.
      if (state == AppLifecycleState.inactive) {
        _editedBeforePause = isEditingText();
      }
    } else if (state == AppLifecycleState.resumed) {
      // Coming back never opens the keyboard; it closes a stray one unless the
      // user was typing when the app left.
      if (!_editedBeforePause) closeKeyboard();
      _editedBeforePause = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollStartNotification>(
      onNotification: (n) {
        // A finger drag on any scrollable closes the keyboard, except the
        // scrolling of the text field itself.
        if (n.dragDetails != null &&
            n.context?.findAncestorWidgetOfExactType<EditableText>() == null) {
          closeKeyboard();
        }
        return false;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        // Text fields and buttons win the tap themselves; this only fires on
        // the rest of the screen.
        onTap: closeKeyboard,
        child: widget.child,
      ),
    );
  }
}

/// Closes the keyboard on every route change, so it never survives a screen.
class KeyboardNavigatorObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      closeKeyboard();

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      closeKeyboard();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      closeKeyboard();

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      closeKeyboard();
}

/// First back press closes an open keyboard, the second pops the screen.
/// Attach it before `runApp` (and before `WidgetsApp` registers its own
/// observer), because the first observer that returns true wins.
class KeyboardBackHandler with WidgetsBindingObserver {
  KeyboardBackHandler._();

  static KeyboardBackHandler? _instance;

  /// Registers the handler once. Returns it so tests can [detach] it.
  static KeyboardBackHandler attach() {
    final existing = _instance;
    if (existing != null) return existing;
    final handler = KeyboardBackHandler._();
    WidgetsBinding.instance.addObserver(handler);
    return _instance = handler;
  }

  void detach() {
    WidgetsBinding.instance.removeObserver(this);
    if (identical(_instance, this)) _instance = null;
  }

  @override
  Future<bool> didPopRoute() async {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final open = views.any((ui.FlutterView v) => v.viewInsets.bottom > 0);
    if (open && isEditingText()) {
      closeKeyboard();
      return true;
    }
    return false;
  }
}
