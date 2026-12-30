// Asking for the name that signs comments and tracked changes.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/author.dart';
import '../doc/session.dart';
import 'dialogs.dart';

/// Asks for the name and gives it to every open document; false if cancelled.
Future<bool> askName(BuildContext context, ForgePalette p) async {
  final was = savedAuthor() ?? await accountName();
  if (!context.mounted) return false;
  final v = await prompt(context, p, 'Your name', ['Name'],
      initial: [was], ok: 'OK', note: 'Comments and tracked changes are signed with it. Left empty, they say "Author".');
  if (v == null) return false;
  saveAuthor(v[0]);
  for (final s in DocSession.live) {
    s.sign();
  }
  return true;
}

/// The first time only.
Future<bool> named(BuildContext context, ForgePalette p) async => savedAuthor() != null || await askName(context, p);
