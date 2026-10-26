import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/calendar/moon_icon.dart';
import 'package:lucid/features/calendar/year_view.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/core/theme.dart';

export 'package:lucid/features/calendar/year_view.dart'
    show kMonthGap, kMonthHeaderHeight, kYearHeaderKey, kYearGridKey;
import 'package:lucid/core/transitions.dart';

const kMonthHeaderKey = ValueKey('month-header');
const kMonthGridKey = ValueKey('month-grid');

/// One entry on a calendar day: its category colour and recording length.
typedef DayMark = ({Color color, int durationMs});

/// Live marks per day of one month (keyed by local midnight), oldest first.
final monthMarksProvider =
    StreamProvider.family<Map<DateTime, List<DayMark>>, DateTime>(
      (ref, month) => ref
          .watch(entryRepositoryV2Provider)
          .watchDayMarks(month)
          .map(
            (days) => {
              for (final e in days.entries)
                e.key: [
                  for (final m in e.value)
                    (color: _colorOfHex(m.hex), durationMs: m.durationMs),
                ],
            },
          ),
    );

/// The look of one day cell in the original heatmap: the category colours of
/// its entries top to bottom (each band as tall as its recording, at least
/// 10 %), darker for a short day and full brightness for the longest day of
/// the month, and a glow in those colours on the longest days (over 85 %).
({Color? color, Gradient? gradient, List<BoxShadow>? glow}) dayCellLook(
  List<DayMark> marks,
  int busiestMs,
) {
  if (marks.isEmpty) {
    return (color: AppTheme.surface, gradient: null, glow: null);
  }
  final dayMs = marks.fold<int>(0, (s, m) => s + m.durationMs);
  final ratio = busiestMs <= 0 ? 0.0 : (dayMs / busiestMs).clamp(0.0, 1.0);
  final intensity = 0.70 + ratio * 0.3;
  final colors = [
    for (final m in marks)
      () {
        final hsl = HSLColor.fromColor(m.color);
        return hsl
            .withLightness((hsl.lightness * intensity).clamp(0.0, 1.0))
            .toColor();
      }(),
  ];

  Color? color;
  Gradient? gradient;
  if (colors.length == 1) {
    color = colors.first;
  } else {
    final n = colors.length;
    List<double> stops;
    if (dayMs == 0 || n * 0.1 >= 1.0) {
      stops = [for (var i = 0; i < n; i++) (i + 1) / n];
    } else {
      const minStop = 0.1;
      final remaining = 1.0 - n * minStop;
      var sum = 0.0;
      stops = [
        for (final m in marks)
          sum += minStop + m.durationMs / dayMs * remaining,
      ];
      stops[n - 1] = 1.0;
    }
    gradient = LinearGradient(
      colors: colors,
      stops: stops,
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
    );
  }

  List<BoxShadow>? glow;
  if (ratio > 0.85) {
    final g = (ratio - 0.85) / 0.15;
    final blur = 6.0 + g * 6.0;
    final spread = g * 1.5;
    final opacity = 0.3 + g * 0.25;
    if (colors.length > 1) {
      glow = [
        for (var i = 0; i < colors.length; i++)
          BoxShadow(
            color: colors[i].withValues(
              alpha: (opacity / colors.length * 1.5).clamp(0.0, 1.0),
            ),
            blurRadius: blur,
            spreadRadius: spread,
            offset: Offset(0, (i / (colors.length - 1) - 0.5) * blur * 0.5),
          ),
      ];
    } else {
      glow = [
        BoxShadow(
          color: colors.first.withValues(alpha: opacity),
          blurRadius: blur,
          spreadRadius: spread,
        ),
      ];
    }
  }
  return (color: color, gradient: gradient, glow: glow);
}

/// Monthly calendar: each day with entries shows its category colours and is
/// brighter the longer it was recorded (see [dayCellLook]); moon phases in the
/// corner. The grid fills the screen. Tap a coloured day to see its entries.
class CalendarScreen extends ConsumerStatefulWidget {
  const CalendarScreen({super.key});

