import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/features/journal/transcribing_indicator.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/transcription/transcription_config.dart' show hasQualityTier;

/// What the shared player reports for one card (see `journal_screen.dart`).
enum CardPlayback { idle, loading, playing, paused, failed, fileMissing }

/// One journal entry. Reads only the stored peaks and metadata: it never
/// opens, decodes or checks an audio file. All actions are callbacks, so the
/// card is a plain widget that tests can drive without providers.
class EntryCard extends StatelessWidget {
  const EntryCard({
    super.key,
    required this.entry,
    required this.categoryColor,
    this.playback = CardPlayback.idle,
    this.position,
    this.onPlay,
    this.onOpen,
    this.onLink,
    this.onTap,
    this.onLongPress,
    this.selectionMode = false,
    this.selected = false,
    this.onFavorite,
    this.onSeek,
    this.transcribing = false,
  });

  final Entry entry;
  final Color categoryColor;
  final CardPlayback playback;

  /// The fast run is transcribing this entry now: the text teaser shows the
  /// "Transkrybuję…" indicator instead.
  final bool transcribing;

  /// The heart at the top right (as in the original app): toggles favourite.
  final VoidCallback? onFavorite;

  /// Tap or drag on the waveform (T-37). See [EntryWaveform.onSeek]. Ignored
  /// while the source loads or when the file is unavailable.
  final WaveformSeek? onSeek;

  /// Tap on the card body (not the play button): opens the detail, or toggles
  /// the selection while [selectionMode] is on.
  final VoidCallback? onTap;

  /// Long press on the card: starts the selection mode (T-57).
  final VoidCallback? onLongPress;

  /// The journal is in multi-select mode: play, seek and the heart are inert.
  final bool selectionMode;

  /// This card is selected: category-colour border, tint and a check.
  final bool selected;

  /// Playhead of the playing card only. Other cards pass null, so they never
  /// repaint on playback progress.
  final ValueListenable<Duration>? position;

  final VoidCallback? onPlay;

  /// "Otwórz plik": open the file in another app.
  final VoidCallback? onOpen;

  /// "Wskaż plik": link another file to this entry.
  final VoidCallback? onLink;

  /// True for entries that have a recording (also a recording whose file is gone).
  bool get isAudio => entry.audioFileName != null || entry.audioMissing;

  /// True when the recording cannot be played from here.
  bool get isUnavailable =>
      entry.audioMissing || playback == CardPlayback.fileMissing;

