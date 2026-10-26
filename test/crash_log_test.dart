import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/exit_info.dart';
import 'package:lucid/core/log.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lucid_crash_test');
  });
  tearDown(() => dir.delete(recursive: true));

  test('errors go to both logs, info only to the normal log', () async {
    final log = await AppLog.open(directory: dir);
    AppLog.info('T', 'zwykla linia');
    AppLog.error('T', StateError('blad-x'), StackTrace.current);
    await log.flush();

    final main = await File(log.path).readAsString();
    final crash = await File(log.crashPath).readAsString();
    expect(log.crashPath, endsWith('lucid_crash.log'));
    expect(main, contains('zwykla linia'));
    expect(main, contains('blad-x'));
    expect(crash, contains('blad-x'));
    expect(crash, isNot(contains('zwykla linia')));
  });

  test('the crash log rolls over at its size limit', () async {
    final log = await AppLog.open(directory: dir);
    final big = 'x' * 100000;
    for (var i = 0; i < 12; i++) {
      AppLog.error('T', big);
    }
    await log.flush();
    expect(File('${log.crashPath}.1').existsSync(), isTrue);
    expect(
      File(log.crashPath).lengthSync(),
      lessThanOrEqualTo(AppLog.crashMaxBytes),
    );
  });

  test('previous exits: abnormal ones reach the crash log once', () async {
    final log = await AppLog.open(directory: dir);
    final exits = [
      const ExitRecord(timestamp: 1000, reason: 'USER_REQUESTED'),
      const ExitRecord(
        timestamp: 2000,
        reason: 'ANR',
        description: 'input dispatching timed out',
        rssKb: 512 * 1024,
      ),
    ];
    final first = await logPreviousExits(
      fetch: () async => exits,
      directory: dir,
    );
    await log.flush();
    expect(first, 2);
    final crash = await File(log.crashPath).readAsString();
    expect(crash, contains('ANR'));
    expect(crash, contains('input dispatching timed out'));
    expect(crash, isNot(contains('USER_REQUESTED')));
    expect(await File(log.path).readAsString(), contains('USER_REQUESTED'));

    final again = await logPreviousExits(
      fetch: () async => exits,
      directory: dir,
    );
    expect(again, 0);
  });

  test('a failing platform call never throws', () async {
    await AppLog.open(directory: dir);
    final n = await logPreviousExits(
      fetch: () async => throw StateError('no channel'),
      directory: dir,
    );
    expect(n, 0);
  });
}
