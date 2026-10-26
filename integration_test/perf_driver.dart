import 'dart:convert';
import 'dart:io';

import 'package:flutter_driver/flutter_driver.dart';

/// Frame timeline of the real app on the phone (T-51, docs/PERF.md). Read
/// only: scrolls and taps, never records or edits. Run:
///   flutter drive --profile -d DEVICE_ID --driver=integration_test/perf_driver.dart \
///     --target=integration_test/perf_app.dart
/// Summaries go to build/perf/NAME.json.
Future<void> main() async {
  final driver = await FlutterDriver.connect();
  await Future<void>.delayed(const Duration(seconds: 6));
  final out = Directory('build/perf')..createSync(recursive: true);

  Future<void> trace(String name, Future<void> Function() action) async {
    final timeline = await driver.traceAction(action);
    final summary = TimelineSummary.summarize(timeline);
    Map<String, dynamic> j;
    try {
      await summary.writeTimelineToFile(name, destinationDirectory: out.path, pretty: true);
      j = summary.summaryJson;
    } catch (_) {
      stdout.writeln('PERF $name: no frames rendered (idle)');
      return;
    }
    stdout.writeln('PERF $name: ${jsonEncode({
          'frames': j['frame_count'],
          'avg_build': j['average_frame_build_time_millis'],
          'p90_build': j['90th_percentile_frame_build_time_millis'],
          'p99_build': j['99th_percentile_frame_build_time_millis'],
          'worst_build': j['worst_frame_build_time_millis'],
          'missed_build': j['missed_frame_build_budget_count'],
          'avg_raster': j['average_frame_rasterizer_time_millis'],
          'p90_raster': j['90th_percentile_frame_rasterizer_time_millis'],
          'p99_raster': j['99th_percentile_frame_rasterizer_time_millis'],
          'worst_raster': j['worst_frame_rasterizer_time_millis'],
          'missed_raster': j['missed_frame_rasterizer_budget_count'],
        })}');
  }

  final list = find.byType('CustomScrollView');
  await trace('journal_scroll', () async {
    for (var i = 0; i < 6; i++) {
      await driver.scroll(list, 0, -700, const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    for (var i = 0; i < 6; i++) {
      await driver.scroll(list, 0, 700, const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  });

  await driver.tap(find.byTooltip('Kalendarz'));
  await Future<void>.delayed(const Duration(seconds: 1));
  await trace('calendar_month_switch', () async {
    for (var i = 0; i < 4; i++) {
      await driver.tap(find.byTooltip('Poprzedni miesiąc'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    for (var i = 0; i < 4; i++) {
      await driver.tap(find.byTooltip('Następny miesiąc'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  });

  await trace('calendar_idle', () async {
    await Future<void>.delayed(const Duration(seconds: 3));
  });

  await trace('year_view', () async {
    await driver.tap(find.text('PAŹDZIERNIK 2026'));
    await Future<void>.delayed(const Duration(seconds: 3)); // settled, idle
    for (var i = 0; i < 3; i++) {
      await driver.tap(find.byTooltip('Poprzedni rok'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await driver.tap(find.byTooltip('Następny rok'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    await driver.tap(find.byTooltip('Wróć do miesiąca'));
    await Future<void>.delayed(const Duration(seconds: 1));
  });

  await driver.close();
}
