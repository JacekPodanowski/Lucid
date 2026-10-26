import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/journal/entry_card.dart';

Entry _entry({
  String? audio = 'lucid_2026-10-16_0842.m4a',
  bool audioMissing = false,
  TranscriptState state = TranscriptState.none,
  String body = 'Latałem nad miastem. Potem spadałem.',
  String title = 'Lot',
  bool favorite = false,
}) {
  return Entry(
    id: 1,
    title: title,
    body: body,
    audioFileName: audio,
    durationMs: audio == null ? 0 : 12000,
    createdAt: DateTime(2026, 10, 16, 8, 42),
    categoryId: null,
    peaks: Uint8List.fromList(List.generate(100, (i) => (i * 37) % 256)),
    transcriptState: state,
    transcriptError: null,
    isFavorite: favorite,
    isEdited: false,
    audioMissing: audioMissing,
  );
}

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: ThemeData.dark(),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

EntryCard _card(
  Entry entry, {
  CardPlayback playback = CardPlayback.idle,
  VoidCallback? onPlay,
  VoidCallback? onOpen,
  ValueListenable<Duration>? position,
}) {
  return EntryCard(
    entry: entry,
    categoryColor: const Color(0xFF8E2DE2),
    playback: playback,
    position: position,
    onPlay: onPlay,
    onOpen: onOpen,
    onLink: () {},
  );
}

