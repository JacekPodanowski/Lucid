import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/features/transcription/transcription_config.dart';
import 'package:lucid/features/transcription/transcription_service.dart';
import 'package:lucid/features/transcription/transcription_settings_screen.dart';

/// True after the user closed the banner (this run only: it returns on the
/// next start while the model is missing).
final modelBannerDismissedProvider = StateProvider<bool>((ref) => false);

/// Opens the speech-model screen, where the download starts on a tap.
void openModelSettings(BuildContext context) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const TranscriptionSettingsScreen()),
  );
}

/// Journal banner: the speech model is missing, so recordings stay without
/// text. Hidden once the model is installed, while unknown, or after closing.
class ModelBanner extends ConsumerWidget {
  const ModelBanner({super.key, this.onOpen});

  /// What the button does; opens the model settings by default.
  final void Function(BuildContext context)? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(modelBannerDismissedProvider)) return const SizedBox.shrink();
    return ValueListenableBuilder<bool?>(
      valueListenable: ref.watch(fastModelReadyProvider),
      builder: (context, ready, _) {
        if (ready != false) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Material(
            color: AppTheme.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: kAccentPurple.withValues(alpha: 0.5)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
              child: Row(
                children: [
                  const Icon(Icons.graphic_eq_rounded, color: kAccentPurple),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Pobierz model rozpoznawania mowy, aby nagrania były '
                          'zamieniane na tekst',
                          style: TextStyle(color: AppTheme.textPrimary),
                        ),
                        const Text(
                          'Ok. 107 MB, najlepiej przez Wi-Fi. Pobieranie '
                          'zaczyna się dopiero po dotknięciu.',
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                        _Progress(),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                            onPressed: () => (onOpen ?? openModelSettings)(context),
                            child: const Text(
                              'POBIERZ MODEL',
                              style: TextStyle(
                                color: kAccentPurple,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Zamknij',
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppTheme.textSecondary,
                    ),
                    onPressed: () =>
                        ref.read(modelBannerDismissedProvider.notifier).state =
                            true,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Progress of the fast model's download or unpacking (null when idle).
/// Tests override it.
final modelBannerProgressProvider = Provider<ValueListenable<ModelDownload?>>((ref) {
  final service = ref.watch(transcriptionServiceProvider);
  final c = service.modelOf(TranscriptionTier.fast);
  final current = ValueNotifier<ModelDownload?>(null);
  void sync() => current.value = c == null ? null : service.downloads.value[c.id];
  service.downloads.addListener(sync);
  sync();
  ref.onDispose(() {
    service.downloads.removeListener(sync);
    current.dispose();
  });
  return current;
});

/// Download / unpacking progress inside the banner (nothing when idle).
class _Progress extends ConsumerWidget {
  const _Progress();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ValueListenableBuilder<ModelDownload?>(
      valueListenable: ref.watch(modelBannerProgressProvider),
      builder: (context, d, _) {
        if (d == null || d.error != null) return const SizedBox.shrink();
        final pct = d.fraction == null ? '' : ' ${(d.fraction! * 100).round()}%';
        return Padding(
          padding: const EdgeInsets.only(top: 8, right: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${d.stage}$pct',
                  style: const TextStyle(color: AppTheme.textPrimary, fontSize: 12)),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: d.fraction, color: kAccentPurple),
            ],
          ),
        );
      },
    );
  }
}
