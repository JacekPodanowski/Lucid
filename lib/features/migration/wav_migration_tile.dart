import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/theme.dart';
import 'wav_migration.dart';

/// Settings tile for the WAV to m4a conversion: count, start/stop, progress, result.
class WavMigrationTile extends ConsumerStatefulWidget {
  const WavMigrationTile({super.key});

  @override
  ConsumerState<WavMigrationTile> createState() => _WavMigrationTileState();
}

class _WavMigrationTileState extends ConsumerState<WavMigrationTile> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) ref.read(wavMigrationControllerProvider.notifier).refreshPending();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = ref.watch(wavMigrationControllerProvider);
    final controller = ref.read(wavMigrationControllerProvider.notifier);
    final pending = p.pending;
    final finished = !p.running && p.total > 0;

    // Nothing to convert and nothing just done: hide the tile.
    if (!p.running && !finished && (pending == null || pending == 0)) {
      return const SizedBox.shrink();
    }

    final String subtitle;
    if (p.running) {
      subtitle = 'Przetworzono ${p.done} z ${p.total}';
    } else if (finished) {
      subtitle = 'Gotowe: ${p.converted}, bez zmian: ${p.skipped}, '
          'nie do odtworzenia: ${p.unplayable}'
          '${p.originalsKept > 0 ? ', oryginały nieprzeniesione: ${p.originalsKept}' : ''}'
          '${(pending ?? 0) > 0 ? '\nDo konwersji: $pending' : ''}';
    } else {
      subtitle = 'Stare nagrania WAV do zamiany na m4a: $pending. '
          'Oryginały trafiają do Music/Lucid/_originals.';
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
      children: [
        ListTile(
          leading: const Icon(Icons.audio_file_outlined, color: Colors.white70),
          title: Text('Konwertuj stare nagrania', style: GoogleFonts.outfit(color: Colors.white)),
          subtitle: Text(subtitle, style: const TextStyle(color: Colors.white54, fontSize: 12)),
          trailing: p.running
              ? TextButton(
                  onPressed: controller.cancel,
                  child: const Text('Zatrzymaj', style: TextStyle(color: kAccentPurple)),
                )
              : TextButton(
                  onPressed: controller.run,
                  child: Text(finished ? 'Ponów' : 'Konwertuj',
                      style: const TextStyle(color: kAccentPurple, fontWeight: FontWeight.bold)),
                ),
        ),
        if (p.running)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: LinearProgressIndicator(
              color: kAccentPurple,
              value: p.total == 0 ? null : p.done / p.total,
            ),
          ),
      ],
    )));
  }
}
