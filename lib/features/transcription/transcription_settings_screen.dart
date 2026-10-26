import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/transcription/transcription_config.dart';
import 'package:lucid/features/transcription/transcription_service.dart';

/// "1,2 GB" / "107 MB".
String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} GB';
  }
  return '${(bytes / (1024 * 1024)).round()} MB';
}

/// Settings tile that opens the speech-model screen.
class TranscriptionSettingsTile extends StatelessWidget {
  const TranscriptionSettingsTile({super.key});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.graphic_eq_rounded, color: Colors.white70),
      title: Text('Modele rozpoznawania mowy', style: GoogleFonts.outfit(color: Colors.white)),
      subtitle: const Text(
        'Szybki i jakościowy model: pobieranie, rozmiar, usuwanie',
        style: TextStyle(color: Colors.white54, fontSize: 12),
      ),
      trailing: const Icon(Icons.chevron_right_rounded, color: Colors.white38),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const TranscriptionSettingsScreen()),
      ),
    );
  }
}

/// Models of the two tiers (download, size, delete), the queue, and the
/// battery rule (shown as a locked switch).
class TranscriptionSettingsScreen extends ConsumerStatefulWidget {
  const TranscriptionSettingsScreen({super.key});

  @override
  ConsumerState<TranscriptionSettingsScreen> createState() =>
      _TranscriptionSettingsScreenState();
}

