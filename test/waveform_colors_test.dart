import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/features/journal/entry_card.dart';

/// The waveform of the detail screen and the card: the played part is in the
/// category colour, the rest is grey #333333.
void main() {
  testWidgets('played bars use the category colour, the rest is #333333',
      (tester) async {
    const category = Color(0xFF8E2DE2);
    final position = ValueNotifier(const Duration(seconds: 5));
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SizedBox(
          width: 200,
          child: EntryWaveform(
            peaks: Uint8List.fromList([200, 200, 200, 200]),
            color: category,
            duration: const Duration(seconds: 10),
            position: position,
          ),
        ),
      ),
    ));
    expect(kUnplayedWave, const Color(0xFF333333));
    final finder = find.descendant(
        of: find.byType(EntryWaveform), matching: find.byType(CustomPaint));
    expect(
      finder.first,
      paints
        ..rrect(color: category)
        ..rrect(color: category)
        ..rrect(color: const Color(0xFF333333))
        ..rrect(color: const Color(0xFF333333)),
    );
  });
}
