import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/log.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lucid_log_test');
  });

  tearDown(() async {
    AppLog.uninstallErrorHandlers();
    await dir.delete(recursive: true);
  });

  test('an error reported by the framework is written to lucid.log', () async {
    final log = await AppLog.open(directory: dir);
    AppLog.installErrorHandlers();

    FlutterError.reportError(FlutterErrorDetails(
      exception: StateError('celowy-blad-testowy'),
      library: 'lucid test',
    ));
    await log.flush();

    final text = await File(log.path).readAsString();
    expect(log.path, endsWith('lucid.log'));
    expect(text, contains('[ERROR] FLUTTER'));
    expect(text, contains('celowy-blad-testowy'));
  });

  test('AppLog.error writes a line with tag and stack', () async {
    final log = await AppLog.open(directory: dir);

    AppLog.error('TEST', StateError('zapis'), StackTrace.current);
    await log.flush();

    final text = await File(log.path).readAsString();
    expect(text, contains('[ERROR] TEST: Bad state: zapis'));
    expect(text, contains('log_test.dart'));
  });

  test('the file rolls over to lucid.log.1 past 1 MB and stays small', () async {
    final log = await AppLog.open(directory: dir);
    final big = 'x' * 20000;
    for (var i = 0; i < 60; i++) {
      AppLog.error('BIG', big);
    }
    await log.flush();

    final old = File('${dir.path}${Platform.pathSeparator}lucid.log.1');
    expect(old.existsSync(), isTrue);
    expect(File(log.path).lengthSync(), lessThanOrEqualTo(AppLog.maxBytes));
  });
}
