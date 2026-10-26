import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/features/journal/model_banner.dart';
import 'package:lucid/features/journal/transcribing_indicator.dart';
import 'package:lucid/features/transcription/transcription_service.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/journal/entry_card.dart';
import 'package:lucid/features/journal/entry_text_actions.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/player_service.dart';
import 'package:lucid/features/transcription/transcription_config.dart'
    show hasQualityTier;

/// One entry, live from the database. Reads one row; never touches audio.
final entryDetailProvider = StreamProvider.autoDispose.family<Entry?, int>(
  (ref, id) => ref.watch(entryRepositoryV2Provider).watchEntry(id),
);

/// Opens the detail screen of entry [id]. Used by every list (journal,
/// calendar, search) when a card body is tapped.
void openEntryDetail(BuildContext context, int id) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => EntryDetailScreen(entryId: id)),
  );
}

/// The full entry: title, date, tier, category, audio actions and text.
/// Title, text and category save at once; the audio file is only touched by
/// the explicit actions (open, share, link) and by delete with its own confirm.
class EntryDetailScreen extends ConsumerWidget {
  const EntryDetailScreen({super.key, required this.entryId});

  final int entryId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entry = ref.watch(entryDetailProvider(entryId));
    final current = entry.valueOrNull;

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Wróć',
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          if (current != null) ...[
            // Order (owner, 2026-10-16): music, share, heart, delete.
            if (current.audioFileName != null || current.audioMissing)
              IconButton(
                tooltip: 'Plik nagrania',
                icon: Icon(
                  Icons.music_note_rounded,
                  color: current.audioMissing
                      ? Colors.orangeAccent
                      : AppTheme.textPrimary,
                ),
                onPressed: () => _fileActions(context, ref, current),
              ),
            if (current.audioFileName != null)
              IconButton(
                tooltip: 'Udostępnij nagranie',
                icon: const Icon(Icons.ios_share_rounded),
                onPressed: () => _runAudio(
                  context,
                  () => ref
                      .read(audioStorageProvider)
                      .share(current.audioFileName!),
                  'Nie udało się udostępnić pliku',
                ),
              ),
            IconButton(
              tooltip: current.isFavorite
                  ? 'Usuń z ulubionych'
                  : 'Dodaj do ulubionych',
              icon: Icon(
                current.isFavorite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                color: current.isFavorite
                    ? kAccentPurple
                    : AppTheme.textPrimary,
              ),
              onPressed: () => _toggleFavorite(ref, current),
            ),
            IconButton(
              tooltip: 'Usuń',
              icon: const Icon(
                Icons.delete_outline_rounded,
                color: Colors.redAccent,
              ),
              onPressed: () => _confirmDelete(context, ref, current),
            ),
          ],
        ],
      ),
      body: entry.when(
        data: (e) => e == null
            ? const _Message('Nie znaleziono tego wpisu.')
            : _DetailBody(entry: e),
        loading: () => const SizedBox.shrink(),
        error: (error, stack) {
          AppLog.error('DETAIL', error, stack);
          return const _Message('Nie udało się wczytać wpisu.');
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppTheme.textSecondary),
        ),
      ),
    );
  }
}

class _DetailBody extends ConsumerWidget {
  const _DetailBody({required this.entry});

