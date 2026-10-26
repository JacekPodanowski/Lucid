import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/category_repository.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/migration/wav_migration_tile.dart';
import 'package:lucid/features/settings/backup_service.dart';
import 'package:lucid/features/settings/backups_screen.dart';
import 'package:lucid/features/shell/app_shell.dart';
import 'package:lucid/features/settings/text_commands_screen.dart';
import 'package:lucid/features/stats/stats_screen.dart';
import 'package:lucid/features/transcription/transcription_settings_screen.dart';

/// Colours offered for a category.
const List<Color> kCategoryColors = [
  kAccentPurple,
  Colors.blue,
  Colors.green,
  Colors.orange,
  Colors.red,
  Colors.pink,
  Colors.teal,
  Colors.amber,
];

/// Category name that cannot be deleted (the seeded one).
const String kSeedCategoryName = 'Sen';

/// "#RRGGBB" as stored in the database.
String colorToHex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Settings: categories, text commands, backup and the speech-model
/// placeholder. Reads and writes through the repositories and services.
/// Entries per category id, live (the number beside each category).
final categoryCountsProvider = StreamProvider.autoDispose<Map<int, int>>(
  (ref) => ref.watch(entryRepositoryV2Provider).watchCategoryCounts(),
);

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _busy = false;

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final categories =
        ref.watch(journalCategoriesProvider).valueOrNull ?? const <Category>[];

    final counts =
        ref.watch(categoryCountsProvider).valueOrNull ?? const <int, int>{};

    return ListView(
      padding: const EdgeInsets.only(bottom: 120),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 24, 24, 8),
          child: Text(
            'USTAWIENIA',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w900,
              letterSpacing: 4,
              color: AppTheme.textPrimary,
            ),
          ),
        ),
        _section('KATEGORIE'),
        LucidSwitcher(
          child: Column(
            key: ValueKey(categories.isEmpty),
            children: [for (final cat in categories) _categoryCard(cat, counts)],
          ),
        ),
        _addCategoryCard(categories),
        _section('KOMENDY TEKSTOWE'),
        _card(
          ListTile(
            leading: const Icon(Icons.terminal, color: Colors.white70),
            title: Text(
              'Zamiany słów',
              style: GoogleFonts.outfit(color: Colors.white),
            ),
            subtitle: const Text(
              'Np. „nowa linia” zamienia się na nowy wiersz',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            trailing: const Icon(
              Icons.chevron_right_rounded,
              color: Colors.white38,
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const TextCommandsScreen(),
              ),
            ),
          ),
        ),
        _section('STATYSTYKI'),
        _card(
          ListTile(
            leading: const Icon(Icons.bar_chart_rounded, color: Colors.white70),
            title: Text(
              'Statystyki',
              style: GoogleFonts.outfit(color: Colors.white),
            ),
            subtitle: const Text(
              'Liczba wpisów, słowa, kategorie',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            trailing: const Icon(
              Icons.chevron_right_rounded,
              color: Colors.white38,
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const StatsScreen()),
            ),
          ),
        ),
        _section('KOPIA ZAPASOWA'),
        _card(_buildBackup()),
        const WavMigrationTile(),
        _section('ROZPOZNAWANIE MOWY'),
        // NOTE Opus 1: changed for T-11 (placeholder replaced by the model screen).
        _card(const TranscriptionSettingsTile()),
      ],
    );
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 28, 24, 10),
    child: Text(
      title,
      style: GoogleFonts.outfit(
        fontWeight: FontWeight.bold,
        letterSpacing: 2,
        fontSize: 12,
        color: Colors.white54,
      ),
    ),
  );

  Widget _card(Widget child) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
    decoration: BoxDecoration(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
    ),
    clipBehavior: Clip.antiAlias,
    // Transparent material: ink of the tiles shows over the card colour.
    child: Material(type: MaterialType.transparency, child: child),
  );

  // ---- Categories --------------------------------------------------------

  Widget _categoryCard(Category cat, Map<int, int> counts) {
    final color = _colorOf(cat.colorHex);
    return _card(
      ListTile(
        leading: Container(
          width: 6,
          height: 36,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        title: Text(
          cat.name,
          style: TextStyle(fontWeight: FontWeight.bold, color: color),
        ),
        // Tap: the journal narrowed to this category.
        onTap: () {
          ref.read(journalCategoryFilterProvider.notifier).state = cat.id;
          ref.read(shellTabProvider.notifier).state = kTabJournal;
        },
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${counts[cat.id] ?? 0}',
              key: Key('category-count-${cat.id}'),
              style: GoogleFonts.outfit(
                color: Colors.white70,
                fontWeight: FontWeight.bold,
              ),
            ),
            IconButton(
              tooltip: 'Edytuj kategorię',
              icon: const Icon(Icons.edit_rounded, color: Colors.white38, size: 20),
              onPressed: () => _editCategory(cat),
            ),
          ],
        ),
      ),
    );
  }

  Widget _addCategoryCard(List<Category> categories) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => _editCategory(null, existing: categories),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.02),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add_circle_outline_rounded,
              color: Colors.white.withValues(alpha: 0.4),
              size: 20,
            ),
            const SizedBox(width: 12),
            Text(
              'DODAJ NOWĄ KATEGORIĘ',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.4),
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 1,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// Opens the category dialog and saves or deletes what the user chose.
  /// Deleting a category keeps its entries (they become uncategorised).
  Future<void> _editCategory(Category? cat, {List<Category>? existing}) async {
    final categories =
        existing ??
        ref.read(journalCategoriesProvider).valueOrNull ??
        const <Category>[];
    final change = await showLucidDialog<_CategoryChange>(
      context: context,
      builder: (_) => _CategoryDialog(category: cat),
    );
    if (change == null || !mounted) return;
    final repo = ref.read(categoryRepositoryV2Provider);
    try {
      if (change.delete) {
        await repo.delete(cat!.id);
        return;
      }
      final name = change.name!;
      final clash = categories.any((c) => c.name == name && c.id != cat?.id);
      if (clash) {
        _snack('Kategoria o tej nazwie już istnieje');
        return;
      }
      await repo.save(
        CategoriesCompanion(
          id: cat == null ? const Value.absent() : Value(cat.id),
          name: Value(name),
          colorHex: Value(change.colorHex!),
        ),
      );
    } catch (e, s) {
      AppLog.error('SETTINGS', e, s);
      _snack('Nie udało się zapisać kategorii');
    }
  }

  // ---- Backup ------------------------------------------------------------

  Widget _buildBackup() {
    return Column(
      children: [
        ListTile(
          leading: const Icon(
            Icons.file_upload_outlined,
            color: Colors.white70,
          ),
          title: Text(
            'Eksportuj dane',
            style: GoogleFonts.outfit(color: Colors.white),
          ),
          subtitle: const Text(
            'Zapisz kopię w folderze Documents/Lucid',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
          enabled: !_busy,
          onTap: _export,
        ),
        ListTile(
          leading: const Icon(
            Icons.file_download_outlined,
            color: Colors.white70,
          ),
          title: Text(
            'Importuj dane',
            style: GoogleFonts.outfit(color: Colors.white),
          ),
          subtitle: const Text(
            'Lista kopii z folderu Lucid',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
          enabled: !_busy,
          onTap: _import,
        ),
        if (_busy)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: LinearProgressIndicator(color: kAccentPurple),
          ),
      ],
    );
  }

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final count = await ref.read(backupServiceV2Provider).exportToLucid();
      _snack(count == null
          ? 'Nie udało się zapisać kopii'
          : 'Zapisano kopię w Documents/Lucid: $count wpisów');
    } catch (e, s) {
      AppLog.error('BACKUP', e, s);
      _snack('Nie udało się zapisać kopii');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const BackupsScreen()),
    );
  }

  static Color _colorOf(String hex) {
    try {
      return Color(int.parse(hex.replaceFirst('#', '0xFF')));
    } catch (_) {
      return kDefaultCategoryColor;
    }
  }
}

