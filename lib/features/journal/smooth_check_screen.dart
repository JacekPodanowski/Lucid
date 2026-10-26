import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/material.dart';
import 'package:lucid/core/theme.dart';

/// Debug-only screen (route `/smooth`, not in release builds) for checking
/// that a long list scrolls smoothly.
///
/// 500 fake cards, one shared state (the index of the card that is "playing").
/// Cards hold no controllers, no animations and no audio; each waveform is a
/// `CustomPaint` from 100 random peaks inside a `RepaintBoundary`.
class SmoothCheckScreen extends StatefulWidget {
  const SmoothCheckScreen({super.key});

  static const int itemCount = 500;
  static const int peakCount = 100;

  @override
  State<SmoothCheckScreen> createState() => _SmoothCheckScreenState();
}

class _SmoothCheckScreenState extends State<SmoothCheckScreen> {
  late final List<_FakeEntry> _entries = _makeEntries();
  int? _playingIndex;

  static List<_FakeEntry> _makeEntries() {
    final random = math.Random(42);
    final start = DateTime(2026, 10, 16, 6, 0);
    return List<_FakeEntry>.generate(SmoothCheckScreen.itemCount, (i) {
      final time = start.subtract(Duration(minutes: i * 37));
      return _FakeEntry(
        title: 'Sen testowy ${i + 1}',
        time: '${_two(time.hour)}:${_two(time.minute)}',
        peaks: List<int>.generate(
          SmoothCheckScreen.peakCount,
          (_) => random.nextInt(256),
        ),
      );
    });
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  void _togglePlay(int index) {
    setState(() {
      _playingIndex = _playingIndex == index ? null : index;
    });
  }

  void _throwOnPurpose() {
    // Used to check that errors from UI callbacks reach lucid.log.
    throw StateError('Celowy błąd testowy (test logu)');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: AppTheme.background,
        title: const Text('Test płynności'),
        actions: [
          IconButton(
            tooltip: 'Wywołaj błąd',
            icon: const Icon(Icons.bug_report_outlined),
            onPressed: _throwOnPurpose,
          ),
        ],
      ),
      body: ListView.builder(
        itemCount: _entries.length,
        itemBuilder: (context, index) {
          return _SmoothCard(
            entry: _entries[index],
            isPlaying: _playingIndex == index,
            onPlay: () => _togglePlay(index),
          );
        },
      ),
    );
  }
}

class _FakeEntry {
  const _FakeEntry({
    required this.title,
    required this.time,
    required this.peaks,
  });

  final String title;
  final String time;
  final List<int> peaks;
}

class _SmoothCard extends StatelessWidget {
  const _SmoothCard({
    required this.entry,
    required this.isPlaying,
    required this.onPlay,
  });

  final _FakeEntry entry;
  final bool isPlaying;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppTheme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    entry.time,
                    style: const TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 32,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: _WaveformPainter(
                          peaks: entry.peaks,
                          color: isPlaying
                              ? const Color(0xFF8E2DE2)
                              : Colors.white24,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            GestureDetector(
              onTap: onPlay,
              child: Container(
                width: 44,
                height: 44,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: AppTheme.primaryGradient,
                ),
                child: Icon(
                  isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({required this.peaks, required this.color});

  final List<int> peaks;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty || size.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final step = size.width / peaks.length;
    final mid = size.height / 2;
    final points = <Offset>[];
    for (var i = 0; i < peaks.length; i++) {
      final h = (peaks[i] / 255) * size.height;
      final x = i * step + step / 2;
      points.add(Offset(x, mid - h / 2));
      points.add(Offset(x, mid + h / 2));
    }
    canvas.drawPoints(PointMode.lines, points, paint);
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) {
    return oldDelegate.peaks != peaks || oldDelegate.color != color;
  }
}
