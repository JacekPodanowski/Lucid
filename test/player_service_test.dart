import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/features/journal/player_service.dart';

/// Fake player: records every call and lets the test emit events.
class FakeBackend implements PlayerBackend {
  final List<String> calls = [];
  final Set<String> brokenSources = {};
  bool hangOnLoad = false;
  bool disposed = false;

  final _playing = StreamController<bool>.broadcast(sync: true);
  final _completed = StreamController<bool>.broadcast(sync: true);
  final _position = StreamController<Duration>.broadcast(sync: true);
  final _errors = StreamController<Object>.broadcast(sync: true);

  @override
  Future<void> setSource(String uriOrPath) async {
    calls.add('load:$uriOrPath');
    if (hangOnLoad) return Completer<void>().future;
    if (brokenSources.contains(uriOrPath)) {
      throw StateError('uszkodzony plik');
    }
  }

  @override
  void play() {
    calls.add('play');
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek:${position.inMilliseconds}');
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    _playing.add(false);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }

  /// Every speed the service set, in order (not part of [calls]).
  final List<double> speeds = [];

  @override
  Duration? duration;

  @override
  Future<void> setSpeed(double speed) async => speeds.add(speed);

  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  Stream<bool> get completedStream => _completed.stream;

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Object> get errorStream => _errors.stream;

  void emitPosition(Duration d) => _position.add(d);
  void emitCompleted() => _completed.add(true);
  void emitError(Object e) => _errors.add(e);
}

ProviderContainer makeContainer(
  FakeBackend fake, {
  Duration loadTimeout = const Duration(seconds: 5),
}) {
  final container = ProviderContainer(overrides: [
    playerBackendFactoryProvider.overrideWithValue(() => fake),
    playerLoadTimeoutProvider.overrideWithValue(loadTimeout),
  ]);
  // Keep the notifier alive for the whole test.
  container.listen(playerServiceProvider, (_, __) {});
  return container;
}

