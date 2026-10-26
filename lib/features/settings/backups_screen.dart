import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/features/settings/backup_core.dart' show ImportReport;
import 'package:lucid/features/settings/backup_service.dart';

/// Backups found in Documents/Lucid (newest first) with date and entry count;
/// a button at the bottom picks a file from anywhere else.
class BackupsScreen extends ConsumerStatefulWidget {
  const BackupsScreen({super.key});

  @override
  ConsumerState<BackupsScreen> createState() => _BackupsScreenState();
}

class _BackupsScreenState extends ConsumerState<BackupsScreen> {
  List<LucidBackup>? _items;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<LucidBackup> items;
    try {
      items = await ref.read(backupServiceV2Provider).listBackups();
    } catch (e, s) {
      AppLog.error('BACKUP', e, s);
      items = const [];
    }
    if (mounted) setState(() => _items = items);
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _run(Future<ImportReport?> Function(BackupService) job) async {
    setState(() => _busy = true);
    try {
      final report = await job(ref.read(backupServiceV2Provider));
      if (!mounted) return;
      if (report == null) {
        _snack('Nie udało się odczytać kopii');
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: const Text('Import zakończony',
              style: TextStyle(color: AppTheme.textPrimary)),
          content: Text(
            'Dodano: ${report.imported}\n'
            'Pominięto (już są): ${report.skipped}\n'
            'Błędy: ${report.failed}\n'
            'Bez pliku nagrania: ${report.audioMissing}',
            style: const TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(c).pop(),
              child: const Text('OK',
                  style: TextStyle(color: kAccentPurple, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
    } catch (e, s) {
      AppLog.error('BACKUP', e, s);
      _snack('Nie udało się zaimportować kopii');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickOther() async {
    setState(() => _busy = true);
    ImportReport? report;
    try {
      report = await ref.read(backupServiceV2Provider).importFromPicked();
    } catch (e, s) {
      AppLog.error('BACKUP', e, s);
      _snack('Nie udało się zaimportować kopii');
    }
    if (mounted) setState(() => _busy = false);
    if (report != null) await _run((_) async => report);
  }

  static String _date(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(t.day)}.${two(t.month)}.${t.year}  ${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text('Kopie zapasowe', style: GoogleFonts.outfit(color: Colors.white)),
      ),
      body: Column(
        children: [
          if (_busy) const LinearProgressIndicator(color: kAccentPurple),
          Expanded(
            child: items == null
                ? const Center(child: CircularProgressIndicator(color: kAccentPurple))
                : items.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'Brak kopii w folderze Documents/Lucid.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white54),
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (_, i) {
                          final b = items[i];
                          return ListTile(
                            leading: const Icon(Icons.inventory_2_outlined,
                                color: Colors.white70),
                            title: Text(_date(b.info.modified),
                                style: GoogleFonts.outfit(color: Colors.white)),
                            subtitle: Text(
                              '${b.entries == null ? 'nieczytelna' : '${b.entries} wpisów'}'
                              ' · ${(b.info.size / 1024).ceil()} KB',
                              style: const TextStyle(color: Colors.white54, fontSize: 12),
                            ),
                            enabled: !_busy && b.entries != null,
                            onTap: () => _run((s) => s.importBackup(b.info)),
                          );
                        },
                      ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _pickOther,
                icon: const Icon(Icons.folder_open),
                label: const Text('Wybierz plik z innej lokalizacji'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
