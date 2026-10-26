import 'package:flutter/services.dart';

/// Battery state for the quality-tier battery rule.
class PowerStatus {
  const PowerStatus({required this.charging, this.levelPercent, this.temperatureC});

  /// On a charger (USB, AC or wireless).
  final bool charging;
  final int? levelPercent;
  final double? temperatureC;
}

/// Result of decoding a recording to 16 kHz WAV.
class DecodeResult {
  const DecodeResult.ok() : error = null;
  const DecodeResult.fail(this.error);

  final String? error;
  bool get isOk => error == null;

  /// The file is gone or cannot be decoded: retrying will not help.
  bool get isPermanent =>
      error != null && (error!.startsWith('file_missing') || error!.startsWith('decode_'));
}

/// The Android pieces transcription needs. An interface so tests use a fake.
abstract class TranscriptionPlatform {
  /// Decodes [fileName] (in Music/Lucid) into a 16 kHz mono 16-bit WAV at [outPath].
  Future<DecodeResult> decodeToWav(String fileName, String outPath);

  /// Null when the state cannot be read.
  Future<PowerStatus?> powerStatus();

  /// The silent quality-run notification with a progress bar.
  Future<void> showProgress({
    required String title,
    required String text,
    required int done,
    required int total,
  });

  Future<void> cancelProgress();
}

/// Over the `lucid/transcription` channel of the `lucid_native` plugin, which
/// exists in the UI engine and in WorkManager background engines.
class AndroidTranscriptionPlatform implements TranscriptionPlatform {
  AndroidTranscriptionPlatform({MethodChannel? channel})
      : _ch = channel ?? const MethodChannel('lucid/transcription');

  final MethodChannel _ch;

  Future<Map<String, Object?>> _call(String method, [Map<String, Object?>? args]) async {
    try {
      final r = await _ch.invokeMethod<Map<Object?, Object?>>(method, args);
      if (r == null) return {'ok': false, 'error': 'no_response'};
      return r.map((k, v) => MapEntry(k.toString(), v));
    } on PlatformException catch (e) {
      return {'ok': false, 'error': e.message ?? e.code};
    } on MissingPluginException {
      return {'ok': false, 'error': 'not_supported'};
    } catch (e) {
      return {'ok': false, 'error': e.toString()};
    }
  }

  @override
  Future<DecodeResult> decodeToWav(String fileName, String outPath) async {
    final r = await _call('decodeToWav', {'fileName': fileName, 'outPath': outPath});
    return r['ok'] == true
        ? const DecodeResult.ok()
        : DecodeResult.fail((r['error'] as String?) ?? 'decode_failed');
  }

  @override
  Future<PowerStatus?> powerStatus() async {
    final r = await _call('powerStatus');
    if (r['ok'] != true) return null;
    return PowerStatus(
      charging: r['charging'] == true,
      levelPercent: (r['level'] as num?)?.toInt(),
      temperatureC: (r['temperatureC'] as num?)?.toDouble(),
    );
  }

  @override
  Future<void> showProgress({
    required String title,
    required String text,
    required int done,
    required int total,
  }) async {
    await _call('showProgress', {'title': title, 'text': text, 'done': done, 'total': total});
  }

  @override
  Future<void> cancelProgress() async {
    await _call('cancelProgress');
  }
}
