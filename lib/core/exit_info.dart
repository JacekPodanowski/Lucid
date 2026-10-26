import 'dart:io';

import 'package:flutter/services.dart';
import 'package:lucid/core/log.dart';

/// One earlier end of the app process (Android `ApplicationExitInfo`).
class ExitRecord {
  const ExitRecord({
    required this.timestamp,
    required this.reason,
    this.description = '',
    this.rssKb = 0,
  });

  factory ExitRecord.fromMap(Map<Object?, Object?> m) => ExitRecord(
    timestamp: (m['timestamp'] as num?)?.toInt() ?? 0,
    reason: (m['reason'] as String?) ?? 'UNKNOWN',
    description: (m['description'] as String?) ?? '',
    rssKb: (m['rssKb'] as num?)?.toInt() ?? 0,
  );

  final int timestamp;
  final String reason;
  final String description;
  final int rssKb;

  /// Normal ends: the user swiped the app away or the app quit itself.
  bool get isNormal =>
      reason == 'USER_REQUESTED' ||
      reason == 'USER_STOPPED' ||
      reason == 'EXIT_SELF';
}

const MethodChannel _channel = MethodChannel('lucid/exitinfo');

Future<List<ExitRecord>> _platformExits() async {
  final raw = await _channel.invokeListMethod<Map<Object?, Object?>>(
    'lastExits',
  );
  return [
    for (final m in raw ?? const <Map<Object?, Object?>>[])
      ExitRecord.fromMap(m),
  ];
}

/// Writes the exit reason of earlier runs that were not logged yet: abnormal
/// ones (crash, ANR, killed for memory...) to the crash log, normal ones to
/// the normal log only. The newest timestamp already logged is kept in
/// `lucid_exit_seen` next to the logs, so each exit is written once. Never
/// throws; returns how many exits were new. [fetch] is for tests.
Future<int> logPreviousExits({
  Future<List<ExitRecord>> Function()? fetch,
  required Directory directory,
}) async {
  try {
    final records = await (fetch ?? _platformExits)();
    final seenFile = File(
      '${directory.path}${Platform.pathSeparator}lucid_exit_seen',
    );
    var seen = 0;
    if (await seenFile.exists()) {
      seen = int.tryParse((await seenFile.readAsString()).trim()) ?? 0;
    }
    final fresh = records.where((r) => r.timestamp > seen).toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    for (final r in fresh) {
      final when = DateTime.fromMillisecondsSinceEpoch(
        r.timestamp,
      ).toIso8601String();
      final text =
          'previous run ended ${r.reason} at $when rss=${r.rssKb ~/ 1024}MB '
          '${r.description}';
      AppLog.info('EXIT', text);
      if (!r.isNormal) AppLog.crash('EXIT', text);
    }
    if (fresh.isNotEmpty) {
      await seenFile.writeAsString('${fresh.last.timestamp}');
    }
    return fresh.length;
  } catch (_) {
    return 0;
  }
}
