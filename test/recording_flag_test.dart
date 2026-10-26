import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:lucid/core/recording_flag.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('rf'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('raised while recording, lowered after; stale flag (crash) is ignored', () async {
    Future<Directory> d() async => dir;
    expect(await RecordingFlag.isRaised(dir: d), isFalse);
    final flag = RecordingFlag(dir: d);
    await flag.raise();
    expect(await RecordingFlag.isRaised(dir: d), isTrue);
    // A flag nobody refreshes any more (the app was killed) expires.
    expect(
      await RecordingFlag.isRaised(
          dir: d, now: DateTime.now().add(RecordingFlag.staleAfter + const Duration(seconds: 1))),
      isFalse,
    );
    await flag.lower();
    expect(await RecordingFlag.isRaised(dir: d), isFalse);
  });

  test('an unreadable folder never throws and counts as not recording', () async {
    expect(await RecordingFlag.isRaised(dir: () async => throw StateError('x')), isFalse);
    await RecordingFlag(dir: () async => throw StateError('x')).raise();
  });
}
