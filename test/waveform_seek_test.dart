import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/journal/entry_card.dart';
import 'package:lucid/features/journal/entry_detail_screen.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/player_service.dart';

/// Seek by tapping or dragging the waveform (T-37).

class _Storage implements AudioStorage {
  String? resolvable = 'content://media/audio/1';
  final List<String> calls = [];

  @override
  Future<String?> resolve(String fileName) async {
    calls.add('resolve:$fileName');
    return resolvable;
  }

  @override
  Future<StorageResult<StoredAudio>> publish(String t, String d) async =>
      const StorageResult.fail('not used');
  @override
  Future<StorageResult<bool>> delete(String f) async =>
      const StorageResult.ok(true);
  @override
  Future<StorageResult<List<StoredAudio>>> list() async =>
      const StorageResult.ok([]);
  @override
  Future<StorageResult<void>> openExternal(String f) async =>
      const StorageResult.ok(null);
  @override
  Future<StorageResult<void>> share(String f) async =>
      const StorageResult.ok(null);
  @override
  Future<StorageResult<StoredAudio?>> pickAndLink() async =>
      const StorageResult.ok(null);
}

/// Records loads, seeks and plays.
class _Backend implements PlayerBackend {
  final List<String> calls = [];
  final List<Duration> seeks = [];

  @override
  Future<void> setSource(String uriOrPath) async => calls.add('load:$uriOrPath');
  @override
  void play() => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> seek(Duration position) async {
    calls.add('seek');
    seeks.add(position);
  }

  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> dispose() async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Duration? get duration => const Duration(seconds: 12);
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Stream<bool> get completedStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Object> get errorStream => const Stream.empty();
}

Entry _entry({int id = 1, bool audioMissing = false}) => Entry(
  id: id,
  title: 'Lot $id',
  body: 'Latałem nad miastem.',
  audioFileName: audioMissing ? null : 'lucid_$id.m4a',
  durationMs: 12000,
  createdAt: DateTime(2026, 10, 16, 8, 42),
  categoryId: null,
  peaks: Uint8List.fromList(List.generate(100, (i) => (i * 37) % 256)),
  transcriptState: TranscriptState.none,
  transcriptError: null,
  isFavorite: false,
  isEdited: false,
  audioMissing: audioMissing,
);

/// Global point at [fraction] across the waveform (vertically centred).
Offset _at(WidgetTester tester, double fraction, {int index = 0}) {
  final rect = tester.getRect(find.byType(EntryWaveform).at(index));
  return Offset(rect.left + rect.width * fraction, rect.center.dy);
}

/// Drags from [from] to [to] (fractions) in small steps, then lifts.
Future<void> _drag(
  WidgetTester tester,
  double from,
  double to, {
  int steps = 70,
}) async {
  final g = await tester.startGesture(_at(tester, from));
  for (var i = 1; i <= steps; i++) {
    await g.moveTo(_at(tester, from + (to - from) * i / steps));
    await tester.pump(const Duration(milliseconds: 8));
  }
  await g.up();
  await tester.pump();
}

Widget _app(Widget home, {List<Override> overrides = const []}) =>
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(theme: ThemeData.dark(), home: home),
    );

