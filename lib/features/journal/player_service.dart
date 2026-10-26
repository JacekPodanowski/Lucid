import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lucid/core/log.dart';

/// Polish message shown when a file was found but could not be loaded or played.
const String playbackErrorText = 'Nie można odtworzyć nagrania';

/// How long a source may take to load before it counts as failed.
final playerLoadTimeoutProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 5),
);

/// Makes the player. Tests override it with a fake [PlayerBackend].
final playerBackendFactoryProvider = Provider<PlayerBackend Function()>(
  (ref) => JustAudioBackend.new,
);

/// The one shared player of the app. Only the card that is playing listens to
/// its position; tapping another card stops the first one.
final playerServiceProvider =
    NotifierProvider<PlayerService, PlayerState>(PlayerService.new);

/// Everything the service needs from a player. [JustAudioBackend] wraps
/// just_audio; tests pass a fake.
abstract class PlayerBackend {
  /// Sets the source. [uriOrPath] is a file path, or a `content://` / `file://`
  /// URI. Throws when the source cannot be loaded.
  Future<void> setSource(String uriOrPath);

  /// Starts playback without waiting for it to end.
  void play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> stop();
  Future<void> dispose();

  /// Playback speed, 1.0 is normal.
  Future<void> setSpeed(double speed);

  /// Length of the loaded source, or null when unknown.
  Duration? get duration;

  Stream<bool> get playingStream;

  /// Emits true when the current source has played to the end.
  Stream<bool> get completedStream;

  /// Position, at most every 100 ms.
  Stream<Duration> get positionStream;
  Stream<Object> get errorStream;
}

class JustAudioBackend implements PlayerBackend {
  JustAudioBackend();

  /// Created on the first [setSource], not at app start: an AudioPlayer starts
  /// a native ExoPlayer, which the journal does not need until play is tapped.
  AudioPlayer? _p;
  final List<StreamSubscription<dynamic>> _subs = [];
  final _playing = StreamController<bool>.broadcast();
  final _completed = StreamController<bool>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  final _errors = StreamController<Object>.broadcast();

  AudioPlayer _ensure() {
    final existing = _p;
    if (existing != null) return existing;
    final player = _p = AudioPlayer();
    _subs
      ..add(player.playingStream.listen(_playing.add))
      ..add(player.processingStateStream
          .map((state) => state == ProcessingState.completed)
          .listen(_completed.add))
      ..add(player
          .createPositionStream(
            minPeriod: const Duration(milliseconds: 100),
            maxPeriod: const Duration(milliseconds: 100),
          )
          .listen(_position.add))
      ..add(player.errorStream.listen(_errors.add));
    return player;
  }

  @override
  Future<void> setSource(String uriOrPath) {
    final source = uriOrPath.contains('://')
        ? AudioSource.uri(Uri.parse(uriOrPath))
        : AudioSource.file(uriOrPath);
    return _ensure().setAudioSource(source);
  }

  @override
  void play() {
    // The play future completes only when playback ends, so it is not awaited.
    final player = _p;
    if (player == null) return;
    unawaited(player.play().catchError(
          (Object e, StackTrace s) => AppLog.error('PLAYER', e, s),
        ));
  }

  @override
  Future<void> pause() async => _p?.pause();

  @override
  Future<void> seek(Duration position) async => _p?.seek(position);

  @override
  Future<void> stop() async => _p?.stop();

  @override
  Future<void> dispose() async {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
    await _p?.dispose();
    _p = null;
    unawaited(_playing.close());
    unawaited(_completed.close());
    unawaited(_position.close());
    unawaited(_errors.close());
  }

  @override
  Future<void> setSpeed(double speed) async => _p?.setSpeed(speed);

  @override
  Duration? get duration => _p?.duration;

  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  Stream<bool> get completedStream => _completed.stream;

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Object> get errorStream => _errors.stream;
}

