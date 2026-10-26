import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/core/transitions.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/command_repository.dart';

/// All text commands (replace rules applied to transcripts), oldest first.
final textCommandsProvider = StreamProvider<List<Command>>(
  (ref) => ref.watch(commandRepositoryV2Provider).watchAll(),
);

/// Phrases are stored as a JSON list; the form edits them one per line.
/// Lines are kept as typed (a trailing space can matter); empty lines drop out.
List<String> commandPhrasesFromText(String text) => text
    .split('\n')
    .map((line) => line.replaceAll('\r', ''))
    .where((line) => line.trim().isNotEmpty)
    .toList();

String commandPhrasesToText(String json) {
  try {
    return (jsonDecode(json) as List).cast<String>().join('\n');
  } catch (_) {
    return '';
  }
}

/// Text of the list screen: "nowa linia · nowa linia." style summary.
String commandSummary(Command c) {
  final phrases = commandPhrasesToText(c.inputs).split('\n').where((p) => p.trim().isNotEmpty);
  return phrases.map((p) => p.trim()).join(' · ');
}

/// The list of commands. Opened from Settings.
class TextCommandsScreen extends ConsumerWidget {
  const TextCommandsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final commands = ref.watch(textCommandsProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(
          'KOMENDY TEKSTOWE',
          style: GoogleFonts.outfit(
            fontWeight: FontWeight.w900,
            letterSpacing: 2,
            fontSize: 16,
            color: AppTheme.textPrimary,
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: kAccentPurple,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text('NOWA KOMENDA'),
        onPressed: () => _open(context, null),
      ),
      body: commands.when(
        loading: () => const SizedBox.shrink(),
        error: (e, _) => Center(child: Text('Błąd: $e')),
        data: (list) {
          if (list.isEmpty) {
            return const Center(
              child: Text('Brak komend. Dodaj nową!', style: TextStyle(color: Colors.white54)),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
            itemCount: list.length,
            itemBuilder: (context, i) {
              final c = list[i];
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: ListTile(
                  title: Text(
                    c.title,
                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                  subtitle: Text(
                    '${commandSummary(c)}\n→ ${c.output.isEmpty ? '(usunięcie)' : c.output}'
                    '${c.isEnabled ? '' : '\nWYŁĄCZONA'}',
                    style: const TextStyle(color: Colors.white54, fontSize: 12, height: 1.4),
                  ),
                  isThreeLine: true,
                  trailing: const Icon(Icons.chevron_right_rounded, color: Colors.white38),
                  onTap: () => _open(context, c),
                ),
              );
            },
          );
        },
      ),
    );
  }

  static void _open(BuildContext context, Command? command) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => CommandEditScreen(command: command)),
    );
  }
}

/// Create or edit one command. The output keeps the escapes as typed:
/// `\n` is a new line, `\t` a tab (see `command_service.dart`).
class CommandEditScreen extends ConsumerStatefulWidget {
  const CommandEditScreen({super.key, this.command});

  final Command? command;

  @override
  ConsumerState<CommandEditScreen> createState() => _CommandEditScreenState();
}

class _CommandEditScreenState extends ConsumerState<CommandEditScreen> {
  late final _title = TextEditingController(text: widget.command?.title ?? '');
  late final _phrases = TextEditingController(
      text: widget.command == null ? '' : commandPhrasesToText(widget.command!.inputs));
  late final _output = TextEditingController(text: widget.command?.output ?? '');
  late bool _caseSensitive = widget.command?.isCaseSensitive ?? false;
  late bool _enabled = widget.command?.isEnabled ?? true;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    _phrases.dispose();
    _output.dispose();
    super.dispose();
  }

  void _snack(String text) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    final phrases = commandPhrasesFromText(_phrases.text);
    if (title.isEmpty) {
      _snack('Podaj nazwę komendy');
      return;
    }
    if (phrases.isEmpty) {
      _snack('Dodaj co najmniej jedną frazę');
      return;
    }
    setState(() => _saving = true);
    try {
      final old = widget.command;
      await ref.read(commandRepositoryV2Provider).save(CommandsCompanion(
            id: old == null ? const Value.absent() : Value(old.id),
            title: Value(title),
            inputs: Value(jsonEncode(phrases)),
            output: Value(_output.text),
            isEnabled: Value(_enabled),
            isCaseSensitive: Value(_caseSensitive),
          ));
      if (mounted) Navigator.of(context).pop();
    } catch (e, s) {
      AppLog.error('COMMANDS', e, s);
      if (mounted) setState(() => _saving = false);
      _snack('Nie udało się zapisać komendy');
    }
  }

  Future<void> _delete() async {
    final old = widget.command;
    if (old == null) return;
    final sure = await showLucidDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Usunąć komendę?', style: TextStyle(color: Colors.white)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('ANULUJ', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('USUŃ', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (sure != true) return;
    await ref.read(commandRepositoryV2Provider).delete(old.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(
          widget.command == null ? 'NOWA KOMENDA' : 'KOMENDA',
          style: const TextStyle(letterSpacing: 2, fontSize: 16, color: AppTheme.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: const Text(
              'ZAPISZ',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _field(_title, 'Nazwa, np. nowa linia'),
          const SizedBox(height: 12),
          _field(_phrases, 'Frazy, każda w osobnym wierszu', lines: 4),
          const SizedBox(height: 12),
          _field(_output, r'Zamiana (\n = nowa linia, \t = tabulator)'),
          const SizedBox(height: 12),
          _switch('Rozróżniaj wielkość liter', _caseSensitive,
              (v) => setState(() => _caseSensitive = v)),
          _switch('Włączona', _enabled, (v) => setState(() => _enabled = v)),
          if (widget.command != null) ...[
            const SizedBox(height: 24),
            OutlinedButton(
              onPressed: _delete,
              style: OutlinedButton.styleFrom(foregroundColor: Colors.redAccent),
              child: const Text('USUŃ KOMENDĘ'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _field(TextEditingController c, String label, {int lines = 1}) => TextField(
        controller: c,
        minLines: lines,
        maxLines: lines,
        style: const TextStyle(color: Colors.white),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(color: Colors.white54),
          filled: true,
          fillColor: AppTheme.surface,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      );

  Widget _switch(String label, bool value, ValueChanged<bool> onChanged) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label, style: const TextStyle(color: Colors.white)),
        value: value,
        activeThumbColor: kAccentPurple,
        onChanged: onChanged,
      );
}
