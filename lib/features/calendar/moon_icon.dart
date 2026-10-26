import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../utils/moon_phase.dart';

/// Moon phase mark for one day (full moon, first or last quarter, new moon).
/// Shows nothing on days without a phase. A null [date] draws a full moon
/// (used in the legend).
class MoonIcon extends StatelessWidget {
  const MoonIcon({super.key, required this.date, this.size = 20});

  final DateTime? date;
  final double size;

  @override
  Widget build(BuildContext context) {
    final event = date == null ? MoonEvent.fullMoon : MoonPhase.getEvent(date!);
    if (event == MoonEvent.none) return const SizedBox.shrink();
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _MoonPainter(event)),
    );
  }
}

class _MoonPainter extends CustomPainter {
  _MoonPainter(this.event);

  final MoonEvent event;

  static const _moon = Color(0xFFE0E0E0);
  static const _crater = Color(0xFFC0C0C0);
  static const _shadow = Color(0xFF1A1A1A);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    final disc = Path()..addOval(Rect.fromCircle(center: center, radius: radius));
    final rightHalf = Rect.fromLTWH(size.width / 2, 0, size.width / 2, size.height);
    final leftHalf = Rect.fromLTWH(0, 0, size.width / 2, size.height);

    // Glow from the lit part only.
    if (event != MoonEvent.newMoon) {
      var lit = disc;
      if (event == MoonEvent.firstQuarter) {
        lit = Path.combine(PathOperation.intersect, disc, Path()..addRect(rightHalf));
      } else if (event == MoonEvent.lastQuarter) {
        lit = Path.combine(PathOperation.intersect, disc, Path()..addRect(leftHalf));
      }
      canvas.drawPath(
        lit,
        Paint()
          ..color = Colors.white.withAlpha(128)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    }

    canvas.save();
    canvas.clipPath(disc);
    canvas.drawRect(Offset.zero & size, Paint()..color = _moon);

    // Fixed seed: the craters look the same on every day.
    final random = math.Random(1337);
    final craters = Paint()..color = _crater;
    for (var i = 0; i < 6; i++) {
      final cx = random.nextDouble() * size.width;
      final cy = random.nextDouble() * size.height;
      canvas.drawCircle(Offset(cx, cy), random.nextDouble() * radius * 0.4, craters);
    }

    final shade = Paint()..color = _shadow;
    switch (event) {
      case MoonEvent.newMoon:
        canvas.drawRect(Offset.zero & size, shade);
        canvas.drawCircle(
          center,
          radius - 0.5,
          Paint()
            ..color = Colors.white.withAlpha(51)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      case MoonEvent.firstQuarter:
        canvas.drawRect(leftHalf, shade);
      case MoonEvent.lastQuarter:
        canvas.drawRect(rightHalf, shade);
      case MoonEvent.fullMoon:
      case MoonEvent.none:
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MoonPainter oldDelegate) =>
      oldDelegate.event != event;
}
