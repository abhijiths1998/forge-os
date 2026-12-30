// Foundry's own dialogs, and the small parts they are made of.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

/// A Still Water dialog: a title, a body and the buttons at the right.
Future<T?> showForge<T>(BuildContext context, ForgePalette p,
    {required String title, required Widget body, List<Widget> Function(BuildContext)? actions, double width = 420}) {
  return showDialog<T>(
    context: context,
    barrierColor: Colors.black38,
    builder: (context) => Dialog(
      // Solid: words showing through from the page make it hard to read.
      backgroundColor: p.surface.withValues(alpha: 1),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.text)),
            const SizedBox(height: 12),
            Flexible(child: SingleChildScrollView(child: body)),
            if (actions != null) ...[
              const SizedBox(height: 18),
              // Wraps: four long answers do not fit in one line.
              Align(alignment: Alignment.centerRight, child: Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: actions(context))),
            ],
          ]),
        ),
      ),
    ),
  );
}

Widget forgeField(ForgePalette p, TextEditingController c,
        {String? label, bool autofocus = false, bool obscure = false, int lines = 1, ValueChanged<String>? onSubmitted, FocusNode? focus}) =>
    Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: c,
        focusNode: focus,
        autofocus: autofocus,
        obscureText: obscure,
        minLines: lines,
        maxLines: lines,
        onSubmitted: onSubmitted,
        style: TextStyle(fontSize: 14, color: p.text),
        decoration: InputDecoration(labelText: label, isDense: true),
      ),
    );

/// A question with named answers; the last is the filled one. Null if put away.
Future<String?> ask(BuildContext context, ForgePalette p, String title, String text, List<String> answers) =>
    showForge<String>(context, p,
        title: title,
        body: Text(text, style: TextStyle(fontSize: 13.5, height: 1.4, color: p.text)),
        actions: (context) => [
              for (final (i, a) in answers.indexed)
                PillButton(palette: p, label: a, filled: i == answers.length - 1, onTap: () => Navigator.pop(context, a)),
            ]);

/// One or more lines of text; null if cancelled.
Future<List<String>?> prompt(BuildContext context, ForgePalette p, String title, List<String> labels,
    {List<String>? initial, String ok = 'OK', String? note, bool obscure = false, int lines = 1}) async {
  final controls = [for (var i = 0; i < labels.length; i++) TextEditingController(text: initial?[i] ?? '')];
  void done(BuildContext c) => Navigator.pop(c, [for (final t in controls) t.text]);
  return showForge<List<String>>(context, p,
      title: title,
      body: Builder(
        builder: (context) => Column(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < labels.length; i++)
            forgeField(p, controls[i], label: labels[i], autofocus: i == 0, obscure: obscure, lines: lines, onSubmitted: (_) => done(context)),
          if (note != null) Text(note, style: TextStyle(fontSize: 12, color: p.dimText)),
        ]),
      ),
      actions: (context) => [
            PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(context)),
            PillButton(palette: p, label: ok, filled: true, onTap: () => done(context)),
          ]);
}

/// Pick one of a list (styles, fonts, layouts), typing to narrow it.
Future<String?> pickOne(BuildContext context, ForgePalette p, String title, List<String> items, {String? current}) {
  var filter = '';
  return showForge<String>(context, p,
      title: title,
      width: 360,
      body: StatefulBuilder(builder: (context, set) {
        final shown = [for (final i in items) if (i.toLowerCase().contains(filter)) i];
        return SizedBox(
          height: 360,
          child: Column(children: [
            TextField(
              autofocus: true,
              onChanged: (v) => set(() => filter = v.toLowerCase()),
              onSubmitted: (_) {
                if (shown.isNotEmpty) Navigator.pop(context, shown.first);
              },
              decoration: const InputDecoration(hintText: 'Search', isDense: true),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: shown.length,
                itemExtent: 32,
                itemBuilder: (context, i) => InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => Navigator.pop(context, shown[i]),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Text(shown[i],
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, color: shown[i] == current ? p.accent : p.text)),
                  ),
                ),
              ),
            ),
          ]),
        );
      }));
}

const swatches = [
  0x000000, 0x434343, 0x7F7F7F, 0xBFBFBF, 0xFFFFFF, 0xC00000, 0xE53935, 0xF57C00, 0xFBC02D, 0xFFF59D, //
  0x2E7D32, 0x66BB6A, 0x00897B, 0x4FC3F7, 0x1E88E5, 0x1F3864, 0x5E35B1, 0x8E24AA, 0xD81B60, 0x795548,
];

/// A colour as 0xRRGGBB, -1 for none/automatic, null if put away.
Future<int?> pickColour(BuildContext context, ForgePalette p, String title) => showForge<int>(context, p,
    title: title,
    width: 340,
    body: Builder(
      builder: (context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final c in swatches)
            Semantics(
              button: true,
              label: 'Colour #${c.toRadixString(16).padLeft(6, '0')}',
              child: InkWell(
                onTap: () => Navigator.pop(context, c),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(color: Color(0xFF000000 | c), borderRadius: BorderRadius.circular(6), border: Border.all(color: p.dimText.withValues(alpha: 0.4))),
                ),
              ),
            ),
        ]),
        const SizedBox(height: 12),
        PillButton(palette: p, label: 'Automatic', onTap: () => Navigator.pop(context, -1)),
      ]),
    ));

/// Escape closes; used by the panels that are not dialogs.
class Escapes extends StatelessWidget {
  const Escapes({super.key, required this.onEscape, required this.child});

  final VoidCallback onEscape;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      CallbackShortcuts(bindings: {const SingleActivator(LogicalKeyboardKey.escape): onEscape}, child: child);
}

/// A few choices, each a button: no list to search. Null if put away.
Future<String?> chooseOne(BuildContext context, ForgePalette p, String title, List<String> options) => showForge<String>(context, p,
    title: title,
    body: Builder(
      builder: (context) => Wrap(spacing: 8, runSpacing: 8, children: [
        for (final o in options) PillButton(palette: p, label: o, onTap: () => Navigator.pop(context, o)),
      ]),
    ),
    actions: (c) => [PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(c))]);
