// The start screen: new documents from a template, recent files, and what a
// crash left unsaved.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/files.dart';
import '../engine/engine.dart';
import 'templates.dart';

const appNames = {
  DocKind.text: 'Typecast',
  DocKind.sheet: 'Lattice',
  DocKind.slides: 'Showpiece',
  DocKind.drawing: 'Drawing',
};
const appIcons = {
  DocKind.text: Icons.article_rounded,
  DocKind.sheet: Icons.grid_on_rounded,
  DocKind.slides: Icons.slideshow_rounded,
  DocKind.drawing: Icons.brush_rounded,
};
const appColours = {
  DocKind.text: Color(0xFF5B8DEF),
  DocKind.sheet: Color(0xFF3FAE76),
  DocKind.slides: Color(0xFFEF8354),
  DocKind.drawing: Color(0xFF9B7BD8),
};

class StartScreen extends StatelessWidget {
  const StartScreen({
    super.key,
    required this.palette,
    required this.only,
    required this.recent,
    required this.recovered,
    required this.onNew,
    required this.onOpen,
    required this.onBrowse,
    required this.onForget,
    required this.onRecover,
    required this.onDiscard,
    required this.onAbout,
  });

  final ForgePalette palette;

  /// Started as one of the three apps: only its kind.
  final DocKind? only;
  final List<String> recent;
  final List<Recovery> recovered;
  final void Function(Template) onNew;
  final void Function(String) onOpen;
  final VoidCallback onBrowse;
  final void Function(String) onForget;
  final void Function(Recovery) onRecover;
  final void Function(Recovery) onDiscard;
  final VoidCallback onAbout;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final files = [for (final r in recent) if (only == null || kindOf(r) == only) r];
    return ListView(padding: const EdgeInsets.fromLTRB(40, 16, 40, 40), children: [
      Row(children: [
        Expanded(child: Text(only == null ? 'Foundry' : appNames[only]!, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: p.text))),
        PillButton(palette: p, label: 'Open…', icon: Icons.folder_open_rounded, onTap: onBrowse),
        const SizedBox(width: 8),
        PillButton(palette: p, label: 'About', onTap: onAbout),
      ]),
      if (recovered.isNotEmpty) ...[
        SectionLabel('Not saved when Foundry last stopped', palette: p),
        for (final r in recovered)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GlassCard(
              palette: p,
              child: Row(children: [
                Icon(Icons.restore_rounded, color: p.accent),
                const SizedBox(width: 12),
                Expanded(
                    child: Text('${r.title}${r.time == null ? '' : '  ·  ${_when(r.time!)}'}', overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text))),
                PillButton(palette: p, label: 'Discard', onTap: () => onDiscard(r)),
                const SizedBox(width: 8),
                PillButton(palette: p, label: 'Recover', filled: true, onTap: () => onRecover(r)),
              ]),
            ),
          ),
      ],
      for (final kind in const [DocKind.text, DocKind.sheet, DocKind.slides])
        if (only == null || only == kind) ...[
          SectionLabel('New in ${appNames[kind]}', palette: p),
          Wrap(spacing: 12, runSpacing: 12, children: [
            for (final t in templates.where((t) => t.kind == kind))
              SizedBox(
                // Presentations' cards hold a picture of the first slide.
                width: kind == DocKind.slides ? 184 : 150,
                height: kind == DocKind.slides ? 138 : 104,
                child: GlassCard(
                  palette: p,
                  onTap: () => onNew(t),
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (t.file case final id?)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        // The name under it says which it is.
                        child: Image.asset('assets/templates/$id.png', width: 160, height: 90, fit: BoxFit.cover, excludeFromSemantics: true),
                      )
                    else
                      Icon(appIcons[kind], color: appColours[kind], size: 30),
                    const Spacer(),
                    Text(t.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text)),
                  ]),
                ),
              ),
          ]),
        ],
      SectionLabel('Recent', palette: p),
      if (files.isEmpty) Text('Nothing yet. Ctrl+O opens a file.', style: TextStyle(fontSize: 13, color: p.dimText)),
      for (final f in files)
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => onOpen(f),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(children: [
              Icon(appIcons[kindOf(f) ?? DocKind.text], color: appColours[kindOf(f) ?? DocKind.text], size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(f.split('/').last, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.text)),
                  Text(f.substring(0, f.lastIndexOf('/')).replaceFirst(homeDir, '~'), overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: p.dimText)),
                ]),
              ),
              IconButton(tooltip: 'Remove from this list', icon: const Icon(Icons.close_rounded, size: 15), onPressed: () => onForget(f)),
            ]),
          ),
        ),
    ]);
  }

  static String _when(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