  final Entry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final categories =
        ref.watch(journalCategoriesProvider).valueOrNull ?? const <Category>[];
    Category? category;
    for (final c in categories) {
      if (c.id == entry.categoryId) {
        category = c;
        break;
      }
    }
    final color = category == null
        ? kDefaultCategoryColor
        : _colorOf(category.colorHex);
    final title = entry.title.trim();
    final body = entry.body.trim();
    final date = DateFormat(
      'EEEE, d MMMM yyyy, HH:mm',
      'pl_PL',
    ).format(entry.createdAt);
    final tier = _tierOf(entry.transcriptState, theme);
    final isAudio = entry.audioFileName != null || entry.audioMissing;

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => _editTitle(context, ref, entry),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                title.isEmpty ? 'Bez tytułu' : title,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                  color: title.isEmpty
                      ? AppTheme.textSecondary
                      : entry.isFavorite
                      ? color
                      : AppTheme.textPrimary,
                  shadows: entry.isFavorite && title.isNotEmpty
                      ? [Shadow(color: color.withValues(alpha: .7), blurRadius: 12)]
                      : null,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            date,
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppTheme.textSecondary,
            ),
          ),
          if (tier != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(tier.icon, size: 16, color: tier.color),
                const SizedBox(width: 6),
                Text(
                  tier.text,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ],
          InkWell(
            onTap: () => _pickCategory(context, ref, entry, categories),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'KATEGORIA: ${category?.name.toUpperCase() ?? 'BEZ KATEGORII'}',
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.bold,
                    fontSize: 10,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 32),
          if (isAudio) ...[
            _AudioSection(entry: entry, color: color),
            const SizedBox(height: 32),
          ],
          Row(
            children: [
              const Text(
                'TEKST',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  letterSpacing: 2,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (entry.isEdited) ...[
                const SizedBox(width: 8),
                const EditedTag(),
              ],
              const Spacer(),
              if (entryHasText(entry)) ...[
                IconButton(
                  tooltip: 'Kopiuj tekst',
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () => copyEntryText(context, entry),
                ),
                IconButton(
                  tooltip: 'Udostępnij tekst',
                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                  onPressed: () => shareEntryText(context, entry),
                ),
              ],
              TextButton.icon(
                onPressed: () => _editBody(context, ref, entry),
                icon: const Icon(Icons.edit_rounded, size: 14),
                label: const Text('Edytuj'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TranscribingBuilder(
            entry: entry,
            builder: (context, transcribing) => AnimatedSwitcher(
              duration: motionDuration(context),
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topLeft,
                children: [...previous, ?current],
              ),
              child: transcribing && body.isEmpty
                  ? const TranscribingIndicator(
                      key: ValueKey('transcribing'),
                      lines: 3,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 14,
                      ),
                    )
                  : SelectableText(
                      body.isEmpty
                          ? 'Brak tekstu. Dotknij „Edytuj”, aby dopisać.'
                          : body,
                      key: const ValueKey('text'),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontSize: 16,
                        height: 1.6,
                        color: body.isEmpty
                            ? AppTheme.textSecondary
                            : AppTheme.textPrimary,
                      ),
                    ),
            ),
          ),
          if (isAudio && body.isEmpty)
            ValueListenableBuilder<bool?>(
              valueListenable: ref.watch(fastModelReadyProvider),
              builder: (context, ready, _) => ready == false
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: OutlinedButton.icon(
                          onPressed: () => openModelSettings(context),
                          icon: const Icon(Icons.download_rounded, size: 18),
                          label: const Text('Pobierz model'),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          const SizedBox(height: 100),
        ],
      ),
    );
  }
}

/// Waveform, play button and the three audio actions. Opening this section
/// draws the stored peaks only; the file is resolved when play is tapped.
class _AudioSection extends ConsumerWidget {
  const _AudioSection({required this.entry, required this.color});

  final Entry entry;
  final Color color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final id = entry.id.toString();
    final playback = ref.watch(
      playerServiceProvider.select((s) => EntryTile.playbackOf(s, id)),
    );
    final player = ref.read(playerServiceProvider.notifier);
    final speed = ref.watch(
      playerServiceProvider.select(
        (s) => s.currentEntryId == id ? s.speed : 1.0,
      ),
    );
    final unavailable =
        entry.audioMissing || playback == CardPlayback.fileMissing;
    final failed = !unavailable && playback == CardPlayback.failed;
    final showPosition =
        playback == CardPlayback.playing || playback == CardPlayback.paused;
    final duration = Duration(milliseconds: entry.durationMs);

    final String? status = unavailable
        ? 'Plik niedostępny'
        : failed
        ? playbackErrorText
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: EntryWaveform(
                height: 80,
                peaks: entry.peaks,
                color: color,
                duration: duration,
                position: showPosition ? player.position : null,
                // Tap or drag picks the point in time (T-37).
                onSeek: unavailable || playback == CardPlayback.loading
                    ? null
                    : (fraction, live) =>
                          seekEntryTo(ref, entry, fraction, live: live),
              ),
            ),
            const SizedBox(width: 16),
            IconButton(
              tooltip: playback == CardPlayback.playing ? 'Pauza' : 'Odtwórz',
              onPressed: unavailable || playback == CardPlayback.loading
                  ? null
                  : () => _togglePlay(ref, entry, playback),
              icon: Icon(
                playback == CardPlayback.playing
                    ? Icons.pause_rounded
                    : playback == CardPlayback.loading
                    ? Icons.more_horiz_rounded
                    : Icons.play_arrow_rounded,
                size: 32,
              ),
              style: IconButton.styleFrom(
                backgroundColor: color.withValues(alpha: 0.2),
                foregroundColor: color,
                fixedSize: const Size(56, 56),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            ValueListenableBuilder<Duration>(
              valueListenable: player.position,
              builder: (_, p, __) => Text(
                _formatDuration(showPosition ? p : Duration.zero),
                style: _timeStyle,
              ),
            ),
            const Spacer(),
            Text(_formatDuration(duration), style: _timeStyle),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TextButton(
              onPressed: showPosition ? () => player.skip(-skipStep) : null,
              child: const Text('-10 s'),
            ),
            const SizedBox(width: 8),
            ActionChip(
              tooltip: 'Prędkość odtwarzania',
              label: Text(_speedLabel(speed)),
              onPressed: showPosition ? player.cycleSpeed : null,
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: showPosition ? () => player.skip(skipStep) : null,
              child: const Text('+10 s'),
            ),
          ],
        ),
        if (status != null) ...[
          const SizedBox(height: 8),
          Text(
            status,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }

  static const TextStyle _timeStyle = TextStyle(
    color: AppTheme.textSecondary,
    fontSize: 12,
    fontWeight: FontWeight.bold,
  );
}

