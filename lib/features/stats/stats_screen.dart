import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/data/v2/entry_repository.dart';

/// Live statistics, computed by SQL aggregates in the repository.
final statsProvider = StreamProvider.autoDispose<StatsData>(
  (ref) => ref.watch(entryRepositoryV2Provider).watchStats(),
);

const _weekdays = {
  DateTime.monday: 'poniedziałek',
  DateTime.tuesday: 'wtorek',
  DateTime.wednesday: 'środa',
  DateTime.thursday: 'czwartek',
  DateTime.friday: 'piątek',
  DateTime.saturday: 'sobota',
  DateTime.sunday: 'niedziela',
};

const _monthLetters = [
  'sty', 'lut', 'mar', 'kwi', 'maj', 'cze',
  'lip', 'sie', 'wrz', 'paź', 'lis', 'gru',
];

/// "Statystyki": numbers about the journal, no streaks.
class StatsScreen extends ConsumerWidget {
  const StatsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(statsProvider);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text('Statystyki', style: GoogleFonts.outfit()),
      ),
      body: stats.when(
        data: (s) => StatsView(stats: s),
        loading: () => const Center(
          child: CircularProgressIndicator(color: kAccentPurple),
        ),
        error: (_, _) => const Center(
          child: Text(
            'Nie udało się policzyć statystyk',
            style: TextStyle(color: Colors.white54),
          ),
        ),
      ),
    );
  }
}

/// The body of the screen; separate so tests can feed it plain data.
class StatsView extends StatelessWidget {
  const StatsView({super.key, required this.stats});

  final StatsData stats;

  @override
  Widget build(BuildContext context) {
    final s = stats;
    if (s.total == 0) {
      return const Center(
        child: Text(
          'Brak wpisów do podsumowania',
          style: TextStyle(color: Colors.white54),
        ),
      );
    }
    final textShare = (s.withText * 100 / s.total).round();
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 48),
      children: [
        _section('WPISY'),
        _row('Wszystkie', '${s.total}'),
        _row('W tym miesiącu', '${s.thisMonth}'),
        _row('W tym roku', '${s.thisYear}'),
        _section('NAGRANIA'),
        _row('Łączny czas', _fmt(s.totalDuration)),
        _row('Średnia długość', _fmt(s.averageDuration)),
        _section('SŁOWA'),
        _row('Łącznie', '${s.totalWords}'),
        _row('Średnio na wpis', '${s.averageWords}'),
        _section('OSTATNIE 12 MIESIĘCY'),
        _card(
          SizedBox(
            height: 140,
            child: CustomPaint(
              size: Size.infinite,
              painter: MonthBarsPainter(s.perMonth),
            ),
          ),
        ),
        _section('KATEGORIE'),
        if (s.topCategories.isEmpty)
          const Text('Brak kategorii', style: TextStyle(color: Colors.white54))
        else
          for (final c in s.topCategories)
            _row(c.name, '${c.count}', color: _colorOf(c.colorHex)),
        _section('TEKST'),
        _row('Wpisy z tekstem', '${s.withText} ($textShare%)'),
        _row('Wpisy bez tekstu', '${s.withoutText} (${100 - textShare}%)'),
        _section('NAJAKTYWNIEJSZY DZIEŃ'),
        _row('Dzień tygodnia', _weekdays[s.busiestWeekday] ?? '-'),
      ],
    );
  }

  static String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final sec = d.inSeconds % 60;
    if (h > 0) return '$h h $m min';
    if (m > 0) return '$m min $sec s';
    return '$sec s';
  }

  static Color _colorOf(String hex) {
    try {
      return Color(int.parse(hex.replaceFirst('#', '0xFF')));
    } catch (_) {
      return kAccentPurple;
    }
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 24, 0, 8),
    child: Text(
      title,
      style: GoogleFonts.outfit(
        fontWeight: FontWeight.bold,
        letterSpacing: 2,
        fontSize: 12,
        color: Colors.white54,
      ),
    ),
  );

  Widget _card(Widget child) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
    ),
    child: child,
  );

  Widget _row(String label, String value, {Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        if (color != null) ...[
          Container(
            width: 6,
            height: 18,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Text(label, style: const TextStyle(color: Colors.white70)),
        ),
        Text(
          value,
          style: GoogleFonts.outfit(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    ),
  );
}

/// Twelve bars (oldest left) with the count above and a short month name below.
class MonthBarsPainter extends CustomPainter {
  MonthBarsPainter(this.months);

  final List<MonthCount> months;

  @override
  void paint(Canvas canvas, Size size) {
    if (months.isEmpty) return;
    const labelH = 16.0;
    const topH = 14.0;
    final maxCount = months.fold<int>(0, (a, m) => m.count > a ? m.count : a);
    final slot = size.width / months.length;
    final barArea = size.height - labelH - topH;
    final paint = Paint()..color = kAccentPurple;
    for (var i = 0; i < months.length; i++) {
      final m = months[i];
      final h = maxCount == 0 ? 0.0 : barArea * m.count / maxCount;
      final x = i * slot + slot * 0.2;
      final bottom = size.height - labelH;
      if (m.count > 0) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, bottom - h, slot * 0.6, h),
            const Radius.circular(3),
          ),
          paint,
        );
        _text(canvas, '${m.count}', Offset(i * slot + slot / 2, bottom - h - 12),
            Colors.white70);
      }
      _text(canvas, _monthLetters[m.month.month - 1],
          Offset(i * slot + slot / 2, bottom + 2), Colors.white38);
    }
  }

  void _text(Canvas canvas, String text, Offset centerTop, Color color) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: 10)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(centerTop.dx - tp.width / 2, centerTop.dy));
  }

  @override
  bool shouldRepaint(MonthBarsPainter old) => old.months != months;
}
