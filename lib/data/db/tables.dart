import 'package:drift/drift.dart';

/// State of the transcript of an entry (two-tier transcription).
enum TranscriptState { none, fast, quality, queuedQuality, failed }

class Categories extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().unique()();
  TextColumn get colorHex => text().withDefault(const Constant('#8E2DE2'))();
}

class Entries extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text().withDefault(const Constant(''))();
  // Dart name `body`: a getter called `text` would shadow the `text()` builder.
  TextColumn get body => text().named('text').withDefault(const Constant(''))();

  /// Relative file name in Music/Lucid, never an absolute path.
  TextColumn get audioFileName => text().nullable()();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();

  /// Waveform peaks (one byte per bucket, 0..255).
  BlobColumn get peaks => blob().nullable()();
  IntColumn get transcriptState => intEnum<TranscriptState>().withDefault(const Constant(0))();
  TextColumn get transcriptError => text().nullable()();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  BoolColumn get isEdited => boolean().withDefault(const Constant(false))();

  /// Set by the legacy importer when the audio file could not be found.
  BoolColumn get audioMissing =>
      boolean().withDefault(const Constant(false))();
}

class Commands extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text()();

  /// JSON list of trigger phrases.
  TextColumn get inputs => text().withDefault(const Constant('[]'))();
  TextColumn get output => text().withDefault(const Constant(''))();
  BoolColumn get isEnabled => boolean().withDefault(const Constant(true))();
  BoolColumn get isCaseSensitive =>
      boolean().withDefault(const Constant(false))();
}
