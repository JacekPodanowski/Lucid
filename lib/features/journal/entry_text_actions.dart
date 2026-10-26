import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:share_plus/share_plus.dart';

/// True when the entry has text worth copying or sharing.
bool entryHasText(Entry entry) => entry.body.trim().isNotEmpty;

/// What "Udostępnij tekst" sends: title, date, then the body.
String entryShareText(Entry entry) {
  final title = entry.title.trim();
  final date = DateFormat('d MMMM yyyy, HH:mm', 'pl_PL').format(entry.createdAt);
  return [
    if (title.isNotEmpty) title,
    date,
    '',
    entry.body.trim(),
  ].join('\n');
}

/// "Kopiuj tekst": the body to the clipboard, then a "Skopiowano" snackbar.
Future<void> copyEntryText(BuildContext context, Entry entry) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await Clipboard.setData(ClipboardData(text: entry.body.trim()));
    messenger?.showSnackBar(const SnackBar(content: Text('Skopiowano')));
  } catch (e, s) {
    AppLog.error('TEXT_ACTION', e, s);
    messenger?.showSnackBar(
      const SnackBar(content: Text('Nie udało się skopiować')),
    );
  }
}

/// "Udostępnij tekst": the system share sheet with title, date and body.
Future<void> shareEntryText(BuildContext context, Entry entry) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await SharePlus.instance.share(
      ShareParams(
        text: entryShareText(entry),
        subject: entry.title.trim().isEmpty ? null : entry.title.trim(),
      ),
    );
  } catch (e, s) {
    AppLog.error('TEXT_ACTION', e, s);
    messenger?.showSnackBar(
      const SnackBar(content: Text('Nie udało się udostępnić tekstu')),
    );
  }
}
