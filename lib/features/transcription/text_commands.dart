import 'dart:convert';

import 'package:lucid/data/db/app_database.dart';

/// One text command ("nowa linia" -> new line), detached from the database so
/// the transcription isolates can use it.
class TextCommandRule {
  const TextCommandRule({
    required this.phrases,
    required this.output,
    this.caseSensitive = false,
  });

  /// Trigger phrases, matched literally.
  final List<String> phrases;

  /// Replacement as typed by the owner: `\n` and `\t` are escapes.
  final String output;
  final bool caseSensitive;

  /// The rule of an enabled database command; null when it is disabled or has
  /// no phrases.
  static TextCommandRule? fromCommand(Command c) {
    if (!c.isEnabled) return null;
    final phrases = <String>[];
    try {
      final raw = jsonDecode(c.inputs);
      if (raw is List) {
        for (final p in raw) {
          if (p is String && p.isNotEmpty) phrases.add(p);
        }
      }
    } catch (_) {
      return null;
    }
    if (phrases.isEmpty) return null;
    return TextCommandRule(
      phrases: phrases,
      output: c.output,
      caseSensitive: c.isCaseSensitive,
    );
  }
}

/// Rules of the enabled commands among [commands].
List<TextCommandRule> rulesFromCommands(Iterable<Command> commands) => [
      for (final c in commands)
        if (TextCommandRule.fromCommand(c) case final rule?) rule,
    ];

/// Applies [rules] to a transcript, in order (pure function). Every trigger
/// phrase is replaced by the rule's output (`\n` and `\t` expanded); spaces
/// left at the edges of the new lines are removed.
String applyTextCommands(String text, List<TextCommandRule> rules) {
  var out = text;
  for (final rule in rules) {
    final phrases = rule.phrases.where((p) => p.isNotEmpty).toList()
      // Longest first, so "nowa linia." wins over "nowa linia".
      ..sort((a, b) => b.length.compareTo(a.length));
    if (phrases.isEmpty) continue;
    final pattern = RegExp(
      phrases.map(RegExp.escape).join('|'),
      caseSensitive: rule.caseSensitive,
    );
    final replacement = rule.output.replaceAll(r'\n', '\n').replaceAll(r'\t', '\t');
    out = out.replaceAll(pattern, replacement);
  }
  if (out.contains('\n')) {
    out = out.replaceAll(RegExp(r'[ ]+\n'), '\n').replaceAll(RegExp(r'\n[ ]+'), '\n');
  }
  return out.trim();
}