  /// Polish message for the unavailable state, null when playable.
  String? get unavailableText {
    if (isUnavailable) return 'Plik niedostępny';
    if (playback == CardPlayback.failed) return 'Nie można odtworzyć';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = entry.title.trim().isEmpty
        ? 'Bez tytułu'
        : entry.title.trim();
    final time = DateFormat('HH:mm').format(entry.createdAt);
    final body = entry.body.trim();

    final card = Material(
      color: selected
          ? Color.alphaBlend(
              categoryColor.withValues(alpha: 0.16),
              AppTheme.surface,
            )
          : AppTheme.surface,
      // Hairline border of the original card; selected: category colour.
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: selected
            ? BorderSide(color: categoryColor, width: 2)
            : BorderSide(color: Colors.white.withValues(alpha: 0.05)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          children: [
            // Category bar: 4 px, full card height, drawn over nothing else.
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 4,
              child: ColoredBox(color: categoryColor),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 8, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            // A favourite's title takes its category colour.
                            color: entry.isFavorite
                                ? categoryColor
                                : AppTheme.textPrimary,
                            fontWeight: FontWeight.bold,
                            shadows: entry.isFavorite
                                ? [
                                    Shadow(
                                      color: categoryColor.withValues(alpha: .7),
                                      blurRadius: 10,
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                      ),
                      if (isAudio) ..._tierIcon(theme),
                      Text(
                        time,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: AppTheme.textSecondary,
                        ),
                      ),
                      if (selectionMode)
                        _check()
                      else if (onFavorite != null)
                        _heart(),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (isAudio)
                    ..._audioBody(theme, body)
                  else
                    _textBody(theme, body),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    // Favourites glow (a static shadow: no animation, no extra repaints).
    if (!entry.isFavorite) return card;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: categoryColor.withValues(alpha: 0.55),
            blurRadius: 14,
            spreadRadius: 0.5,
          ),
        ],
      ),
      child: card,
    );
  }

  /// Tier icon next to the time: fast, quality, waiting for quality, or failed.
  List<Widget> _tierIcon(ThemeData theme) {
    final tier = switch (entry.transcriptState) {
      // No fast / quality badge (owner, 2026-10-16: one model only now).
      TranscriptState.fast || TranscriptState.quality => null,
      TranscriptState.queuedQuality => (
        icon: Icons.hourglass_top_rounded,
        // NOTE Opus 1 (T-11): without a quality tier it waits for the fast run.
        tooltip: hasQualityTier
            ? 'Czeka na jakościową (ładowanie)'
            : 'Czeka na szybką transkrypcję',
        color: AppTheme.textSecondary,
      ),
      TranscriptState.failed => (
        icon: Icons.error_outline_rounded,
        tooltip: 'Błąd transkrypcji',
        color: theme.colorScheme.error,
      ),
      TranscriptState.none => null,
    };
    if (tier == null) return const [];
    return [
      Tooltip(
        message: tier.tooltip,
        child: Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Icon(tier.icon, size: 16, color: tier.color),
        ),
      ),
    ];
  }

  /// Favourite heart: filled in the category colour, or a dim outline.
  Widget _heart() {
    final on = entry.isFavorite;
    return IconButton(
      tooltip: on ? 'Usuń z ulubionych' : 'Dodaj do ulubionych',
      onPressed: onFavorite,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      icon: Icon(
        on ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        size: 20,
        color: on
            ? categoryColor
            : AppTheme.textSecondary.withValues(alpha: 0.5),
      ),
    );
  }

  /// Selection mark in the place of the heart (same 48 px box, no jump).
  Widget _check() {
    return SizedBox(
      width: 48,
      height: 48,
      child: Icon(
        selected
            ? Icons.check_circle_rounded
            : Icons.radio_button_unchecked_rounded,
        size: 22,
        semanticLabel: selected ? 'Zaznaczone' : 'Niezaznaczone',
        color: selected
            ? categoryColor
            : AppTheme.textSecondary.withValues(alpha: 0.6),
      ),
    );
  }

  List<Widget> _audioBody(ThemeData theme, String body) {
    final active =
        playback == CardPlayback.playing || playback == CardPlayback.paused;
    final unavailable = unavailableText;
    final duration = Duration(milliseconds: entry.durationMs);
    final waveform = EntryWaveform(
      peaks: entry.peaks,
      color: categoryColor,
      duration: duration,
      position: active ? position : null,
      playheadColor: Colors.white.withValues(alpha: 0.5),
      onSeek: unavailable == null &&
              playback != CardPlayback.loading &&
              !selectionMode
          ? onSeek
          : null,
    );

    return [
      if (unavailable == null)
        Row(
          children: [
            Expanded(child: waveform),
            const SizedBox(width: 12),
            _playButton(),
          ],
        )
      else
        waveform,
      const SizedBox(height: 4),
      _timeRow(duration, active ? position : null),
      if (unavailable != null) ...[
        const SizedBox(height: 4),
        _unavailableRow(theme, unavailable),
      ],
      if (transcribing && body.isEmpty) ...[
        const SizedBox(height: 6),
        const TranscribingIndicator(),
      ] else if (body.isNotEmpty) ...[
        const SizedBox(height: 6),
        Text(
          _firstSentence(body),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppTheme.textSecondary,
          ),
        ),
      ],
    ];
  }

  Widget _playButton() {
    final IconData icon;
    switch (playback) {
      case CardPlayback.playing:
        icon = Icons.pause_rounded;
      case CardPlayback.loading:
        // Static on purpose: no spinner in the list.
        icon = Icons.more_horiz_rounded;
      default:
        icon = Icons.play_arrow_rounded;
    }
    // Round button tinted with the category colour, as in the original app.
    return IconButton(
      tooltip: playback == CardPlayback.playing ? 'Pauza' : 'Odtwórz',
      onPressed: playback == CardPlayback.loading || selectionMode
          ? null
          : onPlay,
      icon: Icon(icon, size: 28),
      style: IconButton.styleFrom(
        backgroundColor: categoryColor.withValues(alpha: 0.2),
        foregroundColor: categoryColor,
        disabledBackgroundColor: categoryColor.withValues(alpha: 0.1),
        disabledForegroundColor: categoryColor.withValues(alpha: 0.5),
        fixedSize: const Size(48, 48),
        padding: EdgeInsets.zero,
      ),
    );
  }

  /// Under the waveform: playhead time (live only on the playing card), the
  /// "EDYTOWANO" tag when the text was edited by hand, and the length.
  Widget _timeRow(Duration duration, ValueListenable<Duration>? live) {
    final Widget current = live == null
        ? const Text('0:00', style: cardTimeStyle)
        : ValueListenableBuilder<Duration>(
            valueListenable: live,
            builder: (_, p, __) =>
                Text(formatClock(p), style: cardTimeStyle),
          );
    return Row(
      children: [
        current,
        if (entry.isEdited) ...[
          const SizedBox(width: 8),
          const EditedTag(),
        ],
        const Spacer(),
        Text(formatClock(duration), style: cardTimeStyle),
      ],
    );
  }

  /// Message under the waveform plus the actions that still work.
  Widget _unavailableRow(ThemeData theme, String message) {
    return Row(
      children: [
        Expanded(
          child: Text(
            message,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        FilledButton.tonal(
          onPressed: entry.audioFileName == null || selectionMode ? null : onOpen,
          style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
          child: const Text('Otwórz plik'),
        ),
        const SizedBox(width: 4),
        TextButton(
          onPressed: selectionMode ? null : onLink,
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          child: const Text('Wskaż plik'),
        ),
      ],
    );
  }

  /// Text-only entry: up to 5 lines of the note.
  Widget _textBody(ThemeData theme, String body) {
    if (body.isEmpty) return const SizedBox.shrink();
    return Text(
      body,
      maxLines: 5,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: AppTheme.textSecondary,
      ),
    );
  }

  static String _firstSentence(String text) {
    final parts = text.split(RegExp(r'(?<=[.!?])\s+'));
    return parts.first;
  }
}