/// The music-note button: asks what to do with the recording file.
Future<void> _fileActions(
  BuildContext context,
  WidgetRef ref,
  Entry entry,
) async {
  final name = entry.audioFileName;
  final choice = await showLucidSheet<String>(
    context: context,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: Text(
                'CO ZROBIĆ Z PLIKIEM?',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  letterSpacing: 2,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.music_note_rounded),
              title: const Text('Otwórz plik'),
              enabled: name != null,
              onTap: () => Navigator.of(sheet).pop('open'),
            ),
            ListTile(
              leading: const Icon(Icons.music_note_rounded),
              title: const Text('Wskaż plik'),
              onTap: () => Navigator.of(sheet).pop('link'),
            ),
          ],
        ),
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  if (choice == 'open' && name != null) {
    await _runAudio(
      context,
      () => ref.read(audioStorageProvider).openExternal(name),
      'Nie udało się otworzyć pliku',
    );
  } else if (choice == 'link') {
    await _link(context, ref, entry.id);
  }
}

/// Plays or pauses the entry. The file is resolved only when a new source is
/// needed; a missing file reaches the player as null (state fileMissing).
Future<void> _togglePlay(
  WidgetRef ref,
  Entry entry,
  CardPlayback playback,
) async {
  final active =
      playback == CardPlayback.playing || playback == CardPlayback.paused;
  final name = entry.audioFileName;
  String? uri;
  if (!active) {
    uri = name == null
        ? null
        : await ref.read(audioStorageProvider).resolve(name);
  }
  await ref
      .read(playerServiceProvider.notifier)
      .toggle(entry.id.toString(), uri);
}

/// "Wskaż plik": links a picked file to the entry and clears the missing state.
Future<void> _link(BuildContext context, WidgetRef ref, int entryId) async {
  final result = await ref.read(audioStorageProvider).pickAndLink();
  if (!context.mounted) return;
  if (!result.isOk) {
    _snack(context, 'Nie udało się wskazać pliku');
    return;
  }
  final picked = result.value;
  if (picked == null) return; // cancelled
  final repo = ref.read(entryRepositoryV2Provider);
  final fresh = await repo.getEntry(entryId);
  if (fresh == null) return;
  await repo.save(
    fresh
        .copyWith(
          audioFileName: Value<String?>(picked.fileName),
          audioMissing: false,
        )
        .toCompanion(true),
  );
  // The player may still show the old "missing" state for this entry.
  await ref
      .read(playerServiceProvider.notifier)
      .clearErrorFor(entryId.toString());
}

Future<void> _runAudio(
  BuildContext context,
  Future<StorageResult<void>> Function() action,
  String failedText,
) async {
  final result = await action();
  if (!context.mounted || result.isOk) return;
  _snack(context, failedText);
}

Future<void> _toggleFavorite(WidgetRef ref, Entry entry) async {
  await ref
      .read(entryRepositoryV2Provider)
      .save(entry.copyWith(isFavorite: !entry.isFavorite).toCompanion(true));
}

Future<void> _editTitle(
  BuildContext context,
  WidgetRef ref,
  Entry entry,
) async {
  final text = await showLucidDialog<String>(
    context: context,
    builder: (_) => _TextEditDialog(
      label: 'Tytuł',
      initial: entry.title,
      multiline: false,
      autofocus: true, // the user just tapped the title
    ),
  );
  if (text == null || text.trim() == entry.title.trim()) return;
  // Only body edits set isEdited, so the quality transcription may still
  // replace the text after a title edit.
  await ref
      .read(entryRepositoryV2Provider)
      .save(entry.copyWith(title: text.trim()).toCompanion(true));
}

Future<void> _editBody(BuildContext context, WidgetRef ref, Entry entry) async {
  final text = await showLucidDialog<String>(
    context: context,
    builder: (_) =>
        _TextEditDialog(label: 'Tekst', initial: entry.body, multiline: true),
  );
  if (text == null || text == entry.body) return;
  await ref
      .read(entryRepositoryV2Provider)
      .save(entry.copyWith(body: text, isEdited: true).toCompanion(true));
}