void main() {
  group('favourite title colour', () {
    testWidgets('a favourite title uses the category colour, others white', (
      tester,
    ) async {
      Color? colorOf() => tester.widget<Text>(find.text('Lot')).style?.color;
      await tester.pumpWidget(_wrap(_card(_entry())));
      expect(colorOf(), isNot(const Color(0xFF8E2DE2)));
      await tester.pumpWidget(_wrap(_card(_entry(favorite: true))));
      expect(colorOf(), const Color(0xFF8E2DE2));
    });
  });

  group('favourite glow', () {
    testWidgets('only a favourite card has a glow', (tester) async {
      bool glows() => find
          .descendant(
            of: find.byType(EntryCard),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is DecoratedBox &&
                  (w.decoration as BoxDecoration).boxShadow != null,
            ),
          )
          .evaluate()
          .isNotEmpty;
      await tester.pumpWidget(_wrap(_card(_entry())));
      expect(glows(), isFalse);
      await tester.pumpWidget(_wrap(_card(_entry(favorite: true))));
      expect(glows(), isTrue);
    });
  });

  group('tier icon', () {
    testWidgets('fast and quality show no badge (one model only)', (tester) async {
      for (final state in [TranscriptState.fast, TranscriptState.quality]) {
        await tester.pumpWidget(_wrap(_card(_entry(state: state))));
        expect(find.byIcon(Icons.bolt_rounded), findsNothing);
        expect(find.byIcon(Icons.auto_awesome_rounded), findsNothing);
      }
    });

    testWidgets('waiting for a transcription shows the hourglass', (tester) async {
      await tester
          .pumpWidget(_wrap(_card(_entry(state: TranscriptState.queuedQuality))));
      expect(find.byIcon(Icons.hourglass_top_rounded), findsOneWidget);
      // NOTE Opus 1 (T-11): fast only for now (no quality model), so the
      // hourglass means "waiting for the fast run".
      expect(find.byTooltip('Czeka na szybką transkrypcję'), findsOneWidget);
    });

    testWidgets('failed shows the error icon', (tester) async {
      await tester
          .pumpWidget(_wrap(_card(_entry(state: TranscriptState.failed))));
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      expect(find.byTooltip('Błąd transkrypcji'), findsOneWidget);
    });

    testWidgets('none shows no tier icon', (tester) async {
      await tester.pumpWidget(_wrap(_card(_entry())));
      expect(find.byIcon(Icons.bolt_rounded), findsNothing);
      expect(find.byIcon(Icons.auto_awesome_rounded), findsNothing);
      expect(find.byIcon(Icons.hourglass_top_rounded), findsNothing);
      expect(find.byIcon(Icons.error_outline_rounded), findsNothing);
    });

    testWidgets('text-only entry has no tier icon even when state is set',
        (tester) async {
      await tester.pumpWidget(_wrap(_card(
          _entry(audio: null, state: TranscriptState.fast))));
      expect(find.byIcon(Icons.bolt_rounded), findsNothing);
      expect(find.text('Otwórz plik'), findsNothing);
    });
  });

  group('playback states', () {
    testWidgets('ok: play button works and no unavailable text',
        (tester) async {
      var played = 0;
      await tester.pumpWidget(_wrap(_card(
        _entry(),
        onPlay: () => played++,
      )));
      expect(find.text('Plik niedostępny'), findsNothing);
      expect(find.text('Nie można odtworzyć'), findsNothing);
      expect(find.text('Otwórz plik'), findsNothing);

      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      expect(played, 1);
    });

    testWidgets('playing shows pause and accepts a position update',
        (tester) async {
      final position = ValueNotifier(Duration.zero);
      addTearDown(position.dispose);
      await tester.pumpWidget(_wrap(_card(
        _entry(),
        playback: CardPlayback.playing,
        position: position,
      )));
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

      position.value = const Duration(seconds: 5);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('fileMissing from the player shows Otwórz plik', (tester) async {
      var opened = 0;
      await tester.pumpWidget(_wrap(_card(
        _entry(),
        playback: CardPlayback.fileMissing,
        onOpen: () => opened++,
      )));
      expect(find.text('Plik niedostępny'), findsOneWidget);
      expect(find.text('Otwórz plik'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);

      await tester.tap(find.text('Otwórz plik'));
      expect(opened, 1);
    });

    testWidgets('failed playback shows Nie można odtworzyć and Otwórz plik',
        (tester) async {
      await tester.pumpWidget(_wrap(_card(
        _entry(),
        playback: CardPlayback.failed,
        onOpen: () {},
      )));
      expect(find.text('Nie można odtworzyć'), findsOneWidget);
      expect(find.text('Otwórz plik'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    });

    testWidgets('audioMissing in the database shows Plik niedostępny without a player state',
        (tester) async {
      await tester.pumpWidget(_wrap(_card(
        _entry(audio: null, audioMissing: true),
        onOpen: () {},
      )));
      expect(find.text('Plik niedostępny'), findsOneWidget);
      expect(find.text('Otwórz plik'), findsOneWidget);
      expect(find.text('Wskaż plik'), findsOneWidget);
      // Text and title are still shown as usual.
      expect(find.text('Lot'), findsOneWidget);
      expect(find.textContaining('Latałem'), findsOneWidget);
    });

    testWidgets('the card has no "..." menu any more (T-57)', (tester) async {
      await tester.pumpWidget(_wrap(_card(_entry(), onOpen: () {})));
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
      await tester.pumpWidget(_wrap(_card(_entry(audio: null))));
      expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
    });

    testWidgets('selection mode: check mark, inert play and heart, long press',
        (tester) async {
      var played = 0, hearted = 0, pressed = 0, tapped = 0;
      Widget card({bool mode = false, bool sel = false}) => _wrap(EntryCard(
            entry: _entry(),
            categoryColor: const Color(0xFF8E2DE2),
            onPlay: () => played++,
            onFavorite: () => hearted++,
            onLongPress: () => pressed++,
            onTap: () => tapped++,
            selectionMode: mode,
            selected: sel,
          ));
      await tester.pumpWidget(card());
      await tester.longPress(find.text('Lot'));
      expect(pressed, 1);
      await tester.pumpWidget(card(mode: true, sel: true));
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border_rounded), findsNothing);
      await tester.tap(find.byTooltip('Odtwórz'), warnIfMissed: false);
      expect(played, 0);
      tapped = 0;
      await tester.tap(find.text('Lot'));
      expect(tapped, 1);
      await tester.pumpWidget(card(mode: true));
      expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsOneWidget);
      expect(hearted, 0);
    });
  });
}
