import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/features/journal/model_banner.dart';
import 'package:lucid/features/journal/transcribing_indicator.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/category_repository.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/calendar/moon_icon.dart';
import 'package:lucid/features/journal/entry_card.dart';
import 'package:lucid/features/journal/entry_detail_screen.dart';
import 'package:lucid/features/journal/journal_selection.dart';
import 'package:lucid/features/journal/player_service.dart';

/// Category colour when an entry has no category (or its colour is unreadable).
const Color kDefaultCategoryColor = Color(0xFF8E2DE2);

/// Days requested from the database per page while scrolling.
const int kJournalDaysPerPage = 14;

/// Start loading the next page when fewer pixels than this are left below.
const double kLoadMoreDistance = 1200;

/// Bump this to scroll the journal to the newest day.
final journalScrollToTopRequestProvider = StateProvider<int>((ref) => 0);

final journalCategoriesProvider = StreamProvider<List<Category>>(
  (ref) => ref.watch(categoryRepositoryV2Provider).watchAll(),
);

/// Entries of one calendar day, newest first. One stream per visible day.
final dayEntriesProvider = StreamProvider.autoDispose
    .family<List<Entry>, DateTime>(
      (ref, day) => ref.watch(entryRepositoryV2Provider).watchDay(day),
    );

/// True while the journal shows only favourite entries. Session only: it is
/// not saved and the calendar and search ignore it.
final journalOnlyFavoritesProvider = StateProvider<bool>((ref) => false);

/// Category the journal is narrowed to (null = all). Set from Settings when a
/// category is tapped; session only, like the favourites filter.
final journalCategoryFilterProvider = StateProvider<int?>((ref) => null);

/// Entries of one day for the journal list: [dayEntriesProvider], narrowed to
/// favourites while the filter is on.
final journalDayEntriesProvider = StreamProvider.autoDispose
    .family<List<Entry>, DateTime>((ref, day) {
      final onlyFavorites = ref.watch(journalOnlyFavoritesProvider);
      final categoryId = ref.watch(journalCategoryFilterProvider);
      return ref
          .watch(entryRepositoryV2Provider)
          .watchDay(day, onlyFavorites: onlyFavorites, categoryId: categoryId);
    });

/// The journal: days newest first, each day with its entries. Days are loaded
/// in pages from the database while the user scrolls down. Today is always
/// the first section; it shows nothing while it has no entries.
class JournalScreen extends ConsumerStatefulWidget {
  const JournalScreen({super.key});

  @override
  ConsumerState<JournalScreen> createState() => _JournalScreenState();
}

class _JournalScreenState extends ConsumerState<JournalScreen> {
  final ScrollController _controller = ScrollController();
  late final DateTime _today = _dayOf(DateTime.now());

  /// Newest first. `_days.first` is today.
  late final List<DateTime> _days = [_today];
  bool _hasMore = true;
  bool _loading = false;

  /// Days loaded from the database (older than today).
  int _olderCount = 0;

  /// Last entries seen per day. A day that scrolled out of the list closes its
  /// stream (autoDispose); this keeps its height stable until the stream is
  /// back, so the list does not jump when scrolling up.
  final Map<DateTime, List<Entry>> _lastSeen = {};

