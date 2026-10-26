import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/db/search_fold.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';

/// Shortest query that searches (shorter input shows the hint).
const int kMinSearchLength = 2;

/// Characters of text shown on each side of the match in a result.
const int kSnippetContext = 60;

/// Text around the first match of [query] in [body]: the part before, the
/// matched text and the part after (with "…" where cut). Null when [body] does
/// not contain the first word of [query] (case-insensitive, exact letters).
({String before, String match, String after})? searchSnippet(
  String body,
  String query,
) {
  final words = foldForSearch(
    query,
  ).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return null;
  final flat = body.replaceAll(RegExp(r'\s+'), ' ');
  // Same length as `flat` (see foldForSearch), so the index works on `flat`.
  final index = foldForSearch(flat).indexOf(words.first);
  if (index < 0) return null;
  final end = index + words.first.length;
  final start = index - kSnippetContext < 0 ? 0 : index - kSnippetContext;
  final stop = end + kSnippetContext > flat.length
      ? flat.length
      : end + kSnippetContext;
  return (
    before: '${start > 0 ? '…' : ''}${flat.substring(start, index)}',
    match: flat.substring(index, end),
    after: '${flat.substring(end, stop)}${stop < flat.length ? '…' : ''}',
  );
}

/// Full-text search over title and text (the FTS index of the new database).
/// Results are shown as journal cards with the matching fragment.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _controller = TextEditingController();
  Timer? _debounce;

  /// Bumped on every search, so a slow old search never overwrites a newer one.
  int _requestId = 0;
  String _query = '';
  List<Entry> _results = const [];
  bool _busy = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    setState(() {}); // Updates the clear button at once.
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _run(text));
  }

  void _clear() {
    _controller.clear();
    _debounce?.cancel();
    _run('');
  }

  Future<void> _run(String text) async {
    final id = ++_requestId;
    final query = text.trim();
    if (query.length < kMinSearchLength) {
      setState(() {
        _query = '';
        _results = const [];
        _busy = false;
      });
      return;
    }
    setState(() {
      _query = query;
      _busy = true;
    });
    try {
      final found = await ref.read(entryRepositoryV2Provider).search(query);
      if (!mounted || id != _requestId) return;
      setState(() {
        _results = found;
        _busy = false;
      });
    } catch (e, s) {
      AppLog.error('SEARCH', e, s);
      if (!mounted || id != _requestId) return;
      setState(() {
        _results = const [];
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = <int, Color>{
      for (final c
          in ref.watch(journalCategoriesProvider).valueOrNull ??
              const <Category>[])
        c.id: _colorOf(c.colorHex),
    };

    return SafeArea(
      bottom: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _controller,
              // Opening the search is the user's own tap on the tab.
              autofocus: true,
              onChanged: _onChanged,
              style: const TextStyle(color: AppTheme.textPrimary),
              cursorColor: kAccentPurple,
              decoration: InputDecoration(
                hintText: 'SZUKAJ W SNACH...',
                hintStyle: GoogleFonts.outfit(
                  color: AppTheme.textSecondary,
                  letterSpacing: 2,
                  fontSize: 12,
                ),
                border: InputBorder.none,
                prefixIcon: const Icon(
                  Icons.search,
                  color: AppTheme.textSecondary,
                  size: 18,
                ),
                suffixIcon: _controller.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Wyczyść',
                        icon: const Icon(
                          Icons.close,
                          color: AppTheme.textSecondary,
                          size: 16,
                        ),
                        onPressed: _clear,
                      ),
              ),
            ),
          ),
          Expanded(
            child: LucidSwitcher(
              child: KeyedSubtree(
                key: ValueKey(
                  _query.isEmpty
                      ? 'hint'
                      : _busy && _results.isEmpty
                      ? 'busy'
                      : _results.isEmpty
                      ? 'none'
                      : 'list',
                ),
                child: _buildResults(colors),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResults(Map<int, Color> colors) {
    if (_query.isEmpty) {
      return _emptyState(
        _controller.text.trim().isEmpty
            ? 'Wpisz czego szukasz...'
            : 'Wpisz co najmniej 2 znaki.',
      );
    }
    if (_busy && _results.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: kAccentPurple),
      );
    }
    if (_results.isEmpty) return _emptyState('Nie znaleziono takich snów.');

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
      itemCount: _results.length,
      separatorBuilder: (_, __) => const SizedBox(height: 16),
      itemBuilder: (context, i) {
        final entry = _results[i];
        final snippet = searchSnippet(entry.body, _query);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 8, bottom: 8),
              child: Text(
                DateFormat(
                  'd MMMM yyyy',
                  'pl_PL',
                ).format(entry.createdAt).toUpperCase(),
                style: TextStyle(
                  color: AppTheme.textSecondary.withValues(alpha: 0.6),
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                ),
              ),
            ),
            EntryTile(
              key: ValueKey(entry.id),
              entry: entry,
              categoryColor: colors[entry.categoryId] ?? kDefaultCategoryColor,
            ),
            if (snippet != null) _SnippetBox(snippet: snippet),
          ],
        );
      },
    );
  }

  Widget _emptyState(String message) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: GoogleFonts.outfit(
          color: AppTheme.textSecondary,
          letterSpacing: 1,
          fontSize: 14,
        ),
      ),
    ),
  );

  static Color _colorOf(String hex) {
    try {
      return Color(int.parse(hex.replaceFirst('#', '0xFF')));
    } catch (_) {
      return kDefaultCategoryColor;
    }
  }
}

/// "ZNALEZIONO FRAGMENT:" with the text around the match, match in bold.
class _SnippetBox extends StatelessWidget {
  const _SnippetBox({required this.snippet});

  final ({String before, String match, String after}) snippet;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(14),
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ZNALEZIONO FRAGMENT:',
            style: TextStyle(
              fontSize: 9,
              color: AppTheme.textSecondary.withValues(alpha: 0.6),
              letterSpacing: 1.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          RichText(
            text: TextSpan(
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                height: 1.5,
              ),
              children: [
                TextSpan(text: snippet.before),
                TextSpan(
                  text: snippet.match,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                TextSpan(text: snippet.after),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
