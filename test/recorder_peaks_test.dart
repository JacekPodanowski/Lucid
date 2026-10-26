import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/features/recorder/recorder_service.dart';

void main() {
  group('normaliseAmplitude', () {
    test('maps dBFS to 0..255', () {
      expect(normaliseAmplitude(0), 255);
      expect(normaliseAmplitude(-60), 0);
      expect(normaliseAmplitude(-160), 0);
      expect(normaliseAmplitude(-30), 128);
      expect(normaliseAmplitude(double.nan), 0);
    });
  });

  group('downsamplePeaks', () {
    test('always returns 100 values', () {
      expect(downsamplePeaks(List.filled(1000, 10)).length, 100);
      expect(downsamplePeaks(List.filled(7, 10)).length, 100);
      expect(downsamplePeaks(const []), List.filled(100, 0));
    });
    test('averages buckets', () {
      final s = [for (var i = 0; i < 200; i++) i < 100 ? 0 : 100];
      final p = downsamplePeaks(s);
      expect(p.take(50).every((v) => v == 0), isTrue);
      expect(p.skip(50).every((v) => v == 100), isTrue);
      expect(downsamplePeaks([10, 20, 30, 40], count: 2), [15, 35]);
    });
    test('short input is spread', () {
      final p = downsamplePeaks([5, 9]);
      expect(p.take(50).every((v) => v == 5), isTrue);
      expect(p.skip(50).every((v) => v == 9), isTrue);
    });
  });

  group('validateRecording', () {
    const d = Duration(seconds: 3);
    test('accepts a good file', () {
      expect(validateRecording(fileExists: true, fileSize: 5000, duration: d),
          isNull);
    });
    test('rejects bad files', () {
      expect(validateRecording(fileExists: false, fileSize: 0, duration: d),
          RecordingError.missingFile);
      expect(validateRecording(fileExists: true, fileSize: 2048, duration: d),
          RecordingError.tooSmall);
      expect(
          validateRecording(
              fileExists: true, fileSize: 5000, duration: Duration.zero),
          RecordingError.noDuration);
    });
  });
}
