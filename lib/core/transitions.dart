import 'package:flutter/material.dart';

/// Shared motion for the whole app (T-45): one page transition, one duration,
/// one curve. Everything respects `MediaQuery.disableAnimations`.
const Duration kMotionDuration = Duration(milliseconds: 280);
const Curve kMotionCurve = Curves.easeOutCubic;

/// The duration to use now: zero when the system asks for reduced motion.
Duration motionDuration(BuildContext context, [Duration d = kMotionDuration]) =>
    MediaQuery.maybeDisableAnimationsOf(context) == true ? Duration.zero : d;

/// Fade-through page transition: the new page fades in while it rises a few
/// pixels; the page below fades out slightly. No per-frame layout work, only
/// opacity and a translation on the route's own layer.
class LucidPageTransitionsBuilder extends PageTransitionsBuilder {
  const LucidPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.maybeDisableAnimationsOf(context) == true) return child;
    final enter = CurvedAnimation(parent: animation, curve: kMotionCurve);
    final exit = CurvedAnimation(
      parent: secondaryAnimation,
      curve: kMotionCurve,
    );
    return FadeTransition(
      opacity: Tween<double>(begin: 1, end: 0.0).animate(exit),
      child: FadeTransition(
        opacity: enter,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.03),
            end: Offset.zero,
          ).animate(enter),
          child: child,
        ),
      ),
    );
  }
}

/// Applies the shared page transition on every platform.
PageTransitionsTheme lucidPageTransitionsTheme() => const PageTransitionsTheme(
  builders: {
    TargetPlatform.android: LucidPageTransitionsBuilder(),
    TargetPlatform.iOS: LucidPageTransitionsBuilder(),
    TargetPlatform.windows: LucidPageTransitionsBuilder(),
    TargetPlatform.linux: LucidPageTransitionsBuilder(),
    TargetPlatform.macOS: LucidPageTransitionsBuilder(),
    TargetPlatform.fuchsia: LucidPageTransitionsBuilder(),
  },
);

/// Fades (and lifts slightly) its child in each time [index] changes. Used by
/// the shell for tab switches: one controller for the whole body.
class TabFade extends StatefulWidget {
  const TabFade({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  State<TabFade> createState() => _TabFadeState();
}

class _TabFadeState extends State<TabFade> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1,
  );

  @override
  void didUpdateWidget(TabFade old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) {
      if (MediaQuery.maybeDisableAnimationsOf(context) == true) {
        _c.value = 1;
      } else {
        _c.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(parent: _c, curve: kMotionCurve);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.015),
          end: Offset.zero,
        ).animate(curved),
        child: widget.child,
      ),
    );
  }
}

/// Cross-fades between loading, empty and content states. Give each state a
/// different key.
class LucidSwitcher extends StatelessWidget {
  const LucidSwitcher({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: motionDuration(context, const Duration(milliseconds: 250)),
      switchInCurve: kMotionCurve,
      switchOutCurve: Curves.easeIn,
      child: child,
    );
  }
}

/// Tap feedback: the child shrinks a little while pressed. [onTap] is called
/// as with a GestureDetector.
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapCancel: () => _set(false),
      onTapUp: (_) => _set(false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.92 : 1,
        duration: motionDuration(context, const Duration(milliseconds: 120)),
        curve: kMotionCurve,
        child: widget.child,
      ),
    );
  }
}

/// The one dialog animation of the app: a short fade with a small scale-up.
const AnimationStyle kDialogAnimation = AnimationStyle(
  duration: Duration(milliseconds: 200),
  reverseDuration: Duration(milliseconds: 150),
  curve: Curves.easeOutCubic,
  reverseCurve: Curves.easeIn,
);

/// `showDialog` with the app's shared animation (instant when the system asks
/// for reduced motion).
Future<T?> showLucidDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final reduce = MediaQuery.maybeDisableAnimationsOf(context) == true;
  return showDialog<T>(
    context: context,
    builder: builder,
    barrierDismissible: barrierDismissible,
    animationStyle: reduce ? AnimationStyle.noAnimation : kDialogAnimation,
  );
}

/// `showModalBottomSheet` with the same shared animation.
Future<T?> showLucidSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  ShapeBorder? shape,
  bool isScrollControlled = false,
  bool showDragHandle = false,
  BoxConstraints? constraints,
}) {
  final reduce = MediaQuery.maybeDisableAnimationsOf(context) == true;
  return showModalBottomSheet<T>(
    context: context,
    builder: builder,
    backgroundColor: backgroundColor,
    shape: shape,
    isScrollControlled: isScrollControlled,
    showDragHandle: showDragHandle,
    constraints: constraints,
    sheetAnimationStyle: reduce
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: Duration(milliseconds: 250),
            reverseDuration: Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeIn,
          ),
  );
}