void main() {
  setUpAll(() => initializeDateFormatting('pl_PL'));

  group('EntryWaveform gestures', () {
    final events = <(double, bool)>[];
    setUp(events.clear);

    Widget wave({WaveformSeek? onSeek}) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            child: EntryWaveform(
              peaks: Uint8List.fromList(List.filled(100, 128)),
              color: Colors.purple,
              duration: const Duration(seconds: 12),
              onSeek: onSeek,
            ),
          ),
        ),
      ),
    );

    testWidgets('a tap at 25 % reports 0.25, not live', (tester) async {
      await tester.pumpWidget(wave(onSeek: (f, l) => events.add((f, l))));
      await tester.tapAt(_at(tester, 0.25));
      await tester.pump();
      expect(events, hasLength(1));
      expect(events.single.$1, closeTo(0.25, 0.01));
      expect(events.single.$2, isFalse);
    });

    testWidgets('a drag from 10 % to 80 % reports live points, ends at 0.8', (
      tester,
    ) async {
      await tester.pumpWidget(wave(onSeek: (f, l) => events.add((f, l))));
      await _drag(tester, 0.1, 0.8, steps: 280);
      final live = events.where((e) => e.$2).toList();
      expect(live.first.$1, closeTo(0.1, 0.01));
      expect(live.last.$1, closeTo(0.8, 0.01));
      // Throttled: at most one point per 0.5 % of the width.
      expect(live.length, lessThanOrEqualTo(0.7 / kSeekStep + 2));
      expect(events.last.$2, isFalse);
      expect(events.last.$1, closeTo(0.8, 0.01));
    });

    testWidgets('while dragging the target time is shown, then hidden', (
      tester,
    ) async {
      await tester.pumpWidget(wave(onSeek: (f, l) {}));
      final g = await tester.startGesture(_at(tester, 0.1));
      await g.moveTo(_at(tester, 0.3));
      await tester.pump();
      await g.moveTo(_at(tester, 0.5));
      await tester.pump();
      expect(find.text('0:06'), findsOneWidget); // 50 % of 12 s
      await g.up();
      await tester.pump();
      expect(find.text('0:06'), findsNothing);
    });

    testWidgets('without onSeek the waveform takes no gestures', (tester) async {
      await tester.pumpWidget(wave());
      expect(
        find.descendant(
          of: find.byType(EntryWaveform),
          matching: find.byType(GestureDetector),
        ),
        findsNothing,
      );
    });
  });

  group('card', () {
    testWidgets('a tap on the waveform seeks and does not open the detail', (
      tester,
    ) async {
      var opened = 0;
      final seeks = <double>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: EntryCard(
              entry: _entry(),
              categoryColor: Colors.purple,
              onTap: () => opened++,
              onSeek: (f, live) => seeks.add(f),
            ),
          ),
        ),
      );
      await tester.tapAt(_at(tester, 0.25));
      await tester.pump();
      expect(seeks.single, closeTo(0.25, 0.01));
      expect(opened, 0);
      // The rest of the card still opens the detail.
      await tester.tap(find.text('Lot 1'));
      await tester.pump();
      expect(opened, 1);
    });

    testWidgets('unavailable file or loading: the waveform ignores taps', (
      tester,
    ) async {
      final seeks = <double>[];
      for (final (entry, playback) in [
        (_entry(audioMissing: true), CardPlayback.idle),
        (_entry(), CardPlayback.fileMissing),
        (_entry(), CardPlayback.loading),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: EntryCard(
                entry: entry,
                categoryColor: Colors.purple,
                playback: playback,
                onSeek: (f, live) => seeks.add(f),
              ),
            ),
          ),
        );
        await tester.tapAt(_at(tester, 0.5));
        await tester.pump();
      }
      expect(seeks, isEmpty);
    });
  });

  group('EntryTile with the shared player', () {
    late _Storage storage;
    late _Backend backend;
    setUp(() {
      storage = _Storage();
      backend = _Backend();
    });

    List<Override> overrides() => [
      audioStorageProvider.overrideWithValue(storage),
      playerBackendFactoryProvider.overrideWithValue(() => backend),
    ];

    testWidgets('an idle entry starts playing at the tapped point', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: EntryTile(entry: _entry(), categoryColor: Colors.purple),
          ),
          overrides: overrides(),
        ),
      );
      await tester.tapAt(_at(tester, 0.25));
      await tester.pumpAndSettle();
      expect(storage.calls, ['resolve:lucid_1.m4a']);
      expect(backend.calls, containsAllInOrder(['load:content://media/audio/1', 'seek', 'play']));
      expect(backend.seeks.single.inMilliseconds, closeTo(3000, 60));
      expect(find.byTooltip('Pauza'), findsOneWidget);
    });

    testWidgets('an idle entry does not load while the finger drags', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: EntryTile(entry: _entry(), categoryColor: Colors.purple),
          ),
          overrides: overrides(),
        ),
      );
      final g = await tester.startGesture(_at(tester, 0.1));
      await g.moveTo(_at(tester, 0.4));
      await tester.pump();
      await g.moveTo(_at(tester, 0.6));
      await tester.pump();
      expect(backend.calls, isEmpty);
      await g.up();
      await tester.pumpAndSettle();
      expect(backend.seeks.single.inMilliseconds, closeTo(7200, 60));
      expect(backend.calls.last, 'play');
    });

    testWidgets('a playing entry seeks along a drag from 10 % to 80 %', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: EntryTile(entry: _entry(), categoryColor: Colors.purple),
          ),
          overrides: overrides(),
        ),
      );
      await tester.tap(find.byTooltip('Odtwórz'));
      await tester.pumpAndSettle();
      backend.calls.clear();

      await _drag(tester, 0.1, 0.8);
      await tester.pumpAndSettle();
      expect(backend.calls.where((c) => c.startsWith('load:')), isEmpty);
      expect(backend.seeks.first.inMilliseconds, closeTo(1200, 60));
      expect(backend.seeks.last.inMilliseconds, closeTo(9600, 60));
      expect(backend.seeks.length, greaterThan(5));
      // Still playing, not toggled to pause.
      expect(find.byTooltip('Pauza'), findsOneWidget);
    });

    testWidgets('a paused entry seeks and plays from the tapped point', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: EntryTile(entry: _entry(), categoryColor: Colors.purple),
          ),
          overrides: overrides(),
        ),
      );
      await tester.tap(find.byTooltip('Odtwórz'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Pauza'));
      await tester.pumpAndSettle();
      backend.calls.clear();

      await tester.tapAt(_at(tester, 0.5));
      await tester.pumpAndSettle();
      expect(backend.seeks.last.inMilliseconds, closeTo(6000, 60));
      expect(backend.calls, ['seek', 'play']);
      expect(find.byTooltip('Pauza'), findsOneWidget);
    });

    testWidgets('a vertical drag that starts on a waveform scrolls the list', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: ListView(
              controller: controller,
              children: [
                for (var i = 1; i <= 12; i++)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: EntryTile(
                      entry: _entry(id: i),
                      categoryColor: Colors.purple,
                    ),
                  ),
              ],
            ),
          ),
          overrides: overrides(),
        ),
      );
      await tester.dragFrom(_at(tester, 0.5, index: 1), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(100));
      expect(backend.calls, isEmpty);
      expect(storage.calls, isEmpty);
    });
  });

  testWidgets('detail page: a tap on the waveform plays from that point', (
    tester,
  ) async {
    final storage = _Storage();
    final backend = _Backend();
    await tester.pumpWidget(
      _app(
        const EntryDetailScreen(entryId: 1),
        overrides: [
          entryDetailProvider.overrideWith((ref, id) => Stream.value(_entry())),
          journalCategoriesProvider.overrideWith(
            (ref) => Stream.value(const <Category>[]),
          ),
          audioStorageProvider.overrideWithValue(storage),
          playerBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(_at(tester, 0.75));
    await tester.pumpAndSettle();
    expect(backend.seeks.single.inMilliseconds, closeTo(9000, 60));
    expect(backend.calls.last, 'play');

    backend.seeks.clear();
    await _drag(tester, 0.2, 0.4);
    await tester.pumpAndSettle();
    expect(backend.seeks.first.inMilliseconds, closeTo(2400, 60));
    expect(backend.seeks.last.inMilliseconds, closeTo(4800, 60));
  });

  testWidgets('detail page: a missing file ignores the waveform', (
    tester,
  ) async {
    final storage = _Storage();
    final backend = _Backend();
    await tester.pumpWidget(
      _app(
        const EntryDetailScreen(entryId: 1),
        overrides: [
          entryDetailProvider.overrideWith(
            (ref, id) => Stream.value(_entry(audioMissing: true)),
          ),
          journalCategoriesProvider.overrideWith(
            (ref) => Stream.value(const <Category>[]),
          ),
          audioStorageProvider.overrideWithValue(storage),
          playerBackendFactoryProvider.overrideWithValue(() => backend),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(_at(tester, 0.5));
    await tester.pumpAndSettle();
    expect(backend.calls, isEmpty);
    expect(storage.calls, isEmpty);
  });
}