/// Called by [EntryWaveform] with the point under the finger: [fraction] is
/// 0..1 across the width, [live] is true while the finger drags and false for
/// a tap or the end of a drag.
typedef WaveformSeek = void Function(double fraction, bool live);

/// A drag reports a new point only after the finger moved this much (0.5 %
/// of the width), so a slow drag does not flood the player with seeks.
const double kSeekStep = 0.005;

/// Small bold grey time under a waveform (as in the original card).
const TextStyle cardTimeStyle = TextStyle(
  color: AppTheme.textSecondary,
  fontSize: 10,
  fontWeight: FontWeight.bold,
);

/// "m:ss".
String formatClock(Duration d) {
  final minutes = d.inMinutes;
  final seconds = d.inSeconds.remainder(60);
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// The "EDYTOWANO" tag of the original card: the text was changed by hand.
class EditedTag extends StatelessWidget {
  const EditedTag({super.key});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppTheme.textSecondary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Text(
          'EDYTOWANO',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 7,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.5,
          ),
        ),
      ),
    );
  }
}

/// The waveform of a recording, drawn from the stored peaks only (no file is
/// read). Shared by the card and the detail screen. Pass [position] only for
/// the entry that is playing, so other entries never repaint on playback.
///
/// With [onSeek] a tap or a horizontal drag picks a point in time (T-37):
/// while the finger drags, the playhead and the target time follow it, even
/// when nothing plays. A vertical drag is left to the list around it.
class EntryWaveform extends StatefulWidget {
  const EntryWaveform({
    super.key,
    required this.peaks,
    required this.color,
    required this.duration,
    this.position,
    this.height = 40,
    this.onSeek,
    this.playheadColor = Colors.white,
  });

  final Uint8List? peaks;
  final Color color;
  final Duration duration;
  final ValueListenable<Duration>? position;
  final double height;
  final WaveformSeek? onSeek;

  /// The thin line at the playhead (drawn only while playing, paused or dragging).
  final Color playheadColor;

  @override
  State<EntryWaveform> createState() => _EntryWaveformState();
}

class _EntryWaveformState extends State<EntryWaveform> {
  /// The point under the finger while dragging; null otherwise.
  double? _drag;

  double _fractionAt(Offset local) {
    final width = context.size?.width ?? 0;
    if (width <= 0) return 0;
    return (local.dx / width).clamp(0.0, 1.0);
  }

  void _dragTo(double f) {
    final last = _drag;
    if (last != null && (f - last).abs() < kSeekStep) return;
    setState(() => _drag = f);
    widget.onSeek?.call(f, true);
  }

