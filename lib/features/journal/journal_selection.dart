import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show HapticFeedback, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/core/ios_audio_storage.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/journal/journal_screen.dart'
    show journalCategoriesProvider, kDefaultCategoryColor;
import 'package:lucid/features/journal/player_service.dart';

/// NOTE Sonnet 12 (T-57): multi-select mode of the journal. The set holds
/// entry ids only, so it survives stream refreshes and paging; the mode is on
/// while the set is not empty.
class JournalSelection extends StateNotifier<Set<int>> {
  JournalSelection() : super(const {});

  /// Adds or removes [id]; the mode ends when the last one is removed.
  void toggle(int id) {
    final next = {...state};
    if (!next.remove(id)) next.add(id);
    state = next;
  }

  void start(int id) => state = {id};

  void selectAll(Iterable<int> ids) => state = {...state, ...ids};

  void clear() {
    if (state.isNotEmpty) state = const {};
  }
}

final journalSelectionProvider =
    StateNotifierProvider<JournalSelection, Set<int>>(
      (ref) => JournalSelection(),
    );

/// Shares many audio files in one chooser. Interface so tests can fake it.
abstract class BulkShare {
  /// Shares the files; returns how many were shared (missing ones are skipped
  /// by the caller before this is called). Throws nothing: false on failure.
  Future<bool> shareFiles(List<String> fileNames);
}

/// Android: one `ACTION_SEND_MULTIPLE` with `content://` URIs from MediaStore.
/// Nothing is copied, read into memory or moved; the originals stay untouched.
class AndroidBulkShare implements BulkShare {
  const AndroidBulkShare();

  @override
  Future<bool> shareFiles(List<String> fileNames) async {
    try {
      final r = await const MethodChannel('lucid/storage')
          .invokeMethod<Map<Object?, Object?>>('shareMany', {
            'fileNames': fileNames,
          });
      return r?['ok'] == true;
    } catch (e, s) {
      AppLog.error('JOURNAL', e, s);
      return false;
    }
  }
}

/// iOS: one share sheet with the files from Documents/Lucid.
class IosBulkShare implements BulkShare {
  @override
  Future<bool> shareFiles(List<String> fileNames) async {
    try {
      return await IosAudioStorage().shareMany(fileNames);
    } catch (e, s) {
      AppLog.error('JOURNAL', e, s);
      return false;
    }
  }
}

final bulkShareProvider = Provider<BulkShare>(
  (ref) => Platform.isIOS ? IosBulkShare() : const AndroidBulkShare(),
);

/// Back button: closes the selection mode first. True when it did, so the
/// caller must not go back further.
bool closeJournalSelection(WidgetRef ref) {
  if (ref.read(journalSelectionProvider).isEmpty) return false;
  ref.read(journalSelectionProvider.notifier).clear();
  return true;
}

/// Long press on a tile: starts the mode with that tile selected.
void startJournalSelection(WidgetRef ref, int id) {
  HapticFeedback.mediumImpact();
  ref.read(journalSelectionProvider.notifier).start(id);
}

void toggleJournalSelection(WidgetRef ref, int id) {
  HapticFeedback.selectionClick();
  ref.read(journalSelectionProvider.notifier).toggle(id);
}

/// "1 wpis", "2 wpisy", "5 wpisów", "22 wpisy", "12 wpisów".
String entriesCountText(int n) {
  final mod10 = n % 10;
  final mod100 = n % 100;
  final word = n == 1
      ? 'wpis'
      : (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14))
      ? 'wpisy'
      : 'wpisów';
  return '$n $word';
}

/// Bottom sheet with the categories; applies the pick to every selected entry
/// in one transaction. Leaves the mode afterwards.
Future<void> changeSelectedCategory(BuildContext context, WidgetRef ref) async {
  final ids = ref.read(journalSelectionProvider);
  if (ids.isEmpty) return;
  final categories =
      ref.read(journalCategoriesProvider).valueOrNull ?? const <Category>[];
  final messenger = ScaffoldMessenger.maybeOf(context);
  // -1 = uncategorised, null = dismissed.
  final picked = await showLucidSheet<int>(
    context: context,
    backgroundColor: AppTheme.surface,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheet).height * 0.7,
        ),
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                'Zmień kategorię (${entriesCountText(ids.length)})',
                style: Theme.of(sheet).textTheme.titleMedium,
              ),
            ),
            for (final c in categories)
              ListTile(
                leading: CircleAvatar(
                  radius: 8,
                  backgroundColor: _color(c.colorHex),
                ),
                title: Text(c.name),
                onTap: () => Navigator.of(sheet).pop(c.id),
              ),
            ListTile(
              leading: const CircleAvatar(
                radius: 8,
                backgroundColor: AppTheme.textSecondary,
              ),
              title: const Text('Bez kategorii'),
              onTap: () => Navigator.of(sheet).pop(-1),
            ),
          ],
        ),
      ),
    ),
  );
  if (picked == null) return;
  try {
    await ref
        .read(entryRepositoryV2Provider)
        .setCategoryMany(ids, picked == -1 ? null : picked);
    ref.read(journalSelectionProvider.notifier).clear();
    messenger?.showSnackBar(
      SnackBar(content: Text('Zmieniono kategorię (${ids.length})')),
    );
  } catch (e, s) {
    AppLog.error('JOURNAL', e, s);
    messenger?.showSnackBar(
      const SnackBar(content: Text('Nie udało się zmienić kategorii')),
    );
  }
}