/// What the player shows: which entry is current and what it is doing.
class PlayerState {
  const PlayerState({
    this.currentEntryId,
    this.isPlaying = false,
    this.loading = false,
    this.error,
    this.fileMissing = false,
    this.speed = 1.0,
  });

  final String? currentEntryId;

  /// Playback speed of the current entry; back to 1.0 when another one loads.
  final double speed;
  final bool isPlaying;

  /// True while the source is loading (up to the load timeout).
  final bool loading;

  /// Polish message when the current file could not be loaded or played.
  final String? error;

  /// True when the current entry has no file to play.
  final bool fileMissing;

  bool isPlayingEntry(String entryId) =>
      currentEntryId == entryId && isPlaying;

  /// The error for [entryId], or null when that entry is not the current one.
  String? errorFor(String entryId) =>
      currentEntryId == entryId ? error : null;

  bool fileMissingFor(String entryId) =>
      currentEntryId == entryId && fileMissing;

  PlayerState copyWith({bool? isPlaying}) => PlayerState(
        currentEntryId: currentEntryId,
        isPlaying: isPlaying ?? this.isPlaying,
        loading: loading,
        error: error,
        fileMissing: fileMissing,
        speed: speed,
      );
}

/// The speeds the detail screen cycles through.
const List<double> playbackSpeeds = [0.75, 1.0, 1.25, 1.5, 2.0];

/// How far the skip buttons jump.
const Duration skipStep = Duration(seconds: 10);