  void _endDrag() {
    final f = _drag;
    if (f == null) return;
    setState(() => _drag = null);
    widget.onSeek?.call(f, false);
  }

  void _cancelDrag() {
    if (_drag != null) setState(() => _drag = null);
  }

  @override
  void didUpdateWidget(EntryWaveform old) {
    super.didUpdateWidget(old);
    // Seeking was switched off (loading, file gone) in the middle of a drag.
    if (widget.onSeek == null && _drag != null) _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    final drag = _drag;
    Widget child = CustomPaint(
      painter: _WavePainter(
        peaks: widget.peaks,
        color: widget.color,
        duration: widget.duration,
        position: widget.position,
        dragFraction: drag,
        playheadColor: widget.playheadColor,
      ),
      size: Size.infinite,
    );
    if (drag != null) {
      child = Stack(
        fit: StackFit.expand,
        children: [
          child,
          Align(
            alignment: Alignment(drag * 2 - 1, -1),
            child: _SeekLabel(
              text: formatClock(
                Duration(
                  milliseconds: (widget.duration.inMilliseconds * drag).round(),
                ),
              ),
            ),
          ),
        ],
      );
    }
    child = SizedBox(height: widget.height, child: child);
    final onSeek = widget.onSeek;
    if (onSeek != null) {
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The drag starts where the finger went down, not after the slop.
        dragStartBehavior: DragStartBehavior.down,
        onTapUp: (d) => onSeek(_fractionAt(d.localPosition), false),
        onHorizontalDragStart: (d) => _dragTo(_fractionAt(d.localPosition)),
        onHorizontalDragUpdate: (d) => _dragTo(_fractionAt(d.localPosition)),
        onHorizontalDragEnd: (_) => _endDrag(),
        onHorizontalDragCancel: _cancelDrag,
        child: child,
      );
    }
    return Semantics(
      label: onSeek == null
          ? 'Fala nagrania'
          : 'Fala nagrania, dotknij lub przeciągnij, aby przewinąć',
      child: RepaintBoundary(child: child),
    );
  }
}

/// The target time over the waveform while dragging.
class _SeekLabel extends StatelessWidget {
  const _SeekLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}

/// Colour of the not yet played part of a waveform (the old app's grey).
const Color kUnplayedWave = Color(0xFF333333);

/// Waveform from the stored peaks (0..255 per bucket), mirrored around the
/// middle with round caps. Played part in the category colour, the rest grey (#333333), and a
/// thin playhead line as in the original app. Repaints from [position] alone,
/// without a rebuild.
class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.peaks,
    required this.color,
    required this.duration,
    required this.playheadColor,
    this.position,
    this.dragFraction,
  }) : super(repaint: position);

  final Uint8List? peaks;
  final Color color;
  final Duration duration;
  final ValueListenable<Duration>? position;
  final double? dragFraction;
  final Color playheadColor;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final played = Paint()..color = color;
    final rest = Paint()..color = kUnplayedWave;
    final data = peaks;
    final progress = dragFraction ?? _progress();
    final showHead = dragFraction != null || position != null;
    if (data == null || data.isEmpty) {
      canvas.drawRect(Rect.fromLTWH(0, mid - 1, size.width, 2), rest);
      if (showHead) _playhead(canvas, size, progress);
      return;
    }
    final n = data.length;
    final slot = size.width / n;
    final barWidth = (slot * 0.6).clamp(1.0, 6.0);
    for (var i = 0; i < n; i++) {
      final h = math.max(2.0, data[i] / 255 * size.height);
      final x = i * slot + (slot - barWidth) / 2;
      final paint = (i + 0.5) / n <= progress ? played : rest;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, mid - h / 2, barWidth, h),
          Radius.circular(barWidth / 2),
        ),
        paint,
      );
    }
    if (showHead) _playhead(canvas, size, progress);
  }

  void _playhead(Canvas canvas, Size size, double progress) {
    final double x = (progress * size.width)
        .clamp(1.0, math.max(1.0, size.width - 1))
        .toDouble();
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = playheadColor
        ..strokeWidth = 2,
    );
  }

  double _progress() {
    final p = position;
    if (p == null || duration.inMilliseconds <= 0) return 0;
    return (p.value.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.peaks != peaks ||
      old.color != color ||
      old.duration != duration ||
      old.position != position ||
      old.dragFraction != dragFraction ||
      old.playheadColor != playheadColor;
}