void main() {
  late FakeBackend fake;
  late ProviderContainer container;

  PlayerService service() => container.read(playerServiceProvider.notifier);
  PlayerState state() => container.read(playerServiceProvider);

  setUp(() {
    fake = FakeBackend();
    container = makeContainer(fake);
  });

  tearDown(() {
    container.dispose();
  });

  test('first toggle loads and plays, second pauses, third resumes', () async {
    await service().toggle('a', '/music/a.m4a');
    expect(state().currentEntryId, 'a');
    expect(state().isPlaying, isTrue);
    expect(state().error, isNull);

    await service().toggle('a', '/music/a.m4a');
    expect(state().isPlaying, isFalse);
    expect(state().currentEntryId, 'a');

    await service().toggle('a', '/music/a.m4a');
    expect(state().isPlaying, isTrue);
    expect(fake.calls, [
      'stop',
      'load:/music/a.m4a',
      'play',
      'pause',
      'play',
    ]);
  });

  test('tapping another entry stops the first and plays the second', () async {
    await service().toggle('a', '/music/a.m4a');
    await service().toggle('b', '/music/b.m4a');

    expect(state().currentEntryId, 'b');
    expect(state().isPlayingEntry('a'), isFalse);
    expect(state().isPlayingEntry('b'), isTrue);
    final secondLoad = fake.calls.indexOf('load:/music/b.m4a');
    expect(fake.calls.sublist(0, secondLoad), contains('stop'));
  });

  test('stop clears the current entry and resets the position', () async {
    await service().toggle('a', '/music/a.m4a');
    fake.emitPosition(const Duration(seconds: 3));
    expect(service().position.value, const Duration(seconds: 3));

    await service().stop();

    expect(state().currentEntryId, isNull);
    expect(state().isPlaying, isFalse);
    expect(service().position.value, Duration.zero);
    expect(fake.calls.last, 'stop');
  });

  test('a null file gives fileMissing and never touches the player', () async {
    await service().toggle('a', null);

    expect(state().fileMissingFor('a'), isTrue);
    expect(state().errorFor('a'), isNull);
    expect(state().isPlaying, isFalse);
    expect(fake.calls.where((c) => c.startsWith('load:')), isEmpty);
  });

  test('a source that fails to load sets the Polish error and does not throw',
      () async {
    fake.brokenSources.add('/music/broken.m4a');

    await expectLater(
      service().toggle('a', '/music/broken.m4a'),
      completes,
    );

    expect(state().errorFor('a'), playbackErrorText);
    expect(state().errorFor('other'), isNull);
    expect(state().isPlaying, isFalse);
    expect(state().loading, isFalse);
  });

  test('a load that hangs times out into the error state', () async {
    container.dispose();
    fake = FakeBackend()..hangOnLoad = true;
    container = makeContainer(fake, loadTimeout: const Duration(milliseconds: 50));

    await service().toggle('a', '/music/slow.m4a');

    expect(state().errorFor('a'), playbackErrorText);
    expect(state().isPlaying, isFalse);
  });

  test('after an error, tapping the same entry retries the load', () async {
    fake.brokenSources.add('/music/a.m4a');
    await service().toggle('a', '/music/a.m4a');
    expect(state().error, isNotNull);

    fake.brokenSources.clear();
    await service().toggle('a', '/music/a.m4a');

    expect(state().error, isNull);
    expect(state().isPlaying, isTrue);
  });

  test('a playback error during play sets the error for the current entry',
      () async {
    await service().toggle('a', '/music/a.m4a');
    fake.emitError(StateError('przerwane'));

    expect(state().errorFor('a'), playbackErrorText);
    expect(state().isPlaying, isFalse);
  });

  test('completion resets the position and rewinds the source', () async {
    await service().toggle('a', '/music/a.m4a');
    fake.emitPosition(const Duration(seconds: 9));
    fake.emitCompleted();

    expect(state().isPlaying, isFalse);
    expect(service().position.value, Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // Paused first (just_audio keeps `playing` true at the end, so a bare seek
    // would restart it on its own), then rewound.
    expect(fake.calls.sublist(fake.calls.length - 2), ['pause', 'seek:0']);
    expect(state().isPlaying, isFalse);
  });

  test('position updates reach the shared ValueNotifier', () async {
    await service().toggle('a', '/music/a.m4a');
    fake.emitPosition(const Duration(milliseconds: 1500));
    expect(service().position.value, const Duration(milliseconds: 1500));
  });

  test('clearErrorFor clears the missing state of that entry only', () async {
    await service().toggle('a', null);
    expect(state().fileMissingFor('a'), isTrue);

    await service().clearErrorFor('b'); // another entry: untouched
    expect(state().fileMissingFor('a'), isTrue);

    await service().clearErrorFor('a');
    expect(state().fileMissingFor('a'), isFalse);
    expect(state().currentEntryId, isNull);
  });

  test('clearErrorFor keeps a healthy playing entry', () async {
    await service().toggle('a', '/music/a.m4a');
    await service().clearErrorFor('a');
    expect(state().isPlayingEntry('a'), isTrue);
  });

  test('skip moves by 10 s and clamps to 0..duration', () async {
    fake.duration = const Duration(seconds: 30);
    await service().toggle('a', '/music/a.m4a');

    fake.emitPosition(const Duration(seconds: 5));
    await service().skip(-skipStep);
    expect(fake.calls.last, 'seek:0');
    expect(service().position.value, Duration.zero);

    fake.emitPosition(const Duration(seconds: 12));
    await service().skip(skipStep);
    expect(fake.calls.last, 'seek:22000');

    fake.emitPosition(const Duration(seconds: 25));
    await service().skip(skipStep);
    expect(fake.calls.last, 'seek:30000');
  });

  test('skip does nothing when nothing is loaded', () async {
    await service().skip(skipStep);
    expect(fake.calls.where((c) => c.startsWith('seek')), isEmpty);
  });

  test('speed cycles, is kept while paused and resets for another entry',
      () async {
    await service().toggle('a', '/music/a.m4a');
    expect(state().speed, 1.0);

    await service().cycleSpeed();
    expect(state().speed, 1.25);
    expect(fake.speeds.last, 1.25);

    await service().toggle('a', '/music/a.m4a'); // pause
    await service().toggle('a', '/music/a.m4a'); // resume
    expect(state().speed, 1.25);

    await service().setSpeed(2.0);
    await service().cycleSpeed(); // wraps around
    expect(state().speed, 0.75);

    await service().setSpeed(1.5);
    await service().toggle('b', '/music/b.m4a');
    expect(state().speed, 1.0);
    expect(fake.speeds.last, 1.0);
  });

  test('setSpeed is ignored when nothing is loaded', () async {
    await service().setSpeed(2.0);
    expect(state().speed, 1.0);
    expect(fake.speeds, isEmpty);
  });

  test('disposing the provider disposes the player', () async {
    await service().toggle('a', '/music/a.m4a');
    container.dispose();
    expect(fake.disposed, isTrue);
    // Recreate so tearDown's dispose has a live container to dispose.
    container = makeContainer(FakeBackend());
  });
}