class PlayerService extends Notifier<PlayerState> {
  late PlayerBackend _backend;
  late Duration _loadTimeout;
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  /// Playback position of the current entry. Listen to it only on the card
  /// that is playing (ValueListenableBuilder), so other cards do not rebuild.
  late final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);

  /// Bumped on every toggle/stop, so a load that finishes late is ignored.
  int _generation = 0;

  /// True when the current entry's source loaded and can be played or paused.
  bool _loaded = false;

  @override
  PlayerState build() {
    _backend = ref.read(playerBackendFactoryProvider)();
    _loadTimeout = ref.read(playerLoadTimeoutProvider);

    _subscriptions
      ..add(_backend.playingStream.listen((playing) {
        state = state.copyWith(isPlaying: playing);
      }))
      ..add(_backend.completedStream.listen((done) {
        if (done) _onCompleted();
      }))
      ..add(_backend.positionStream.listen((p) => position.value = p))
      ..add(_backend.errorStream.listen(_onPlaybackError));

    ref.onDispose(() {
      _generation++;
      for (final subscription in _subscriptions) {
        subscription.cancel();
      }
      _subscriptions.clear();
      unawaited(_try(() => _backend.dispose()));
      position.dispose();
    });

    return const PlayerState();
  }

  /// Plays [entryId], or pauses it when it is already playing. Any other
  /// entry is stopped first. A null [uriOrPath] means the entry has no file
  /// (state `fileMissing`). With [startAt] a new source starts playing from
  /// that point (a loaded entry seeks there and plays). Never throws.
  Future<void> toggle(
    String entryId,
    String? uriOrPath, {
    Duration? startAt,
  }) async {
    if (entryId == state.currentEntryId && _loaded) {
      if (startAt != null) {
        await seek(startAt);
        if (!state.isPlaying) {
          state = state.copyWith(isPlaying: true);
          _backend.play();
        }
        return;
      }
      if (state.isPlaying) {
        state = state.copyWith(isPlaying: false);
        await _try(() => _backend.pause());
      } else {
        state = state.copyWith(isPlaying: true);
        _backend.play();
      }
      return;
    }
    await _loadAndPlay(entryId, uriOrPath, startAt: startAt);
  }

  /// True when [entryId] is the current entry and its source is loaded
  /// (playing or paused), so it can seek without loading.
  bool isLoaded(String entryId) =>
      _loaded && state.currentEntryId == entryId;

  /// Length of the loaded source, or null when nothing is loaded or unknown.
  Duration? get loadedDuration => _loaded ? _backend.duration : null;

  /// Stops playback and clears the current entry.
  Future<void> stop() async {
    _generation++;
    _loaded = false;
    await _try(() => _backend.stop());
    position.value = Duration.zero;
    state = const PlayerState();
  }

  /// Clears the "missing file" / error state of [entryId], e.g. after a new
  /// file was linked to it. Does nothing when another entry is current or the
  /// entry has no error.
  Future<void> clearErrorFor(String entryId) async {
    if (state.currentEntryId != entryId) return;
    if (!state.fileMissing && state.error == null) return;
    await stop();
  }

  /// Moves the playhead of the current entry. Ignored when nothing is loaded.
  Future<void> seek(Duration target) async {
    if (!_loaded) return;
    await _try(() => _backend.seek(target));
    position.value = target;
  }

  /// Sets the playback speed of the loaded entry. Ignored when nothing is
  /// loaded; the speed goes back to 1x when another entry loads.
  Future<void> setSpeed(double speed) async {
    if (!_loaded) return;
    state = PlayerState(
      currentEntryId: state.currentEntryId,
      isPlaying: state.isPlaying,
      speed: speed,
    );
    await _try(() => _backend.setSpeed(speed));
  }

  /// Moves to the next speed in [playbackSpeeds] (wraps around).
  Future<void> cycleSpeed() async {
    final i = playbackSpeeds.indexOf(state.speed);
    await setSpeed(playbackSpeeds[(i + 1) % playbackSpeeds.length]);
  }

  /// Jumps by [delta] (negative goes back), clamped to 0..duration.
  Future<void> skip(Duration delta) async {
    if (!_loaded) return;
    var target = position.value + delta;
    final total = _backend.duration;
    if (total != null && target > total) target = total;
    if (target < Duration.zero) target = Duration.zero;
    await seek(target);
  }

  Future<void> _loadAndPlay(
    String entryId,
    String? uriOrPath, {
    Duration? startAt,
  }) async {
    final generation = ++_generation;
    _loaded = false;
    await _try(() => _backend.stop());
    await _try(() => _backend.setSpeed(1.0));
    position.value = Duration.zero;

    if (uriOrPath == null) {
      state = PlayerState(currentEntryId: entryId, fileMissing: true);
      return;
    }

    state = PlayerState(currentEntryId: entryId, loading: true);
    try {
      await _backend.setSource(uriOrPath).timeout(_loadTimeout);
      if (generation != _generation) return;
      if (startAt != null && startAt > Duration.zero) {
        await _try(() => _backend.seek(startAt));
        if (generation != _generation) return;
        position.value = startAt;
      }
      _loaded = true;
      state = PlayerState(currentEntryId: entryId, isPlaying: true);
      _backend.play();
    } catch (e, s) {
      if (generation != _generation) return;
      AppLog.error('PLAYER', e, s);
      unawaited(_try(() => _backend.stop()));
      state = PlayerState(currentEntryId: entryId, error: playbackErrorText);
    }
  }

  void _onCompleted() {
    position.value = Duration.zero;
    state = state.copyWith(isPlaying: false);
    // just_audio keeps `playing` true after the end, so seeking back would
    // start the entry again on its own: pause first, then rewind, so the next
    // tap plays from the start.
    unawaited(_try(() async {
      await _backend.pause();
      await _backend.seek(Duration.zero);
    }));
  }

  void _onPlaybackError(Object error) {
    if (state.currentEntryId == null) return;
    AppLog.error('PLAYER', error);
    _loaded = false;
    state = PlayerState(
      currentEntryId: state.currentEntryId,
      error: playbackErrorText,
    );
  }

  /// Runs a backend call; a failure is logged, never thrown into the UI.
  Future<void> _try(Future<void> Function() action) async {
    try {
      await action();
    } catch (e, s) {
      AppLog.error('PLAYER', e, s);
    }
  }
}
