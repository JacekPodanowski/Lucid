import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:lucid/core/exit_info.dart';
import 'package:lucid/core/keyboard.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/smooth_check_screen.dart';
import 'package:lucid/features/recorder/recorder_screen.dart';
import 'package:lucid/features/settings/asr_benchmark_screen.dart';
import 'package:lucid/features/shell/app_shell.dart';
import 'package:lucid/theme/app_theme.dart';

void main() {
  // Errors that escape every other handler go to lucid.log as well.
  runZonedGuarded(_startApp, (error, stack) {
    AppLog.error('ZONE', error, stack);
  });
}

Future<void> _startApp() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Outfit is bundled in assets/google_fonts: never fetch fonts at runtime.
  GoogleFonts.config.allowRuntimeFetching = false;
  // Independent start-up work runs side by side.
  await Future.wait([AppLog.init(), initializeDateFormatting('pl_PL', null)]);
  Intl.defaultLocale = 'pl_PL';

  KeyboardBackHandler.attach(); // before runApp: sees back presses first
  runApp(const ProviderScope(child: LucidApp()));
  // After the first frame: log why the previous run ended (crash log).
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final log = AppLog.instance;
    if (log != null && Platform.isAndroid) {
      unawaited(logPreviousExits(directory: File(log.path).parent));
    }
  });
}

class LucidApp extends StatelessWidget {
  const LucidApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Lucid',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme.copyWith(
        pageTransitionsTheme: lucidPageTransitionsTheme(),
      ),
      locale: const Locale('pl', 'PL'),
      // One central keyboard handler (lib/core/keyboard.dart).
      builder: (context, child) =>
          KeyboardDismisser(child: child ?? const SizedBox.shrink()),
      navigatorObservers: [KeyboardNavigatorObserver()],
      home: const AppShell(),
      // Debug and profile builds only. `flutter run --profile --route=/smooth`
      // opens the smoothness check directly.
      routes: kReleaseMode
          ? const {}
          : {
              '/smooth': (context) => const SmoothCheckScreen(),
              // New journal list on the real database, `flutter run --profile --route=/journal`.
              '/journal': (context) => const Scaffold(body: JournalScreen()),
              // Speech-model benchmark, `flutter run --profile --route=/asr-benchmark`.
              '/asr-benchmark': (context) => const AsrBenchmarkScreen(),
              // New recorder (T-13), `flutter run --profile --route=/recorder`.
              '/recorder': (context) => const RecorderScreen(),
            },
    );
  }
}
