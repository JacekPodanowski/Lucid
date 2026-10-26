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
import 'package:lucid/features/journal/model_banner.dart';
import 'package:lucid/features/journal/player_service.dart';
import 'package:lucid/features/transcription/transcription_service.dart';

import 'entry_detail_test.dart' show FakePlayerBackend, FakeStorage;

void main() {
  setUpAll(() => initializeDateFormatting('pl_PL'));

  Future<void> pumpBanner(
    WidgetTester tester,
    ValueNotifier<bool?> ready, {
    void Function(BuildContext)? onOpen,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          fastModelReadyProvider.overrideWithValue(ready),
          modelBannerProgressProvider
              .overrideWithValue(ValueNotifier<ModelDownload?>(null)),
        ],
        child: MaterialApp(
          home: Scaffold(body: ModelBanner(onOpen: onOpen)),
        ),
      ),
    );
    await tester.pump();
  }

  const text = 'Pobierz model rozpoznawania mowy';

  testWidgets('banner shows when the model is missing, not otherwise', (
    tester,
  ) async {
    final ready = ValueNotifier<bool?>(false);
    await pumpBanner(tester, ready);
    expect(find.textContaining(text), findsOneWidget);
    expect(find.textContaining('107 MB'), findsOneWidget);
    ready.value = true;
    await tester.pump();
    expect(find.textContaining(text), findsNothing);
    ready.value = null;
    await tester.pump();
    expect(find.textContaining(text), findsNothing);
  });

  testWidgets('banner can be dismissed', (tester) async {
    await pumpBanner(tester, ValueNotifier<bool?>(false));
    await tester.tap(find.byTooltip('Zamknij'));
    await tester.pump();
    expect(find.textContaining(text), findsNothing);
  });

  testWidgets('the button opens the model settings', (tester) async {
    var opened = 0;
    await pumpBanner(
      tester,
      ValueNotifier<bool?>(false),
      onOpen: (_) => opened++,
    );
    await tester.tap(find.text('POBIERZ MODEL'));
    expect(opened, 1);
  });

  Future<void> pumpDetail(WidgetTester tester, bool? ready) async {
    final entry = Entry(
      id: 1,
      title: 'Lot',
      body: '',
      audioFileName: 'a.m4a',
      durationMs: 12000,
      createdAt: DateTime(2026, 10, 16, 8, 42),
      categoryId: null,
      peaks: Uint8List(0),
      transcriptState: TranscriptState.none,
      transcriptError: null,
      isFavorite: false,
      isEdited: false,
      audioMissing: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          fastModelReadyProvider.overrideWithValue(ValueNotifier<bool?>(ready)),
          entryDetailProvider.overrideWith((ref, id) => Stream.value(entry)),
          journalCategoriesProvider.overrideWith(
            (ref) => Stream.value(const <Category>[]),
          ),
          audioStorageProvider.overrideWithValue(FakeStorage()),
          playerBackendFactoryProvider.overrideWithValue(
            () => FakePlayerBackend(),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const EntryDetailScreen(entryId: 1),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('detail: empty text and no model offers "Pobierz model"', (
    tester,
  ) async {
    await pumpDetail(tester, false);
    expect(find.text('Pobierz model'), findsOneWidget);
  });

  testWidgets('detail: model installed, no download button', (tester) async {
    await pumpDetail(tester, true);
    expect(find.text('Pobierz model'), findsNothing);
  });

  testWidgets('detail: waveform uses the category colour, rest is grey', (
    tester,
  ) async {
    final entry = Entry(
      id: 1,
      title: 'Lot',
      body: 'Tekst',
      audioFileName: 'a.m4a',
      durationMs: 12000,
      createdAt: DateTime(2026, 10, 16, 8, 42),
      categoryId: 7,
      peaks: Uint8List.fromList(List.filled(10, 200)),
      transcriptState: TranscriptState.none,
      transcriptError: null,
      isFavorite: false,
      isEdited: false,
      audioMissing: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          fastModelReadyProvider.overrideWithValue(ValueNotifier<bool?>(true)),
          entryDetailProvider.overrideWith((ref, id) => Stream.value(entry)),
          journalCategoriesProvider.overrideWith(
            (ref) => Stream.value(const [
              Category(id: 7, name: 'Sen', colorHex: '#00AA55'),
            ]),
          ),
          audioStorageProvider.overrideWithValue(FakeStorage()),
          playerBackendFactoryProvider.overrideWithValue(
            () => FakePlayerBackend(),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const EntryDetailScreen(entryId: 1),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final wave = tester.widget<EntryWaveform>(find.byType(EntryWaveform));
    expect(wave.color, const Color(0xFF00AA55));
    // Nothing played yet: every bar is the grey of the unplayed part.
    final box = tester.renderObject(
      find
          .descendant(
            of: find.byType(EntryWaveform),
            matching: find.byType(CustomPaint),
          )
          .first,
    );
    expect(box, paints..rrect(color: kUnplayedWave));
  });
}