class _TranscriptionSettingsScreenState extends ConsumerState<TranscriptionSettingsScreen> {
  final Map<String, int?> _sizes = {};
  int _waiting = 0;
  int _failed = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final service = ref.read(transcriptionServiceProvider);
    unawaited(service.refreshFastModelReady());
    final sizes = <String, int?>{};
    for (final tier in TranscriptionTier.values) {
      final c = service.modelOf(tier);
      if (c != null) sizes[c.id] = await service.modelSizeOnDisk(c);
    }
    final waiting = service.hasQuality
        ? (await service.store.qualityQueue()).length
        : (await service.store.fastQueue()).length;
    final failed = await service.store.failedCount();
    if (!mounted) return;
    setState(() {
      _sizes
        ..clear()
        ..addAll(sizes);
      _waiting = waiting;
      _failed = failed;
    });
  }

  Future<void> _confirmDelete(BenchmarkCandidate c) async {
    final ok = await showLucidDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Usunąć model?'),
        content: Text('${c.title} zostanie usunięty z telefonu. Można go pobrać ponownie.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('ANULUJ', style: TextStyle(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('USUŃ', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(transcriptionServiceProvider).deleteModel(c);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final service = ref.watch(transcriptionServiceProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: AppTheme.background,
        title: Text('Rozpoznawanie mowy', style: GoogleFonts.outfit()),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
        children: [
          _modelCard(
            service,
            tier: TranscriptionTier.fast,
            label: 'SZYBKI',
            icon: Icons.bolt_rounded,
            note: 'Tekst zaraz po nagraniu, tylko gdy aplikacja jest otwarta.',
          ),
          // The quality slot is empty for now (kQualityModelId == null): no
          // card and no charging switch then.
          if (service.hasQuality) ...[
            _modelCard(
              service,
              tier: TranscriptionTier.quality,
              label: 'JAKOŚCIOWY',
              icon: Icons.auto_awesome_rounded,
              note: 'Zastępuje szybki tekst, działa tylko podczas ładowania.',
            ),
            const SizedBox(height: 8),
            _card(
              SwitchListTile(
                value: true,
                onChanged: null, // locked on in this version
                title: const Text(
                  'Jakościowa transkrypcja tylko podczas ładowania',
                  style: TextStyle(color: Colors.white),
                ),
                subtitle: const Text(
                  'Model jakościowy mocno zużywa baterię, więc działa wyłącznie '
                  'na ładowarce i zatrzymuje się po odłączeniu (postęp zostaje '
                  'zapisany). Tego nie można wyłączyć.',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ),
            ),
          ],
          _card(
            ValueListenableBuilder<FastStatus>(
              valueListenable: service.status,
              builder: (context, s, _) => ListTile(
                leading: const Icon(Icons.hourglass_top_rounded, color: Colors.white70),
                title: Text(
                  service.hasQuality
                      ? 'Czeka na jakościową: $_waiting'
                      : 'Czeka na szybką: $_waiting',
                  style: const TextStyle(color: Colors.white),
                ),
                subtitle: Text(
                  _fastLine(s),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                trailing: IconButton(
                  tooltip: 'Odśwież',
                  icon: const Icon(Icons.refresh_rounded, color: Colors.white54),
                  onPressed: _refresh,
                ),
              ),
            ),
          ),
          if (_failed > 0)
            _card(
              ListTile(
                leading: const Icon(Icons.error_outline_rounded, color: Colors.redAccent),
                title: Text('Nieudane: $_failed', style: const TextStyle(color: Colors.white)),
                subtitle: const Text(
                  'Plik niedostępny lub nieczytelny. Po wskazaniu pliku spróbuj ponownie.',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                trailing: TextButton(
                  onPressed: () async {
                    await service.retryFailed();
                    await _refresh();
                  },
                  child: const Text('PONÓW'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _fastLine(FastStatus s) => switch (s.kind) {
        FastKind.off => 'Szybka transkrypcja wyłączona',
        FastKind.noModel => 'Szybki model nie jest pobrany',
        FastKind.loading => 'Wczytywanie szybkiego modelu…',
        FastKind.working => 'Szybka: ${s.title} (${s.done}/${s.total})',
        FastKind.paused => 'Szybka wstrzymana (aplikacja w tle)',
        FastKind.idle => 'Szybka: nic nie czeka',
      };

  Widget _card(Widget child) => Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
        ),
        clipBehavior: Clip.antiAlias,
        // Transparent material: ink of the tiles shows over the card colour.
    child: Material(type: MaterialType.transparency, child: child),
      );

  Widget _modelCard(
    TranscriptionService service, {
    required TranscriptionTier tier,
    required String label,
    required IconData icon,
    required String note,
  }) {
    final c = service.modelOf(tier);
    if (c == null) {
      return _card(ListTile(
        leading: Icon(icon, color: Colors.white38),
        title: Text('$label: wyłączony', style: const TextStyle(color: Colors.white54)),
        subtitle: Text(note, style: const TextStyle(color: Colors.white38, fontSize: 12)),
      ));
    }
    return _card(
      ValueListenableBuilder<Map<String, ModelDownload>>(
        valueListenable: service.downloads,
        builder: (context, downloads, _) {
          final d = downloads[c.id];
          final size = _sizes[c.id];
          final busy = d != null && d.error == null;
          final String line;
          if (busy) {
            final pct = d.fraction == null ? '' : ' ${(d.fraction! * 100).round()}%';
            line = '${d.stage}$pct';
          } else if (d?.error != null) {
            line = '${d!.error} Dotknij PONÓW: pobrana część zostaje, pobieranie jest wznawiane.';
          } else if (size != null) {
            line = 'Pobrany · ${formatBytes(size)}';
          } else {
            final mb = c.archiveSizeMb;
            line = 'Nie pobrano${mb == null ? '' : ' · ok. ${mb.round()} MB'} · najlepiej przez Wi-Fi';
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                leading: Icon(icon, color: kAccentPurple),
                title: Text('$label · ${c.title}', style: const TextStyle(color: Colors.white)),
                subtitle: Text(
                  '$line\n$note',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                isThreeLine: true,
                trailing: busy
                    ? TextButton(
                        onPressed: () => service.cancelDownload(c),
                        child: const Text('ANULUJ'),
                      )
                    : size != null
                        ? IconButton(
                            tooltip: 'Usuń model',
                            icon: const Icon(Icons.delete_outline_rounded, color: Colors.white54),
                            onPressed: () => _confirmDelete(c),
                          )
                        : TextButton(
                            onPressed: () async {
                              await service.download(c);
                              await _refresh();
                            },
                            child: Text(d?.error != null ? 'PONÓW' : 'POBIERZ'),
                          ),
              ),
              if (busy)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: LinearProgressIndicator(value: d.fraction),
                ),
            ],
          );
        },
      ),
    );
  }
}
