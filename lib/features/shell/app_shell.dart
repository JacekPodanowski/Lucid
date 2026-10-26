import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucid/features/migration/wav_migration.dart';
import 'package:lucid/core/keyboard.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/features/calendar/calendar_screen.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/journal_selection.dart';
import 'package:lucid/features/recorder/leftover_recovery.dart';
import 'package:lucid/features/recorder/recorder_screen.dart';
import 'package:lucid/features/search/search_screen.dart';
import 'package:lucid/features/settings/settings_screen.dart';
import 'package:lucid/features/transcription/transcription_service.dart';
import 'package:lucid/features/waveform/peaks_backfill.dart';

/// Tab indexes of the bottom bar.
const int kTabJournal = 0;
const int kTabCalendar = 1;
const int kTabSearch = 2;
const int kTabSettings = 3;

/// The selected tab. Only the shell writes it.
final shellTabProvider = StateProvider<int>((ref) => kTabJournal);

/// Main app shell: four tabs (journal, calendar, search, settings) and the
/// record button in the bottom bar. Tabs are built the first time they are
/// opened, so the start only builds the journal.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell>
    with WidgetsBindingObserver {
  final Set<int> _built = {kTabJournal};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // NOTE Opus 1: changed for T-11: transcription starts after the first
    // frame (fast queue, quality job queued if anything waits).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(transcriptionServiceProvider).start();
      // NOTE Sonnet 4: T-42 waveforms for old recordings, low priority.
      if (mounted) unawaited(ref.read(peaksBackfillProvider).run());
      // Old WAV recordings are converted to m4a quietly, a while after launch.
      Future<void>.delayed(const Duration(seconds: 20), () {
        if (mounted && Platform.isAndroid) {
          unawaited(ref.read(wavMigrationControllerProvider.notifier).run());
        }
      });
      // NOTE Sonnet 8: T-52 offers to save/discard recordings a crash left behind.
      if (mounted) unawaited(offerLeftoverRecovery(context, ref));
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Auto-backup (T-25): nothing to do here. Every change queues a WorkManager
    // job 5 minutes ahead (BackupService.scheduleAutoBackup), which also runs
    // when the app is closed, so going to the background writes nothing.
  }

  void _select(int index) {
    closeKeyboard();
    setState(() => _built.add(index));
    ref.read(shellTabProvider.notifier).state = index;
  }

  Future<void> _record() async {
    final id = await Navigator.of(
      context,
    ).push<int>(MaterialPageRoute<int>(builder: (_) => const RecorderScreen()));
    if (!mounted) return;
    // A saved recording shows at the top of the journal.
    if (id != null) {
      _select(kTabJournal);
      ref.read(journalScrollToTopRequestProvider.notifier).state++;
    }
  }

  /// Back: first to the journal tab, then asks before leaving the app.
  Future<void> _onBack() async {
    final tab = ref.read(shellTabProvider);
    // NOTE Sonnet 12 (T-57): back closes the journal's selection mode first.
    if (tab == kTabJournal && closeJournalSelection(ref)) return;
    if (tab != kTabJournal) {
      _select(kTabJournal);
      return;
    }
    final exit = await showLucidDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Wyjść z aplikacji?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('NIE', style: TextStyle(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text(
              'TAK',
              style: TextStyle(
                color: kAccentPurple,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (exit == true) await SystemNavigator.pop();
  }

  Widget _tab(int index) {
    if (!_built.contains(index)) return const SizedBox.shrink();
    return switch (index) {
      kTabJournal => const SafeArea(bottom: false, child: JournalScreen()),
      kTabCalendar => const SafeArea(bottom: false, child: CalendarScreen()),
      kTabSearch => const SearchScreen(),
      _ => const SafeArea(bottom: false, child: SettingsScreen()),
    };
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(shellTabProvider);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_onBack());
      },
      child: Scaffold(
        backgroundColor: AppTheme.background,
        body: TabFade(
          index: current,
          child: IndexedStack(
            index: current,
            children: [for (var i = 0; i < 4; i++) _tab(i)],
          ),
        ),
        bottomNavigationBar: _BottomBar(
          current: current,
          onSelect: (index) {
            // Tapping the journal tab again scrolls it to the newest day.
            if (index == kTabJournal && current == kTabJournal) {
              ref.read(journalScrollToTopRequestProvider.notifier).state++;
            } else {
              _select(index);
            }
          },
          onRecord: _record,
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.current,
    required this.onSelect,
    required this.onRecord,
  });

  final int current;
  final ValueChanged<int> onSelect;
  final VoidCallback onRecord;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 70,
      decoration: BoxDecoration(
        color: const Color(0xFF0A0A0A),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.05)),
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _navIcon(Icons.list_rounded, 'Dziennik', kTabJournal),
              _navIcon(Icons.calendar_today_rounded, 'Kalendarz', kTabCalendar),
              Semantics(
                button: true,
                label: 'Nagraj sen',
                child: PressScale(
                  onTap: onRecord,
                  child: Container(
                    height: 50,
                    width: 50,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: AppTheme.primaryGradient,
                      boxShadow: [
                        BoxShadow(
                          color: kAccentPurple.withValues(alpha: 0.3),
                          blurRadius: 10,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.mic_rounded,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                ),
              ),
              _navIcon(Icons.search_rounded, 'Szukaj', kTabSearch),
              _navIcon(
                Icons.person_outline_rounded,
                'Ustawienia',
                kTabSettings,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navIcon(IconData icon, String tooltip, int index) {
    final active = current == index;
    return Builder(
      builder: (context) {
        final d = motionDuration(context);
        return Stack(
          alignment: Alignment.bottomCenter,
          children: [
            IconButton(
              tooltip: tooltip,
              icon: AnimatedScale(
                scale: active ? 1.12 : 1,
                duration: d,
                curve: kMotionCurve,
                child: Icon(
                  icon,
                  color: active
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.3),
                  size: 26,
                  shadows: active
                      ? const [
                          Shadow(color: Colors.white, blurRadius: 10),
                          Shadow(color: kAccentPurple, blurRadius: 20),
                        ]
                      : const [],
                ),
              ),
              onPressed: () => onSelect(index),
            ),
            // Indicator dot that grows in under the active tab.
            Positioned(
              bottom: 2,
              child: IgnorePointer(
                child: AnimatedContainer(
                  key: Key('tab-indicator-$index'),
                  duration: d,
                  curve: kMotionCurve,
                  width: active ? 16 : 0,
                  height: 3,
                  decoration: BoxDecoration(
                    color: kAccentPurple,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