  @override
  ConsumerState<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends ConsumerState<CalendarScreen>
    with SingleTickerProviderStateMixin {
  /// 0 = month view, 1 = year view. The only controller of the transition.
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  late final Animation<double> _t = CurvedAnimation(
    parent: _ctl,
    curve: Curves.easeInOutCubic,
  );
  late int _year = DateTime.now().year;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _openYear() {
    setState(() => _year = _month.year);
    _ctl.forward();
  }

  void _openMonth(int month) {
    setState(() {
      _month = DateTime(_year, month);
      _selected = null;
    });
    _ctl.reverse();
  }

  late DateTime _month = _firstOf(DateTime.now());
  DateTime? _selected;

  static DateTime _firstOf(DateTime d) => DateTime(d.year, d.month);

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  void _changeMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
      _selected = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final marks =
        ref.watch(monthMarksProvider(_month)).valueOrNull ??
        const <DateTime, List<DayMark>>{};

    // The month fills the whole body (the shell's bottom bar already sits
    // below it and the SafeArea above covers the status bar). The same gap
    // [kMonthGap] lies above the header, between header and grid, and below
    // the grid, so the layout is balanced top and bottom.
    Widget monthViewFor(Size size) => SizedBox(
      height: size.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: kMonthGap),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            KeyedSubtree(
              key: kMonthHeaderKey,
              child: SizedBox(
                height: kMonthHeaderHeight,
                child: _buildHeader(),
              ),
            ),
            const SizedBox(height: kMonthGap),
            _buildWeekdays(),
            const SizedBox(height: 4),
            Expanded(
              child: KeyedSubtree(key: kMonthGridKey, child: _buildGrid(marks)),
            ),
          ],
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, c) {
        final size = Size(
          c.maxWidth,
          c.maxHeight.isFinite
              ? c.maxHeight
              : MediaQuery.sizeOf(context).height,
        );
        return AnimatedBuilder(
          animation: _t,
          builder: (context, _) {
            final t = _t.value;
            final yearVisible = t > 0;
            final monthVisible = t < 1;
            return Stack(
              children: [
                if (yearVisible)
                  Positioned.fill(
                    child: IgnorePointer(
                      ignoring: t < 1,
                      child: YearView(
                        year: _year,
                        currentMonth: _month,
                        progress: _t,
                        onYearChanged: (y) => setState(() => _year = y),
                        onMonthTap: _openMonth,
                        onBack: () => _openMonth(_month.month),
                      ),
                    ),
                  ),
                if (monthVisible)
                  IgnorePointer(
                    ignoring: t > 0,
                    child: _shrinkIntoTile(size, t, monthViewFor(size)),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  /// The month view moves and scales into the tile of its month while fading.
  Widget _shrinkIntoTile(Size size, double t, Widget child) {
    if (t == 0) return child;
    final tile = yearTileRect(size, _month.month);
    final scale = 1 + (tile.width / size.width - 1) * t;
    final toCenter = tile.center - size.center(Offset.zero);
    // The grid is cached as one layer while it moves, scales and fades.
    return Opacity(
      opacity: (1 - t * 1.4).clamp(0.0, 1.0),
      child: Transform.translate(
        offset: toCenter * t,
        child: Transform.scale(
          scale: scale,
          child: RepaintBoundary(child: child),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final title = DateFormat('LLLL yyyy', 'pl_PL').format(_month);
    return Row(
      children: [
        IconButton(
          tooltip: 'Poprzedni miesiąc',
          icon: const Icon(
            Icons.chevron_left_rounded,
            color: AppTheme.textPrimary,
          ),
          onPressed: () => _changeMonth(-1),
        ),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _openYear,
            child: Padding(
              padding: EdgeInsets.zero,
              child: Center(
                child: Text(
                  title.toUpperCase(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    letterSpacing: 4,
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Następny miesiąc',
          icon: const Icon(
            Icons.chevron_right_rounded,
            color: AppTheme.textPrimary,
          ),
          onPressed: () => _changeMonth(1),
        ),
      ],
    );
  }

  Widget _buildWeekdays() {
    const days = ['PN', 'WT', 'ŚR', 'CZ', 'PT', 'SO', 'ND'];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          for (final d in days)
            Expanded(
              child: Text(
                d,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGrid(Map<DateTime, List<DayMark>> marks) {
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    // Monday is the first column (weekday 1); leading blanks before day 1.
    final leading = _month.weekday - 1;
    final busiest = marks.values
        .map((m) => m.fold<int>(0, (s, e) => s + e.durationMs))
        .fold<int>(0, math.max);
    final today = DateTime.now();

    final rows = ((leading + daysInMonth) / 7).ceil();
    const gap = 6.0;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          for (var r = 0; r < rows; r++) ...[
            if (r > 0) const SizedBox(height: gap),
            Expanded(
              child: Row(
                children: [
                  for (var c = 0; c < 7; c++) ...[
                    if (c > 0) const SizedBox(width: gap),
                    Expanded(
                      child: _cellAt(
                        r * 7 + c - leading + 1,
                        daysInMonth,
                        marks,
                        busiest,
                        today,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _cellAt(
    int day,
    int daysInMonth,
    Map<DateTime, List<DayMark>> marks,
    int busiest,
    DateTime today,
  ) {
    if (day < 1 || day > daysInMonth) return const SizedBox.shrink();
    final date = DateTime(_month.year, _month.month, day);
    return _buildDayCell(
      date,
      marks[date] ?? const <DayMark>[],
      busiest,
      isToday: _sameDay(date, today),
      isSelected: _selected != null && _sameDay(date, _selected!),
    );
  }

  Widget _buildDayCell(
    DateTime date,
    List<DayMark> marks,
    int busiest, {
    required bool isToday,
    required bool isSelected,
  }) {
    final has = marks.isNotEmpty;
    final look = dayCellLook(marks, busiest);

    return GestureDetector(
      onTap: has ? () => _showDay(date) : null,
      child: RepaintBoundary(
        child: Container(
          decoration: BoxDecoration(
            color: look.color,
            gradient: look.gradient,
            borderRadius: BorderRadius.circular(10),
            boxShadow: look.glow,
            border: Border.all(
              color: isSelected || isToday ? Colors.white : Colors.transparent,
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Stack(
            children: [
              Center(
                child: Text(
                  '${date.day}',
                  style: TextStyle(
                    color: has ? Colors.white : AppTheme.textSecondary,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              Positioned(
                top: 3,
                right: 3,
                child: MoonIcon(date: date, size: 9),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Lists the entries of the tapped day in a sheet over the full-screen grid.
  void _showDay(DateTime day) {
    setState(() => _selected = day);
    showLucidSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.75,
      ),
      builder: (_) => Consumer(
        builder: (context, ref, _) => SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 24),
          child: _buildSelectedDay(day, ref),
        ),
      ),
    ).whenComplete(() {
      if (mounted) setState(() => _selected = null);
    });
  }

  /// The entries of the tapped day, as in the journal.
  Widget _buildSelectedDay(DateTime day, WidgetRef ref) {
    final asyncEntries = ref.watch(dayEntriesProvider(day));
    final entries = asyncEntries.valueOrNull ?? const <Entry>[];
    final colors = <int, Color>{
      for (final c
          in ref.watch(journalCategoriesProvider).valueOrNull ??
              const <Category>[])
        c.id: _colorOfHex(c.colorHex),
    };
    final raw = DateFormat('EEEE, d MMMM yyyy', 'pl_PL').format(day);
    final title = raw.isEmpty
        ? raw
        : '${raw[0].toUpperCase()}${raw.substring(1)}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            title,
            style: const TextStyle(
              color: AppTheme.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 8),
        LucidSwitcher(
          child: Column(
            key: ValueKey(asyncEntries.hasValue),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (asyncEntries.hasValue && entries.isEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Text(
                    'Brak wpisów tego dnia',
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                ),
              for (final entry in entries)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: EntryTile(
                    key: ValueKey(entry.id),
                    entry: entry,
                    categoryColor:
                        colors[entry.categoryId] ?? kDefaultCategoryColor,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The category colours with their names, under the month grid (original app).
class CategoryLegend extends StatelessWidget {
  const CategoryLegend({super.key, required this.categories});

  final List<Category> categories;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        alignment: WrapAlignment.center,
        children: [
          for (final c in categories)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: _colorOfHex(c.colorHex),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  c.name.toUpperCase(),
                  style: const TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 8,
                    letterSpacing: 1,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

Color _colorOfHex(String hex) {
  try {
    return Color(int.parse(hex.replaceFirst('#', '0xFF')));
  } catch (_) {
    return kDefaultCategoryColor;
  }
}
