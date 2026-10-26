/// Reads the legacy backup JSON (format versions 1-3, written by the old Isar
/// app). Pure Dart with no Flutter imports, so `dart run tools/...` can use it.
library;

/// `lucid_<epoch ms>.wav` (or `.m4a`): the number is the real recording time.
final _epochName = RegExp(r'^lucid_(\d{10,16})\.[A-Za-z0-9]+$');

/// Recording time from an audio file name, or null when the name has no epoch.
DateTime? epochFromAudioName(String fileName) {
  final m = _epochName.firstMatch(fileName);
  if (m == null) return null;
  return DateTime.fromMillisecondsSinceEpoch(int.parse(m.group(1)!), isUtc: true);
}

/// Last path segment, for both `/` and `\` separators (`audio/lucid_1.wav`).
String baseNameOf(String path) => path.split(RegExp(r'[\\/]')).last;

/// One old entry, mapped to the names of the new database.
class LegacyEntry {
  LegacyEntry({
    required this.title,
    required this.text,
    required this.audioName,
    required this.createdAt,
    required this.durationMs,
    required this.category,
    required this.color,
    required this.favorite,
    required this.isTranscribed,
    required this.isEdited,
    required this.timeFromAudioName,
  });

  final String title;

  /// Old `content`.
  final String text;

  /// File name only (`lucid_<ms>.wav`), null when the entry had no audio.
  final String? audioName;

  /// UTC. Taken from the epoch in [audioName] when it has one (the old zips
  /// stored local times that are 5-6 h off, the file name is right).
  final DateTime createdAt;
  final bool timeFromAudioName;

  final int durationMs;
  final String? category;
  final String? color;
  final bool favorite;
  final bool isTranscribed;
  final bool isEdited;

  /// Same entry in another backup: by audio name when there is one, else by
  /// the time (whole seconds, the database precision) and title.
  String get dedupeKey => audioName != null
      ? 'a\u0000$audioName'
      : 't\u0000${createdAt.millisecondsSinceEpoch ~/ 1000}\u0000$title';
}

class LegacyCategory {
  const LegacyCategory(this.name, this.color);
  final String name;
  final String? color;
}

/// A parsed legacy backup. Commands keep their old map shape.
class LegacyBackup {
  const LegacyBackup({
    required this.version,
    required this.entries,
    required this.badEntries,
    required this.categories,
    required this.commands,
  });

  /// 1 for a bare list, else the `version` field (2 or 3).
  final int version;
  final List<LegacyEntry> entries;

  /// Entries that were not maps or had no usable time.
  final int badEntries;
  final List<LegacyCategory> categories;
  final List<Map<String, Object?>> commands;
}

/// Parses decoded `data.json`. Throws [FormatException] when the JSON is not a
/// legacy backup (also when it is already the new `lucid-backup` format).
LegacyBackup parseLegacyBackup(Object? decoded) {
  final List<Object?> rawEntries;
  var rawCategories = const <Object?>[];
  var rawCommands = const <Object?>[];
  int version;
  if (decoded is List) {
    version = 1;
    rawEntries = decoded;
  } else if (decoded is Map && decoded['entries'] is List && !decoded.containsKey('format')) {
    version = (decoded['version'] as num?)?.toInt() ?? 2;
    rawEntries = decoded['entries'] as List;
    rawCategories = decoded['categories'] as List? ?? const [];
    rawCommands = decoded['commands'] as List? ?? const [];
  } else {
    throw const FormatException('not_a_legacy_backup');
  }

  final entries = <LegacyEntry>[];
  var bad = 0;
  for (final raw in rawEntries) {
    LegacyEntry? e;
    if (raw is Map) {
      try {
        e = _entryFrom(raw.cast<String, Object?>());
      } on TypeError {
        e = null; // a field of the wrong type: counted as bad
      }
    }
    if (e == null) {
      bad++;
    } else {
      entries.add(e);
    }
  }

  final categories = <LegacyCategory>[
    for (final c in rawCategories)
      if (c is Map && c['name'] is String)
        LegacyCategory(c['name'] as String, c['color'] as String?),
  ];
  final commands = <Map<String, Object?>>[
    for (final c in rawCommands)
      if (c is Map && c['title'] is String) c.cast<String, Object?>(),
  ];
  return LegacyBackup(
    version: version,
    entries: entries,
    badEntries: bad,
    categories: categories,
    commands: commands,
  );
}

LegacyEntry? _entryFrom(Map<String, Object?> m) {
  final ts = m['timestamp'];
  final parsed = ts is String ? DateTime.tryParse(ts) : null;
  final rawAudio = m['audioPath'] as String?;
  final audioName =
      rawAudio == null || rawAudio.isEmpty ? null : baseNameOf(rawAudio);
  final fromName = audioName == null ? null : epochFromAudioName(audioName);
  // Old timestamps are local time without a zone: DateTime.parse reads them as local.
  final created = fromName ?? parsed?.toUtc();
  if (created == null) return null;
  final seconds = m['durationSeconds'];
  return LegacyEntry(
    title: m['title'] as String? ?? '',
    text: m['content'] as String? ?? '',
    audioName: audioName,
    createdAt: created,
    timeFromAudioName: fromName != null,
    durationMs: seconds is num ? (seconds * 1000).round() : 0,
    category: m['category'] as String?,
    color: m['color'] as String?,
    favorite: m['favorite'] as bool? ?? false,
    isTranscribed: m['isTranscribed'] as bool? ?? false,
    isEdited: m['isEdited'] as bool? ?? false,
  );
}
