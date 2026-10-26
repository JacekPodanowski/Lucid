import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/data/v2/entry_repository.dart';

const kYearHeaderKey = ValueKey('year-header');
const kYearGridKey = ValueKey('year-grid');

const List<String> kMonthNamesPl = [
  'Styczeń',
  'Luty',
  'Marzec',
  'Kwiecień',
  'Maj',
  'Czerwiec',
  'Lipiec',
  'Sierpień',
  'Wrzesień',
  'Październik',
  'Listopad',
  'Grudzień',
];

/// Layout constants shared by the month view, [YearView] and the
/// month-to-tile transition. The even gap lies above the header, between the
/// header and the content, and below the content; both views use the same
/// header height so they line up.
const double kMonthGap = 16;
const double kMonthHeaderHeight = 48;
const double kYearGridPadding = 16;
const double kYearGridGap = 8;
const int kYearColumns = 4;
const int kYearRows = 3;

/// Top of the tile grid inside the year view (below the gap, header, gap).
const double kYearGridTop = kMonthGap + kMonthHeaderHeight + kMonthGap;

/// Where the tile of [month] (1..12) sits inside a year view of [size]: the
/// tiles fill everything between the header gap and the bottom gap.
Rect yearTileRect(Size size, int month) {
  final gridW = size.width - 2 * kYearGridPadding;
  final gridH = size.height - kYearGridTop - kMonthGap;
  final tileW = (gridW - (kYearColumns - 1) * kYearGridGap) / kYearColumns;
  final tileH = (gridH - (kYearRows - 1) * kYearGridGap) / kYearRows;
  final i = month - 1;
  final col = i % kYearColumns;
  final row = i ~/ kYearColumns;
  return Rect.fromLTWH(
    kYearGridPadding + col * (tileW + kYearGridGap),
    kYearGridTop + row * (tileH + kYearGridGap),
    tileW,
    tileH,
  );
}

/// The colours of a month's gradient: the (up to) 3 most used category
/// colours, most used first. Ties keep a stable order (by colour value).
/// An empty month gives an empty list (the tile stays plain dark).
List<Color> monthGradientColors(Map<Color, int> counts, {int max = 3}) {
  final items = counts.entries.where((e) => e.value > 0).toList()
    ..sort((a, b) {
      final byCount = b.value.compareTo(a.value);
      return byCount != 0
          ? byCount
          : a.key.toARGB32().compareTo(b.key.toARGB32());
    });
  return [for (final e in items.take(max)) e.key];
}

Color _parseHex(String hex) {
  try {
    return Color(int.parse(hex.replaceFirst('#', '0xFF')));
  } catch (_) {
    return kAccentPurple;
  }
}

/// Month (1..12) -> category colour -> entry count, for one year (live).
final yearColorCountsProvider =
    StreamProvider.family<Map<int, Map<Color, int>>, int>((ref, year) {
      return ref
          .watch(entryRepositoryV2Provider)
          .watchColorCountsByMonth(year)
          .map(
            (byMonth) => {
              for (final m in byMonth.entries)
                m.key: {
                  for (final c in m.value.entries) _parseHex(c.key): c.value,
                },
            },
          );
    });

/// Overview of a whole year: 12 month tiles (4 x 3), each with a gradient of
/// that month's most used category colours. Driven by one [progress]
/// animation (0 = hidden behind the month view, 1 = fully shown).
class YearView extends ConsumerStatefulWidget {
  const YearView({
    super.key,
    required this.year,
    required this.currentMonth,
    required this.progress,
    required this.onYearChanged,
    required this.onMonthTap,
    required this.onBack,
  });

  final int year;

  /// Month (1..12) of the month view the user came from; its tile is
  /// highlighted and is the one the month grid shrinks into.
  final DateTime currentMonth;
  final Animation<double> progress;
  final ValueChanged<int> onYearChanged;
  final ValueChanged<int> onMonthTap;
  final VoidCallback onBack;

  @override
  ConsumerState<YearView> createState() => _YearViewState();
}

