import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/audio_storage.dart';

void main() {
  test('file name has date, time and slug', () {
    final n = buildAudioFileName(DateTime(2026, 3, 5, 7, 9), 'Zażółć gęślą jaźń!');
    expect(n, '2026-03-05_0709_zazolc-gesla-jazn.m4a');
  });

  test('empty title gives only the stamp', () {
    expect(buildAudioFileName(DateTime(2026, 1, 2, 3, 4), '  '), '2026-01-02_0304.m4a');
  });

  test('conflicts add _2, _3', () {
    final taken = {'2026-01-02_0304_sen.m4a', '2026-01-02_0304_sen_2.m4a'};
    final n = buildAudioFileName(DateTime(2026, 1, 2, 3, 4), 'Sen', taken: taken.contains);
    expect(n, '2026-01-02_0304_sen_3.m4a');
  });
}
