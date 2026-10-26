import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/transcription/transcription_service.dart';

/// True for an entry that waits for the fast run: only such an entry can be
/// the one being transcribed. All others skip the listener, so nothing in the
/// list listens or rebuilds for them.
bool mayBeTranscribing(Entry entry) =>
    entry.transcriptState == TranscriptState.queuedQuality;

/// Rebuilds [builder] with "this entry is being transcribed now". Entries that
/// are not waiting get `false` without listening to anything.
class TranscribingBuilder extends ConsumerWidget {
  const TranscribingBuilder({
    super.key,
    required this.entry,
    required this.builder,
  });

  final Entry entry;
  final Widget Function(BuildContext context, bool transcribing) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!mayBeTranscribing(entry)) return builder(context, false);
    return ValueListenableBuilder<int?>(
      valueListenable: ref.watch(transcribingEntryIdProvider),
      builder: (context, id, _) => builder(context, id == entry.id),
    );
  }
}

/// "Transkrybuję…" with a soft pulse. One controller, alive only while the
/// widget is on screen; static when the system asks for reduced motion.
class TranscribingIndicator extends StatefulWidget {
  const TranscribingIndicator({super.key, this.style, this.lines = 0});

  final TextStyle? style;

  /// Placeholder bars under the label (detail screen); 0 on the tile.
  final int lines;

  @override
  State<TranscribingIndicator> createState() => _TranscribingIndicatorState();
}

class _TranscribingIndicatorState extends State<TranscribingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  bool _reduce = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) == true;
    _reduce = reduce;
    if (reduce) {
      _c.stop();
      _c.value = 1;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style =
        widget.style ??
        const TextStyle(color: AppTheme.textSecondary, fontSize: 12);
    return Semantics(
      label: 'Transkrybuję',
      liveRegion: true,
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final t = 0.35 + 0.65 * Curves.easeInOut.transform(_c.value);
              return Opacity(
                opacity: t,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 12,
                          height: 12,
                          child: _reduce
                              ? const Icon(
                                  Icons.more_horiz_rounded,
                                  size: 12,
                                  color: kAccentPurple,
                                )
                              : const CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: kAccentPurple,
                                ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Transkrybuję…',
                            style: style,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    for (var i = 0; i < widget.lines; i++) ...[
                      const SizedBox(height: 10),
                      FractionallySizedBox(
                        widthFactor: i == widget.lines - 1 ? 0.6 : 1,
                        child: Container(
                          height: 12,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