class _YearViewState extends ConsumerState<YearView> {
  static const int _firstYear = 1970;
  static const int _yearCount = 400;
  int _direction = 1;
  late final PageController _pager = PageController(
    initialPage: widget.year - _firstYear,
  );

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  /// The arrows slide to the neighbour year; a swipe ends in onPageChanged.
  void _go(int delta) {
    final target = widget.year - _firstYear + delta;
    if (target < 0 || target >= _yearCount || !_pager.hasClients) return;
    final d = motionDuration(context);
    if (d == Duration.zero) {
      _pager.jumpToPage(target);
    } else {
      _pager.animateToPage(target, duration: d, curve: kMotionCurve);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: kMonthGap, bottom: kMonthGap),
      child: Column(
        children: [
          SizedBox(
            key: kYearHeaderKey,
            height: kMonthHeaderHeight,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Wróć do miesiąca',
                  icon: const Icon(
                    Icons.arrow_back_rounded,
                    color: AppTheme.textPrimary,
                  ),
                  onPressed: widget.onBack,
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Poprzedni rok',
                  icon: const Icon(
                    Icons.chevron_left_rounded,
                    color: AppTheme.textPrimary,
                  ),
                  onPressed: () => _go(-1),
                ),
                SizedBox(
                  width: 96,
                  child: AnimatedSwitcher(
                    duration: motionDuration(context),
                    switchInCurve: kMotionCurve,
                    switchOutCurve: kMotionCurve,
                    transitionBuilder: (child, anim) {
                      final incoming = child.key == ValueKey(widget.year);
                      final dx = (incoming ? 0.25 : -0.25) * _direction;
                      return FadeTransition(
                        opacity: anim,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: Offset(dx, 0),
                            end: Offset.zero,
                          ).animate(anim),
                          child: child,
                        ),
                      );
                    },
                    child: Text(
                      '${widget.year}',
                      key: ValueKey(widget.year),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        letterSpacing: 4,
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Następny rok',
                  icon: const Icon(
                    Icons.chevron_right_rounded,
                    color: AppTheme.textPrimary,
                  ),
                  onPressed: () => _go(1),
                ),
                const Spacer(),
                const SizedBox(width: 48),
              ],
            ),
          ),
          const SizedBox(height: kMonthGap),
          Expanded(
            key: kYearGridKey,
            child: PageView.builder(
              controller: _pager,
              itemCount: _yearCount,
              onPageChanged: (i) {
                final y = _firstYear + i;
                if (y == widget.year) return;
                setState(() => _direction = y > widget.year ? 1 : -1);
                widget.onYearChanged(y);
              },
              itemBuilder: (context, i) {
                final year = _firstYear + i;
                return RepaintBoundary(
                  child: Consumer(
                    builder: (context, ref, _) => _YearGrid(
                      year: year,
                      data:
                          ref
                              .watch(yearColorCountsProvider(year))
                              .valueOrNull ??
                          const <int, Map<Color, int>>{},
                      currentMonth: widget.currentMonth,
                      progress: widget.progress,
                      onMonthTap: widget.onMonthTap,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _YearGrid extends StatelessWidget {
  const _YearGrid({
    required this.year,
    required this.data,
    required this.currentMonth,
    required this.progress,
    required this.onMonthTap,
  });

  final int year;
  final Map<int, Map<Color, int>> data;
  final DateTime currentMonth;
  final Animation<double> progress;
  final ValueChanged<int> onMonthTap;

  @override
  Widget build(BuildContext context) {
    final busiest = data.values
        .map((m) => m.values.fold<int>(0, (a, b) => a + b))
        .fold<int>(1, (a, b) => a > b ? a : b);

    return LayoutBuilder(
      builder: (context, c) {
        // The grid area starts below the header, so shift the shared rects up.
        final size = Size(c.maxWidth, c.maxHeight + kYearGridTop + kMonthGap);
        return Stack(
          children: [
            for (var m = 1; m <= 12; m++)
              _positioned(
                yearTileRect(size, m).shift(const Offset(0, -kYearGridTop)),
                m,
                busiest,
              ),
          ],
        );
      },
    );
  }

  Widget _positioned(Rect r, int month, int busiest) {
    final counts = data[month] ?? const <Color, int>{};
    final total = counts.values.fold<int>(0, (a, b) => a + b);
    final isCurrent = year == currentMonth.year && month == currentMonth.month;
    final tile = RepaintBoundary(
      child: _MonthTile(
        name: kMonthNamesPl[month - 1],
        colors: monthGradientColors(counts),
        // Busier months are brighter; an empty month stays plain.
        strength: total == 0 ? 0 : 0.55 + 0.45 * (total / busiest),
        highlighted: isCurrent,
        onTap: () => onMonthTap(month),
      ),
    );
    return Positioned.fromRect(
      rect: r,
      child: AnimatedBuilder(
        animation: progress,
        child: tile,
        builder: (context, child) {
          // The current tile is covered by the shrinking month grid first.
          final t = isCurrent
              ? const Interval(0.55, 1.0).transform(progress.value)
              : Curves.easeOut.transform(progress.value);
          return Opacity(
            opacity: t,
            child: Transform.scale(scale: 0.8 + 0.2 * t, child: child),
          );
        },
      ),
    );
  }
}

class _MonthTile extends StatelessWidget {
  const _MonthTile({
    required this.name,
    required this.colors,
    required this.strength,
    required this.highlighted,
    required this.onTap,
  });

  final String name;
  final List<Color> colors;
  final double strength;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final shaded = [
      for (final c in colors) Color.lerp(AppTheme.surface, c, strength)!,
    ];
    BoxDecoration deco;
    if (shaded.isEmpty) {
      deco = BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(14),
      );
    } else if (shaded.length == 1) {
      deco = BoxDecoration(
        color: shaded.first,
        borderRadius: BorderRadius.circular(14),
      );
    } else {
      deco = BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: shaded,
        ),
        borderRadius: BorderRadius.circular(14),
      );
    }
    return GestureDetector(
      onTap: onTap,
      child: DecoratedBox(
        decoration: deco.copyWith(
          border: Border.all(
            color: highlighted ? Colors.white : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              name,
              maxLines: 1,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w800,
                shadows: [Shadow(color: Colors.black54, blurRadius: 4)],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
