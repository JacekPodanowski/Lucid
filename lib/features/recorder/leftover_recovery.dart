import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:lucid/core/transitions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/recorder/recorder_service.dart';
import 'package:lucid/features/transcription/transcription_service.dart';
import 'package:lucid/theme/app_theme.dart';

/// Bytes per second of the recorder's AAC stream (128 kbps), used to estimate
/// the length of a leftover without opening the audio.
const int kLeftoverBytesPerSecond = 16000;

/// Estimated length of a leftover recording of [bytes].
Duration estimateLeftoverDuration(int bytes) =>
    Duration(seconds: (bytes / kLeftoverBytesPerSecond).round().clamp(1, 24 * 3600));

/// Publishes [file] to Music/Lucid and creates the entry. The temp file is
/// deleted only after the published copy is verified (by [AudioStorage.publish])
/// and the entry is saved. Returns the entry id, or null (with the temp file
/// untouched) when anything failed.
Future<int?> recoverLeftover({
  required File file,
  required String title,
  required AudioStorage storage,
  required EntryRepository entries,
  DateTime? now,
}) async {
  try {
    final size = await file.length();
    final modified = await file.lastModified();
    final when = now ?? modified;
    final cleanTitle = title.trim().isEmpty ? 'Bez Tytułu' : title.trim();
    final published = await storage.publish(file.path, buildAudioFileName(when, cleanTitle));
    if (!published.isOk) {
      AppLog.error('RECOVERY', 'publish failed: ${published.error}', null);
      return null;
    }
    final id = await entries.save(
      EntriesCompanion.insert(
        title: Value(cleanTitle),
        audioFileName: Value(published.value!.fileName),
        durationMs: Value(estimateLeftoverDuration(size).inMilliseconds),
        createdAt: modified,
        transcriptState: const Value(TranscriptState.queuedQuality),
      ),
    );
    try {
      await file.delete();
    } catch (_) {}
    return id;
  } catch (e, st) {
    AppLog.error('RECOVERY', e, st);
    return null;
  }
}

/// Offers, one by one, to save or discard recordings that a crash left in the
/// temp folder. Nothing is ever deleted without the owner's choice, and
/// nothing happens while a recording is in progress.
Future<void> offerLeftoverRecovery(BuildContext context, WidgetRef ref) async {
  final recorder = ref.read(recorderServiceProvider);
  if (recorder.isRecording) return;
  final leftovers = await recorder.findLeftovers();
  for (final file in leftovers) {
    if (!context.mounted || recorder.isRecording) return;
    final size = await file.length();
    final when = await file.lastModified();
    if (!context.mounted) return;
    final choice = await showLucidDialog<_Choice>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _LeftoverDialog(when: when, length: estimateLeftoverDuration(size)),
    );
    if (!context.mounted) return;
    switch (choice) {
      case _Choice.save:
        final title = await showLucidDialog<String>(
          context: context,
          builder: (_) => const _TitleAsk(),
        );
        if (title == null) continue; // cancelled: the file stays for the next start
        final id = await recoverLeftover(
          file: file,
          title: title,
          storage: ref.read(audioStorageProvider),
          entries: ref.read(entryRepositoryV2Provider),
        );
        if (!context.mounted) return;
        if (id == null) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Nie udało się zapisać nagrania. Plik został zachowany.')));
        } else {
          unawaited(ref.read(transcriptionServiceProvider).onRecorded(id));
        }
      case _Choice.discard:
        final sure = await showLucidDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: AppTheme.surface,
            title: const Text('Odrzucić nagranie?'),
            content: const Text('Nagranie zostanie usunięte bezpowrotnie.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('ANULUJ')),
              TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('ODRZUĆ')),
            ],
          ),
        );
        if (sure == true) {
          try {
            await file.delete();
          } catch (_) {}
        }
      case _Choice.later:
      case null:
        break;
    }
  }
}

enum _Choice { save, discard, later }

class _LeftoverDialog extends StatelessWidget {
  const _LeftoverDialog({required this.when, required this.length});
  final DateTime when;
  final Duration length;

  @override
  Widget build(BuildContext context) {
    String two(int n) => n.toString().padLeft(2, '0');
    final date = '${two(when.day)}.${two(when.month)}.${when.year} ${two(when.hour)}:${two(when.minute)}';
    final len = '${two(length.inMinutes)}:${two(length.inSeconds.remainder(60))}';
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: const Text('Znaleziono niezapisane nagranie'),
      content: Text(
        '$date, około $len.\n\nAplikacja została zamknięta w trakcie nagrywania. '
        'Nagranie może być urwane.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, _Choice.later), child: const Text('PÓŹNIEJ')),
        TextButton(onPressed: () => Navigator.pop(context, _Choice.discard), child: const Text('ODRZUĆ')),
        TextButton(onPressed: () => Navigator.pop(context, _Choice.save), child: const Text('ZAPISZ')),
      ],
    );
  }
}

class _TitleAsk extends StatefulWidget {
  const _TitleAsk();

  @override
  State<_TitleAsk> createState() => _TitleAskState();
}

class _TitleAskState extends State<_TitleAsk> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: const Text('NADAJ TYTUŁ'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: 'np. Lot nad miastem'),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('ANULUJ')),
        TextButton(onPressed: () => Navigator.pop(context, _controller.text), child: const Text('ZAPISZ')),
      ],
    );
  }
}
