import 'dart:typed_data';


import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/journal/entry_card.dart';
import 'package:lucid/features/journal/entry_detail_screen.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/player_service.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/features/transcription/transcription_service.dart';

import 'entry_detail_test.dart' show FakePlayerBackend, FakeStorage;

Entry _entry({
  TranscriptState state = TranscriptState.queuedQuality,
  String body = '',
}) => Entry(
  id: 1,
  title: 'Lot',
  body: body,
  audioFileName: 'a.m4a',
  durationMs: 12000,
  createdAt: DateTime(2026, 10, 16, 8, 42),
  categoryId: null,
  peaks: Uint8List.fromList(List.generate(100, (i) => (i * 37) % 256)),
  transcriptState: state,
  transcriptError: null,
  isFavorite: false,
  isEdited: false,
  audioMissing: false,
);

void main() {
  setUpAll(() => initializeDateFormatting('pl_PL'));

  Widget card(Entry e, {required bool transcribing}) => MaterialApp(
    home: Scaffold(
      body: EntryCard(
        entry: e,
        categoryColor: Colors.purple,
        transcribing: transcribing,
      ),
    ),
  );

  testWidgets('tile: transcribing shows the label and animates', (
    tester,
  ) async {
    await tester.pumpWidget(card(_entry(), transcribing: true));
    expect(find.text('Transkrybuję…'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.hasRunningAnimations, isTrue);
    expect(find.text('Czeka na szybką transkrypcję'), findsNothing);
  });

  testWidgets('tile: waiting or idle shows no indicator', (tester) async {
    await tester.pumpWidget(card(_entry(), transcribing: false));
    expect(find.text('Transkrybuję…'), findsNothing);
    expect(find.byTooltip('Czeka na szybką transkrypcję'), findsOneWidget);
  });

  testWidgets('tile: the text replaces the indicator', (tester) async {
    await tester.pumpWidget(
      card(_entry(body: 'Latałem nad miastem.'), transcribing: true),
    );
    expect(find.text('Transkrybuję…'), findsNothing);
    expect(find.text('Latałem nad miastem.'), findsOneWidget);
  });

  testWidgets('tile: reduced motion keeps it still', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: card(_entry(), transcribing: true),
      ),
    );
    expect(find.text('Transkrybuję…'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  Future<void> pumpDetail(
    WidgetTester tester,
    ValueNotifier<int?> working,
    ValueNotifier<Entry> entry,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          transcribingEntryIdProvider.overrideWithValue(working),
          entryDetailProvider.overrideWith(
            (ref, id) => Stream.value(entry.value),
          ),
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

  testWidgets('detail: indicator while this entry is transcribed', (
    tester,
  ) async {
    final working = ValueNotifier<int?>(null);
    final entry = ValueNotifier(_entry());
    await pumpDetail(tester, working, entry);
    expect(find.text('Transkrybuję…'), findsNothing);
    working.value = 1;
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Transkrybuję…'), findsOneWidget);
    // Another entry being worked on does not animate this one.
    working.value = 2;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Transkrybuję…'), findsNothing);
  });
}
