import 'dart:io';
import 'dart:typed_data';

import 'package:lucid/features/transcription/segmenter.dart';

/// A 16-bit PCM mono WAV file read in pieces, never whole. The decoder
/// channel writes these at 16 kHz; the model reads one segment at a time.
class PcmWav {
  PcmWav._(this.path, this.sampleRate, this.dataOffset, this.totalSamples);

  final String path;
  final int sampleRate;

  /// Byte offset of the first sample.
  final int dataOffset;
  final int totalSamples;

  Duration get duration =>
      Duration(microseconds: totalSamples * 1000000 ~/ sampleRate);

  /// Reads the header. Throws [FormatException] for anything that is not
  /// 16-bit PCM mono.
  static PcmWav open(String path) {
    final raf = File(path).openSync();
    try {
      final fileLength = raf.lengthSync();
      final head = raf.readSync(12);
      if (head.length < 12 ||
          String.fromCharCodes(head.sublist(0, 4)) != 'RIFF' ||
          String.fromCharCodes(head.sublist(8, 12)) != 'WAVE') {
        throw const FormatException('wav_not_riff');
      }
      int? rate;
      int? channels;
      int? bits;
      var pos = 12;
      while (pos + 8 <= fileLength) {
        raf.setPositionSync(pos);
        final h = raf.readSync(8);
        if (h.length < 8) break;
        final id = String.fromCharCodes(h.sublist(0, 4));
        final size = ByteData.sublistView(h).getUint32(4, Endian.little);
        if (id == 'fmt ') {
          final fmt = ByteData.sublistView(raf.readSync(16));
          if (fmt.lengthInBytes < 16) throw const FormatException('wav_bad_fmt');
          final tag = fmt.getUint16(0, Endian.little);
          channels = fmt.getUint16(2, Endian.little);
          rate = fmt.getUint32(4, Endian.little);
          bits = fmt.getUint16(14, Endian.little);
          if (tag != 1 && tag != 0xFFFE) throw const FormatException('wav_not_pcm');
        } else if (id == 'data') {
          if (rate == null || channels != 1 || bits != 16) {
            throw const FormatException('wav_not_pcm16_mono');
          }
          final start = pos + 8;
          final available = fileLength - start;
          final len = (size == 0 || size == 0xFFFFFFFF || size > available)
              ? available
              : size;
          return PcmWav._(path, rate, start, len ~/ 2);
        }
        pos += 8 + size + (size & 1);
      }
      throw const FormatException('wav_no_data');
    } finally {
      raf.closeSync();
    }
  }

  /// Samples `[start, end)` as floats in -1..1.
  Float32List readSamples(int start, int end) {
    final s = start.clamp(0, totalSamples);
    final e = end.clamp(s, totalSamples);
    final raf = File(path).openSync();
    try {
      raf.setPositionSync(dataOffset + s * 2);
      final bytes = raf.readSync((e - s) * 2);
      final data = ByteData.sublistView(bytes);
      final n = bytes.length ~/ 2;
      final out = Float32List(n);
      for (var i = 0; i < n; i++) {
        out[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
      }
      return out;
    } finally {
      raf.closeSync();
    }
  }

  /// RMS level of every [frameMs] frame, read in blocks of a few seconds.
  List<double> frameLevels({int frameMs = 100}) {
    final frameSamples = sampleRate * frameMs ~/ 1000;
    final frameBytes = frameSamples * 2;
    const framesPerBlock = 50;
    final levels = <double>[];
    final raf = File(path).openSync();
    try {
      raf.setPositionSync(dataOffset);
      var left = totalSamples * 2;
      while (left > 0) {
        final want = left < frameBytes * framesPerBlock ? left : frameBytes * framesPerBlock;
        final block = raf.readSync(want);
        if (block.isEmpty) break;
        left -= block.length;
        for (var o = 0; o < block.length; o += frameBytes) {
          final len = (block.length - o) < frameBytes ? block.length - o : frameBytes;
          levels.add(rmsOfPcm16(block, o, len));
        }
      }
    } finally {
      raf.closeSync();
    }
    return levels;
  }
}

/// Writes 16-bit PCM mono [samples] as a WAV file (tests and tools).
void writePcm16Wav(String path, Int16List samples, {int sampleRate = 16000}) {
  final dataBytes = samples.length * 2;
  final b = ByteData(44 + dataBytes);
  void ascii(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  b.setUint32(4, 36 + dataBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, sampleRate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  b.setUint32(40, dataBytes, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    b.setInt16(44 + i * 2, samples[i], Endian.little);
  }
  File(path).writeAsBytesSync(b.buffer.asUint8List());
}