Future<void> _pickCategory(
  BuildContext context,
  WidgetRef ref,
  Entry entry,
  List<Category> categories,
) async {
  final picked = await showLucidSheet<({int? id})>(
    context: context,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: Text(
                'WYBIERZ KATEGORIĘ',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  letterSpacing: 2,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            ListTile(
              title: const Text('Bez kategorii'),
              trailing: entry.categoryId == null
                  ? const Icon(Icons.check_rounded, color: kAccentPurple)
                  : null,
              onTap: () => Navigator.of(sheet).pop<({int? id})>((id: null)),
            ),
            for (final c in categories)
              ListTile(
                leading: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: _colorOf(c.colorHex),
                    shape: BoxShape.circle,
                  ),
                ),
                title: Text(c.name),
                trailing: c.id == entry.categoryId
                    ? const Icon(Icons.check_rounded, color: kAccentPurple)
                    : null,
                onTap: () => Navigator.of(sheet).pop<({int? id})>((id: c.id)),
              ),
          ],
        ),
      ),
    ),
  );
  if (picked == null) return; // dismissed
  await ref
      .read(entryRepositoryV2Provider)
      .save(
        entry.copyWith(categoryId: Value<int?>(picked.id)).toCompanion(true),
      );
}

/// Deletes the entry and, always, its audio file (owner, 2026-10-16: no
/// checkbox). The dialog says so.
Future<void> _confirmDelete(
  BuildContext context,
  WidgetRef ref,
  Entry entry,
) async {
  final hasFile = entry.audioFileName != null;
  final confirmed = await showLucidDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text(hasFile ? 'Usunąć nagranie?' : 'Usunąć wpis?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Wpis zniknie z dziennika razem z tekstem.'),
          if (hasFile) ...[
            const SizedBox(height: 8),
            const Text(
              'Plik nagrania zostanie usunięty z Music/Lucid. Tej operacji nie można cofnąć.',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
          ],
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
  if (confirmed != true || !context.mounted) return;

  final messenger = ScaffoldMessenger.maybeOf(context);
  final name = entry.audioFileName;
  if (ref.read(playerServiceProvider).currentEntryId == entry.id.toString()) {
    await ref.read(playerServiceProvider.notifier).stop();
  }
  final repo = ref.read(entryRepositoryV2Provider);
  await repo.delete(entry.id);
  // NOTE Sonnet 9 (T-50): the file stays when another entry still uses it.
  if (name != null && !await repo.audioInUse(name, exceptId: entry.id)) {
    final result = await ref.read(audioStorageProvider).delete(name);
    if (!result.isOk) {
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('Wpis usunięty, ale nie udało się usunąć pliku'),
        ),
      );
    }
  }
  if (context.mounted) Navigator.of(context).pop();
}

/// Single text field in a dialog. Owns its controller, so it is disposed
/// only after the dialog has closed.
class _TextEditDialog extends StatefulWidget {
  const _TextEditDialog({
    required this.label,
    required this.initial,
    required this.multiline,
    this.autofocus = false,
  });

  final String label;
  final String initial;
  final bool multiline;
  final bool autofocus;

  @override
  State<_TextEditDialog> createState() => _TextEditDialogState();
}

class _TextEditDialogState extends State<_TextEditDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Text(widget.label),
      content: TextField(
        controller: _controller,
        autofocus: widget.autofocus,
        maxLines: widget.multiline ? null : 1,
        minLines: widget.multiline ? 4 : 1,
        textCapitalization: TextCapitalization.sentences,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('ANULUJ', style: TextStyle(color: Colors.white60)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text(
            'ZAPISZ',
            style: TextStyle(color: kAccentPurple, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}

/// Tier line under the date (same icons as the card).
({IconData icon, String text, Color color})? _tierOf(
  TranscriptState state,
  ThemeData theme,
) {
  return switch (state) {
    // No fast / quality badge (owner, 2026-10-16: one model only now).
    TranscriptState.none ||
    TranscriptState.fast ||
    TranscriptState.quality => null,
    TranscriptState.queuedQuality => (
      icon: Icons.hourglass_top_rounded,
      // NOTE Opus 1 (T-11): without a quality tier it waits for the fast run.
      text: hasQualityTier
          ? 'Czeka na jakościową transkrypcję'
          : 'Czeka na szybką transkrypcję',
      color: AppTheme.textSecondary,
    ),
    TranscriptState.failed => (
      icon: Icons.error_outline_rounded,
      text: 'Błąd transkrypcji',
      color: theme.colorScheme.error,
    ),
  };
}

/// "1x", "1.25x", "0.75x".
String _speedLabel(double speed) =>
    '${speed.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}x';

String _formatDuration(Duration d) {
  final minutes = d.inMinutes;
  final seconds = d.inSeconds.remainder(60);
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

Color _colorOf(String hex) {
  try {
    return Color(int.parse(hex.replaceFirst('#', '0xFF')));
  } catch (_) {
    return kDefaultCategoryColor;
  }
}

void _snack(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(text)));
}