/// "Udostępnij": shares the audio files of the selected entries at once.
/// Entries without a playable file are skipped and counted in the snackbar.
/// Data is never changed.
Future<void> shareSelected(BuildContext context, WidgetRef ref) async {
  final ids = ref.read(journalSelectionProvider);
  if (ids.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final repo = ref.read(entryRepositoryV2Provider);
  final storage = ref.read(audioStorageProvider);
  final names = <String>{};
  var skipped = 0;
  try {
    // One entry at a time: no list of rows with peaks is held.
    for (final id in ids) {
      final e = await repo.getEntry(id);
      final name = e?.audioFileName;
      if (e == null || name == null || e.audioMissing) {
        skipped++;
      } else if (await storage.resolve(name) == null) {
        skipped++;
      } else {
        names.add(name);
      }
    }
  } catch (e, s) {
    AppLog.error('JOURNAL', e, s);
    messenger?.showSnackBar(
      const SnackBar(content: Text('Nie udało się udostępnić plików')),
    );
    return;
  }
  if (names.isEmpty) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text('Brak plików do udostępnienia (pominięto: $skipped)'),
      ),
    );
    return;
  }
  final ok = await ref.read(bulkShareProvider).shareFiles(names.toList());
  messenger?.showSnackBar(
    SnackBar(
      content: Text(
        !ok
            ? 'Nie udało się udostępnić plików'
            : skipped == 0
            ? 'Udostępniono pliki: ${names.length}'
            : 'Udostępniono pliki: ${names.length}, pominięto: $skipped (brak pliku)',
      ),
    ),
  );
}

/// Asks, then deletes every selected entry in one transaction and afterwards
/// the audio files nothing else uses. Cancel or tap outside deletes nothing.
Future<void> deleteSelected(BuildContext context, WidgetRef ref) async {
  final ids = ref.read(journalSelectionProvider);
  if (ids.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final confirmed = await showLucidDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text('Usunąć ${entriesCountText(ids.length)}?'),
      content: const Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Zaznaczone wpisy znikną z dziennika razem z tekstem.'),
          SizedBox(height: 8),
          Text(
            'Pliki nagrań tych wpisów też zostaną usunięte z Music/Lucid '
            '(poza plikami, których używa inny wpis). '
            'Tej operacji nie można cofnąć.',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(false),
          child: const Text('ANULUJ', style: TextStyle(color: Colors.white60)),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(true),
          child: const Text('USUŃ', style: TextStyle(color: Colors.redAccent)),
        ),
      ],
    ),
  );
  if (confirmed != true) return;

  final player = ref.read(playerServiceProvider);
  if (player.currentEntryId != null &&
      ids.any((id) => id.toString() == player.currentEntryId)) {
    await ref.read(playerServiceProvider.notifier).stop();
  }
  final List<String> files;
  try {
    files = await ref.read(entryRepositoryV2Provider).deleteMany(ids);
  } catch (e, s) {
    // The transaction rolled back: nothing was deleted, nothing to clean up.
    AppLog.error('JOURNAL', e, s);
    messenger?.showSnackBar(
      const SnackBar(content: Text('Nie udało się usunąć wpisów')),
    );
    return;
  }
  ref.read(journalSelectionProvider.notifier).clear();
  var failed = 0;
  final storage = ref.read(audioStorageProvider);
  for (final name in files) {
    try {
      final result = await storage.delete(name);
      if (!result.isOk) failed++;
    } catch (e, s) {
      AppLog.error('JOURNAL', e, s);
      failed++;
    }
  }
  messenger?.showSnackBar(
    SnackBar(
      content: Text(
        failed == 0
            ? 'Usunięto: ${entriesCountText(ids.length)}'
            : 'Wpisy usunięte, ale nie udało się usunąć plików ($failed)',
      ),
    ),
  );
}

Color _color(String hex) {
  try {
    return Color(int.parse(hex.replaceFirst('#', '0xFF')));
  } catch (_) {
    return kDefaultCategoryColor;
  }
}