  @override
  void initState() {
    super.initState();
    _controller.addListener(_maybeLoadMore);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoadMore());
  }

  @override
  void dispose() {
    _controller.removeListener(_maybeLoadMore);
    _controller.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    if (!_hasMore || _loading || !_controller.hasClients) return;
    // The first frame can have a position without dimensions yet.
    if (!_controller.position.hasContentDimensions) return;
    if (_controller.position.extentAfter < kLoadMoreDistance) {
      _loadMore();
    }
  }

  /// The favourites filter changed: forget the loaded days and start again.
  void _resetPaging() {
    _generation++;
    // A selection from the old filter could hide entries: leave the mode.
    ref.read(journalSelectionProvider.notifier).clear();
    setState(() {
      _lastSeen.clear();
      _days
        ..clear()
        ..add(_today);
      _olderCount = 0;
      _hasMore = true;
      _loading = false;
    });
    if (_controller.hasClients) _controller.jumpTo(0);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoadMore());
  }

  /// Bumped on every filter change, so a page that finishes late is dropped.
  int _generation = 0;

  Future<void> _loadMore() async {
    if (_loading) return;
    final generation = _generation;
    setState(() => _loading = true);
    final repo = ref.read(entryRepositoryV2Provider);
    final onlyFavorites = ref.read(journalOnlyFavoritesProvider);
    final categoryId = ref.read(journalCategoryFilterProvider);
    final found = <DateTime>[];
    var hasMore = true;
    try {
      var cursor = _days.last;
      while (found.length < kJournalDaysPerPage) {
        final previous = await repo.previousDayWithEntries(
          cursor,
          onlyFavorites: onlyFavorites,
          categoryId: categoryId,
        );
        if (generation != _generation) return;
        if (previous == null) {
          hasMore = false;
          break;
        }
        found.add(previous);
        cursor = previous;
      }
    } catch (e, s) {
      // Keep what is shown; the next scroll tries again.
      AppLog.error('JOURNAL', e, s);
      hasMore = _hasMore;
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _days.addAll(found);
      _olderCount += found.length;
      _hasMore = hasMore;
      _loading = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoadMore());
  }

  void _scrollToTop() {
    if (!_controller.hasClients) return;
    _controller.animateTo(
      0,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
    );
  }

  /// "Zaznacz wszystko": every entry of the days loaded so far (paging adds
  /// older days as the user scrolls; select all does not load more).
  Future<void> _selectAll() async {
    final ids = await ref
        .read(entryRepositoryV2Provider)
        .idsOfDays(
          _days,
          onlyFavorites: ref.read(journalOnlyFavoritesProvider),
          categoryId: ref.read(journalCategoryFilterProvider),
        );
    if (!mounted) return;
    ref.read(journalSelectionProvider.notifier).selectAll(ids);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(
      journalScrollToTopRequestProvider,
      (_, __) => _scrollToTop(),
    );

    ref.listen<bool>(journalOnlyFavoritesProvider, (_, __) => _resetPaging());
    ref.listen<int?>(journalCategoryFilterProvider, (_, __) => _resetPaging());
    final categoryFilter = ref.watch(journalCategoryFilterProvider);
    final onlyFavorites =
        ref.watch(journalOnlyFavoritesProvider) || categoryFilter != null;

    final todayCount =
        ref.watch(journalDayEntriesProvider(_today)).valueOrNull?.length ?? 0;
    final isEmpty = !_hasMore && _olderCount == 0 && todayCount == 0;
    if (isEmpty && !onlyFavorites) {
      return const CustomScrollView(
        slivers: [
          _JournalAppBar(),
          SliverToBoxAdapter(child: ModelBanner()),
          SliverFillRemaining(
            hasScrollBody: false,
            child: LucidSwitcher(
              child: Center(
                key: ValueKey('empty'),
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Text(
                    'Jeszcze nic nie zapisano.\nNagraj pierwszy sen.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    if (isEmpty) {
      return Column(
        children: [
          const _JournalHeader(),
          const _CategoryFilterChip(),
          Expanded(
            child: LucidSwitcher(
              child: Center(
                key: const ValueKey('no-favorites'),
                child: Text(
                  categoryFilter != null ? 'Brak wpisów w tej kategorii' : 'Brak ulubionych',
                  style: TextStyle(color: AppTheme.textSecondary),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return CustomScrollView(
      controller: _controller,
      slivers: [
        _JournalAppBar(onSelectAll: _selectAll),
        const SliverToBoxAdapter(child: ModelBanner()),
        const SliverToBoxAdapter(child: _CategoryFilterChip()),
        // Built lazily, one row per day: only days near the viewport exist.
        SliverList.builder(
          itemCount: _days.length,
          itemBuilder: (context, i) => _DaySection(
            key: ValueKey(_days[i]),
            day: _days[i],
            lastSeen: _lastSeen,
          ),
        ),
        if (_loading) const SliverToBoxAdapter(child: SizedBox(height: 48)),
        // Room for the bottom bar.
        const SliverToBoxAdapter(child: SizedBox(height: 120)),
      ],
    );
  }
}

/// "Kategoria: X ✕" while the journal is narrowed to one category (set from
/// Settings); the cross shows every entry again.
class _CategoryFilterChip extends ConsumerWidget {
  const _CategoryFilterChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = ref.watch(journalCategoryFilterProvider);
    if (id == null) return const SizedBox.shrink();
    final cats =
        ref.watch(journalCategoriesProvider).valueOrNull ?? const <Category>[];
    final cat = cats.where((c) => c.id == id).firstOrNull;
    final color = cat == null
        ? kAccentPurple
        : Color(int.tryParse(cat.colorHex.replaceFirst('#', '0xFF')) ??
            kAccentPurple.toARGB32());
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: InputChip(
          key: const Key('category-filter-chip'),
          label: Text(cat?.name ?? 'Kategoria'),
          labelStyle: TextStyle(color: color, fontWeight: FontWeight.bold),
          backgroundColor: AppTheme.surface,
          side: BorderSide(color: color.withValues(alpha: 0.6)),
          deleteIcon: const Icon(Icons.close_rounded, size: 18),
          deleteButtonTooltipMessage: 'Pokaż wszystkie wpisy',
          onDeleted: () =>
              ref.read(journalCategoryFilterProvider.notifier).state = null,
        ),
      ),
    );
  }
}

/// Top row of the journal with the favourites filter (star, like the detail screen).
class _JournalHeader extends ConsumerWidget {
  const _JournalHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(journalOnlyFavoritesProvider);
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: IconButton(
          tooltip: on ? 'Pokaż wszystkie' : 'Tylko ulubione',
          icon: Icon(
            on ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: on ? kAccentPurple : AppTheme.textSecondary,
          ),
          onPressed: () =>
              ref.read(journalOnlyFavoritesProvider.notifier).state = !on,
        ),
      ),
    );
  }
}

/// The original app's collapsing header: "LUCID" over logo2.jpeg that
/// fades to black, with the favourites filter on the right. The picture is a
/// still image (decoded at screen width), so scrolling costs nothing extra.
class _JournalAppBar extends ConsumerWidget {
  const _JournalAppBar({this.onSelectAll});

  /// "Zaznacz wszystko" in the selection mode.
  final VoidCallback? onSelectAll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(journalOnlyFavoritesProvider);
    final count = ref.watch(journalSelectionProvider.select((s) => s.length));
    final selecting = count > 0;
    return SliverAppBar(
      expandedHeight: on ? 120 : 180,
      pinned: true,
      backgroundColor: AppTheme.background,
      surfaceTintColor: Colors.transparent,
      automaticallyImplyLeading: false,
      leading: selecting
          ? IconButton(
              tooltip: 'Zakończ zaznaczanie',
              icon: const Icon(Icons.close_rounded),
              onPressed: () =>
                  ref.read(journalSelectionProvider.notifier).clear(),
            )
          : null,
      // The hero header stays; in the mode the toolbar carries the title.
      title: selecting
          ? FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                'Zaznaczono: $count',
                style: GoogleFonts.outfit(
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  color: AppTheme.textPrimary,
                ),
              ),
            )
          : null,
      actions: selecting
          ? [
              IconButton(
                tooltip: 'Zaznacz wszystko',
                icon: const Icon(Icons.select_all_rounded),
                onPressed: onSelectAll,
              ),
              IconButton(
                tooltip: 'Udostępnij',
                icon: const Icon(Icons.ios_share_rounded),
                onPressed: () => shareSelected(context, ref),
              ),
              IconButton(
                tooltip: 'Zmień kategorię',
                icon: const Icon(Icons.label_outline_rounded),
                onPressed: () => changeSelectedCategory(context, ref),
              ),
              IconButton(
                tooltip: 'Usuń zaznaczone',
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  color: Colors.redAccent,
                ),
                onPressed: () => deleteSelected(context, ref),
              ),
            ]
          : [
        IconButton(
          tooltip: on ? 'Pokaż wszystkie' : 'Tylko ulubione',
          icon: Icon(
            on ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: on ? kAccentPurple : AppTheme.textSecondary,
          ),
          onPressed: () =>
              ref.read(journalOnlyFavoritesProvider.notifier).state = !on,
        ),
        const SizedBox(width: 4),
      ],
      flexibleSpace: FlexibleSpaceBar(
        centerTitle: false,
        titlePadding: const EdgeInsets.only(left: 20, bottom: 16),
        title: selecting ? null : Semantics(
          header: true,
          child: Text(
            on ? 'ULUBIONE' : 'LUCID',
            style: GoogleFonts.outfit(
              fontWeight: FontWeight.w900,
              letterSpacing: on ? 4 : 8,
              fontSize: 20,
              color: AppTheme.textPrimary,
            ),
          ),
        ),
        background: on
            ? null
            : RepaintBoundary(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.asset(
                      'assets/images/logo2.jpeg',
                      fit: BoxFit.cover,
                      cacheWidth: 720,
                      excludeFromSemantics: true,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.3),
                            AppTheme.background,
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// One day: a header and its entries. Renders nothing when the day has none.
class _DaySection extends ConsumerWidget {
  const _DaySection({super.key, required this.day, required this.lastSeen});

  final DateTime day;
  final Map<DateTime, List<Entry>> lastSeen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fresh = ref.watch(journalDayEntriesProvider(day)).valueOrNull;
    if (fresh != null) lastSeen[day] = fresh;
    final entries = fresh ?? lastSeen[day];
    if (entries == null || entries.isEmpty) return const SizedBox.shrink();
    final categories =
        ref.watch(journalCategoriesProvider).valueOrNull ?? const <Category>[];
    final colors = <int, Color>{
      for (final c in categories) c.id: _parseHex(c.colorHex),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The header's own line separates the days (original design).
        DayHeader(day: day),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              for (var i = 0; i < entries.length; i++) ...[
                if (i > 0) const SizedBox(height: 18),
                RepaintBoundary(
                  key: ValueKey(entries[i].id),
                  child: EntryTile(
                    selectable: true,
                    entry: entries[i],
                    categoryColor:
                        colors[entries[i].categoryId] ?? kDefaultCategoryColor,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Day header of the original app: "DZISIAJ", "WCZORAJ" or the weekday and
/// date in small spaced capitals, the moon mark on days with a moon phase,
/// and a thin line to the right edge. Static (the old shimmer is not kept).
class DayHeader extends StatelessWidget {
  const DayHeader({super.key, required this.day, this.now});

  final DateTime day;

  /// Today, for tests; defaults to the clock.
  final DateTime? now;

  /// "DZISIAJ", "WCZORAJ", "PIĄTEK, 16 PAŹDZIERNIKA" (with the year when it
  /// is not the current one).
  static String label(DateTime day, DateTime now) {
    final d = DateTime(day.year, day.month, day.day);
    final today = DateTime(now.year, now.month, now.day);
    if (d == today) return 'DZISIAJ';
    if (d == DateTime(today.year, today.month, today.day - 1)) {
      return 'WCZORAJ';
    }
    final pattern = d.year == today.year ? 'EEEE, d MMMM' : 'EEEE, d MMMM yyyy';
    return DateFormat(pattern, 'pl_PL').format(d).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
      child: Row(
        children: [
          Text(
            label(day, now ?? DateTime.now()),
            style: const TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 10,
              fontWeight: FontWeight.w900,
              letterSpacing: 2,
            ),
          ),
          const SizedBox(width: 12),
          MoonIcon(date: day, size: 14),
          const SizedBox(width: 16),
          const Expanded(child: Divider(height: 1, color: Colors.white10)),
        ],
      ),
    );
  }
}

/// One entry card wired to the shared player and the audio storage. Public so
/// the calendar and the search screen show entries the same way.
class EntryTile extends ConsumerWidget {
  const EntryTile({
    super.key,
    required this.entry,
    required this.categoryColor,
    this.selectable = false,
  });

  final Entry entry;
  final Color categoryColor;

  /// The journal list only: long press starts the multi-select mode (T-57).
  /// Calendar and search tiles are not selectable.
  final bool selectable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = entry.id.toString();
    // Rebuilds only when this card's own playback state changes.
    final playback = ref.watch(
      playerServiceProvider.select((s) => playbackOf(s, id)),
    );
    final isAudio = entry.audioFileName != null || entry.audioMissing;
    final storage = ref.read(audioStorageProvider);
    final name = entry.audioFileName;
    final showPosition =
        playback == CardPlayback.playing || playback == CardPlayback.paused;
    // Only this tile's own flag and the mode flag: toggling other tiles does
    // not rebuild it.
    final selected = selectable
        ? ref.watch(journalSelectionProvider.select((s) => s.contains(entry.id)))
        : false;
    final selecting = selectable
        ? ref.watch(journalSelectionProvider.select((s) => s.isNotEmpty))
        : false;

    return TranscribingBuilder(
      entry: entry,
      builder: (context, transcribing) => _card(
        context,
        ref,
        playback: playback,
        showPosition: showPosition,
        transcribing: transcribing,
        isAudio: isAudio,
        storage: storage,
        name: name,
        selected: selected,
        selecting: selecting,
      ),
    );
  }

  Widget _card(
    BuildContext context,
    WidgetRef ref, {
    required CardPlayback playback,
    required bool showPosition,
    required bool transcribing,
    required bool isAudio,
    required AudioStorage storage,
    required String? name,
    bool selected = false,
    bool selecting = false,
  }) {
    return EntryCard(
      selected: selected,
      selectionMode: selecting,
      onLongPress: selectable && !selecting
          ? () => startJournalSelection(ref, entry.id)
          : null,
      entry: entry,
      categoryColor: categoryColor,
      playback: playback,
      transcribing: transcribing,
      position: showPosition
          ? ref.read(playerServiceProvider.notifier).position
          : null,
      onPlay: !isAudio || entry.audioMissing
          ? null
          : () => _togglePlay(ref, playback),
      onOpen: name == null
          ? null
          : () => _run(
              context,
              () => storage.openExternal(name),
              'Nie udało się otworzyć pliku',
            ),
      onLink: () => _link(context, ref),
      onTap: selecting
          ? () => toggleJournalSelection(ref, entry.id)
          : () => openEntryDetail(context, entry.id),
      onFavorite: () => toggleEntryFavorite(ref, entry),
      onSeek: isAudio && !entry.audioMissing
          ? (fraction, live) => seekEntryTo(ref, entry, fraction, live: live)
          : null,
    );
  }

  /// Plays or pauses this entry. The file is resolved only when a new source
  /// is needed; pausing and resuming reuse the loaded source.
  Future<void> _togglePlay(WidgetRef ref, CardPlayback playback) async {
    final name = entry.audioFileName;
    String? uri;
    if (playback != CardPlayback.playing && playback != CardPlayback.paused) {
      uri = name == null
          ? null
          : await ref.read(audioStorageProvider).resolve(name);
    }
    await ref
        .read(playerServiceProvider.notifier)
        .toggle(entry.id.toString(), uri);
  }

  Future<void> _link(BuildContext context, WidgetRef ref) async {
    final result = await ref.read(audioStorageProvider).pickAndLink();
    if (!context.mounted) return;
    if (!result.isOk) {
      _snack(context, 'Nie udało się wskazać pliku');
      return;
    }
    final picked = result.value;
    if (picked == null) return; // cancelled
    final repo = ref.read(entryRepositoryV2Provider);
    final fresh = await repo.getEntry(entry.id);
    if (fresh == null) return;
    await repo.save(
      fresh
          .copyWith(
            audioFileName: Value<String?>(picked.fileName),
            audioMissing: false,
          )
          .toCompanion(true),
    );
    // The player may still show "Plik niedostępny" for this entry.
    await ref
        .read(playerServiceProvider.notifier)
        .clearErrorFor(entry.id.toString());
  }

  /// What the shared player shows for the entry [id] (idle when it is not the current one).
  static CardPlayback playbackOf(PlayerState s, String id) {
    if (s.currentEntryId != id) return CardPlayback.idle;
    if (s.fileMissing) return CardPlayback.fileMissing;
    if (s.error != null) return CardPlayback.failed;
    if (s.loading) return CardPlayback.loading;
    return s.isPlaying ? CardPlayback.playing : CardPlayback.paused;
  }
}

/// Flips the favourite flag of [entry] (the heart on the card).
Future<void> toggleEntryFavorite(WidgetRef ref, Entry entry) async {
  try {
    await ref
        .read(entryRepositoryV2Provider)
        .save(entry.copyWith(isFavorite: !entry.isFavorite).toCompanion(true));
  } catch (e, s) {
    AppLog.error('JOURNAL', e, s);
  }
}

/// Tap or drag on an entry's waveform (T-37). [fraction] is 0..1 of the
/// recording. A loaded entry (playing or paused) seeks at once, also while
/// the finger drags; when the finger is up a paused entry starts playing
/// from there. An entry that is not loaded does nothing while dragging and,
/// once the finger is up, resolves its file and starts playing from that
/// point. Never throws; a missing or broken file shows the usual state.
Future<void> seekEntryTo(
  WidgetRef ref,
  Entry entry,
  double fraction, {
  required bool live,
}) async {
  try {
    if (entry.audioMissing) return;
    final id = entry.id.toString();
    final player = ref.read(playerServiceProvider.notifier);
    final f = fraction.clamp(0.0, 1.0);
    if (player.isLoaded(id)) {
      final total =
          player.loadedDuration ?? Duration(milliseconds: entry.durationMs);
      final target = Duration(milliseconds: (total.inMilliseconds * f).round());
      if (live || ref.read(playerServiceProvider).isPlaying) {
        await player.seek(target);
      } else {
        await player.toggle(id, null, startAt: target);
      }
      return;
    }
    if (live) return;
    final s = ref.read(playerServiceProvider);
    if (s.currentEntryId == id && s.loading) return;
    final target = Duration(milliseconds: (entry.durationMs * f).round());
    final name = entry.audioFileName;
    final uri = name == null
        ? null
        : await ref.read(audioStorageProvider).resolve(name);
    await player.toggle(id, uri, startAt: target);
  } catch (e, s) {
    AppLog.error('PLAYER', e, s);
  }
}

Future<void> _run(
  BuildContext context,
  Future<StorageResult<void>> Function() action,
  String failedText,
) async {
  final result = await action();
  if (!context.mounted || result.isOk) return;
  _snack(context, failedText);
}

void _snack(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(text)));
}

DateTime _dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

Color _parseHex(String hex) {
  try {
    return Color(int.parse(hex.replaceFirst('#', '0xFF')));
  } catch (_) {
    return kDefaultCategoryColor;
  }
}