/// What the category dialog returned: a save (name and colour) or a delete.
class _CategoryChange {
  const _CategoryChange.save(this.name, this.colorHex) : delete = false;
  const _CategoryChange.delete() : name = null, colorHex = null, delete = true;

  final String? name;
  final String? colorHex;
  final bool delete;
}

/// Name and colour of a category; "USUŃ" only for categories other than the seeded one.
class _CategoryDialog extends StatefulWidget {
  const _CategoryDialog({this.category});

  final Category? category;

  @override
  State<_CategoryDialog> createState() => _CategoryDialogState();
}

class _CategoryDialogState extends State<_CategoryDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.category?.name ?? '',
  );
  late String _colorHex =
      widget.category?.colorHex ?? colorToHex(kAccentPurple);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cat = widget.category;
    final canDelete = cat != null && cat.name != kSeedCategoryName;
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(
        cat == null ? 'Nowa kategoria' : 'Edytuj kategorię',
        style: const TextStyle(color: Colors.white),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(hintText: 'Nazwa kategorii...'),
          ),
          const SizedBox(height: 24),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final color in kCategoryColors)
                GestureDetector(
                  onTap: () => setState(() => _colorHex = colorToHex(color)),
                  child: Container(
                    width: 36,
                    height: 32,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _colorHex == colorToHex(color)
                            ? Colors.white
                            : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        if (canDelete)
          TextButton(
            onPressed: () => _confirmDelete(context),
            child: const Text(
              'USUŃ',
              style: TextStyle(color: Colors.redAccent),
            ),
          )
        else
          const SizedBox.shrink(),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text(
                'ANULUJ',
                style: TextStyle(color: Colors.white54),
              ),
            ),
            TextButton(
              onPressed: () {
                final name = _name.text.trim();
                if (name.isEmpty) return;
                Navigator.pop(context, _CategoryChange.save(name, _colorHex));
              },
              child: const Text(
                'ZAPISZ',
                style: TextStyle(
                  color: kAccentPurple,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// Asks once more; the entries stay (only the category goes).
  Future<void> _confirmDelete(BuildContext context) async {
    final sure = await showLucidDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          'Usunąć kategorię ${widget.category!.name}?',
          style: const TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Sny z tej kategorii zostaną bez kategorii. Nagrania nie są usuwane.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text(
              'ANULUJ',
              style: TextStyle(color: Colors.white54),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text(
              'USUŃ',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
    if (sure == true && context.mounted) {
      Navigator.pop(context, const _CategoryChange.delete());
    }
  }
}
