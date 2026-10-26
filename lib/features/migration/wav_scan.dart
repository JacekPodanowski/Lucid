import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../recorder/recorder_service.dart' show kPeakCount, normaliseAmplitude;

/// The WAV cannot be read as 16-bit PCM (damaged, other codec, no data).
class WavFormatException implements Exception {
  WavFormatException(this.message);
  final String message;
  @override
  String toString() => 'WavFormatException: $message';
}

/// What a streamed pass over a WAV file found.
class WavScan {
  const WavScan({
    required this.sampleRate,
    required this.channels,
    required this.durationMs,
    required this.peaks,
  });

  final int sampleRate;
  final int channels;
  final int durationMs;

  /// [kPeakCount] bytes, 0..255.
  final List<int> peaks;
}

const _chunk = 32 * 1024; // frames per read

/// Reads the header (any chunk order, 44-byte or extended headers, WAVE_FORMAT_EXTENSIBLE
/// with a PCM sub-format) and streams the 16-bit PCM data once to compute the duration
/// and [count] peaks. The file is never loaded whole. Throws [WavFormatException].
///
/// A peak is the mean absolute sample of an equal bucket (channels averaged), turned into
/// dBFS and mapped to 0..255 by [normaliseAmplitude], the same scale the recorder stores.
Future<WavScan> scanWav(File file, {int count = kPeakCount}) async {
  final raf = await file.open();
  try {
    final total = await raf.length();
    final head = await raf.read(12);
    if (head.length < 12 ||
        String.fromCharCodes(head.sublist(0, 4)) != 'RIFF' ||
        String.fromCharCodes(head.sublist(8, 12)) != 'WAVE') {
      throw WavFormatException('not_wav');
    }

    int? tag, channels, rate, bits;
    var dataStart = -1, dataLen = 0;
    var pos = 12;
    while (pos + 8 <= total) {
      await raf.setPosition(pos);
      final h = await raf.read(8);
      if (h.length < 8) break;
      final id = String.fromCharCodes(h.sublist(0, 4));
      final size = ByteData.sublistView(Uint8List.fromList(h)).getUint32(4, Endian.little);
      if (id == 'fmt ') {
        if (size < 16) throw WavFormatException('bad_fmt');
        final f = Uint8List.fromList(await raf.read(math.min(size, 40)));
        if (f.length < 16) throw WavFormatException('bad_fmt');
        final b = ByteData.sublistView(f);
        tag = b.getUint16(0, Endian.little);
        channels = b.getUint16(2, Endian.little);
        rate = b.getUint32(4, Endian.little);
        bits = b.getUint16(14, Endian.little);
        if (tag == 0xFFFE && f.length >= 26) tag = b.getUint16(24, Endian.little);
      } else if (id == 'data') {
        dataStart = pos + 8;
        dataLen = size;
        final remaining = total - dataStart;
        // Streams written without a final size have 0 or 0xFFFFFFFF; cut short files too.
        if (size == 0 || size == 0xFFFFFFFF || size > remaining) dataLen = remaining;
        break;
      }
      pos += 8 + size + (size & 1);
    }

    if (tag == null) throw WavFormatException('no_fmt');
    if (tag != 1 || bits != 16) throw WavFormatException('not_pcm16');
    if (channels == null || channels < 1 || channels > 8) throw WavFormatException('bad_channels');
    if (rate == null || rate < 1000) throw WavFormatException('bad_rate');
    if (dataStart < 0) throw WavFormatException('no_data');

    final align = channels * 2;
    final frames = dataLen ~/ align;
    if (frames <= 0) throw WavFormatException('empty');

    final sums = List<double>.filled(count, 0);
    final counts = List<int>.filled(count, 0);
    await raf.setPosition(dataStart);
    var frame = 0;
    while (frame < frames) {
      final want = math.min(_chunk, frames - frame) * align;
      final bytes = await raf.read(want);
      if (bytes.isEmpty) break; // file shorter than it claimed
      final usable = bytes.length ~/ align;
      if (usable == 0) break; // the file ends inside a frame
      final rem = bytes.length - usable * align;
      if (rem > 0) await raf.setPosition(await raf.position() - rem);
      final bd = ByteData.sublistView(Uint8List.fromList(bytes));
      for (var i = 0; i < usable; i++) {
        var acc = 0;
        for (var c = 0; c < channels; c++) {
          acc += bd.getInt16(i * align + c * 2, Endian.little).abs();
        }
        final bucket = ((frame + i) * count) ~/ frames;
        sums[bucket] += acc / channels;
        counts[bucket]++;
      }
      frame += usable;
    }
    if (frame == 0) throw WavFormatException('empty');

    // Buckets with no frame (fewer frames than buckets) repeat the neighbour.
    final peaks = List<int>.filled(count, 0);
    int? last;
    for (var i = 0; i < count; i++) {
      if (counts[i] > 0) {
        final level = (sums[i] / counts[i]) / 32768.0;
        final db = level <= 0 ? double.negativeInfinity : 20 * math.log(level) / math.ln10;
        last = normaliseAmplitude(db);
        peaks[i] = last;
      } else if (last != null) {
        peaks[i] = last;
      }
    }
    // Leading empty buckets copy the first filled one.
    final first = counts.indexWhere((c) => c > 0);
    for (var i = 0; i < first; i++) {
      peaks[i] = peaks[first];
    }

    return WavScan(
      sampleRate: rate,
      channels: channels,
      durationMs: (frames * 1000) ~/ rate,
      peaks: peaks,
    );
  } finally {
    await raf.close();
  }
}
