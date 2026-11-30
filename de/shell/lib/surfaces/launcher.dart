// The launcher (Super, or the Forge button): fuzzy app search, a
// calculator, file search, and the Forge apps one click away.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart';

import '../services/shell_state.dart';
import '../widgets/common.dart';

/// Fuzzy score: higher is better, null if `q` isn't a subsequence.
int? fuzzy(String q, String text) {
  if (q.isEmpty) return 0;
  final t = text.toLowerCase();
  if (t.startsWith(q)) return 1000 - t.length;
  final word = t.indexOf(' $q');
  if (word >= 0) return 800 - word;
  final sub = t.indexOf(q);
  if (sub >= 0) return 600 - sub;
  var score = 0, i = 0, last = -1;
  for (final c in q.split('')) {
    final at = t.indexOf(c, i);
    if (at < 0) return null;
    score += at == last + 1 ? 8 : 1;
    last = at;
    i = at + 1;
  }
  return score;
}

int? scoreApp(String q, DesktopApp a) {
  final scores = [
    fuzzy(q, a.name),
    fuzzy(q, a.genericName).let((s) => s == null ? null : s - 200),
    fuzzy(q, a.id).let((s) => s == null ? null : s - 300),
    for (final k in a.keywords) fuzzy(q, k).let((s) => s == null ? null : s - 250),
  ].whereType<int>();
  return scores.isEmpty ? null : scores.reduce((a, b) => a > b ? a : b);
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}

class Launcher extends StatefulWidget {
  const Launcher({super.key});

  @override
  State<Launcher> createState() => _LauncherState();
}

class _LauncherState extends State<Launcher> {
  final _query = TextEditingController();
  int _selected = 0;
  List<FileHit> _files = const [];

  /// "wallpaper <words>": matching pictures from the wallpaper library.
  List<WallpaperItem> _walls = const [];
  List<WallpaperItem>? _library;

  static String? _wallpaperWords(String q) {
    final t = q.trimLeft();
    if (t == 'wallpaper' || t.startsWith('wallpaper ')) return t.substring(9).trim().toLowerCase();
    return null;
  }

  Future<void> _searchWallpapers(String words) async {
    if (_library == null) {
      try {
        final r = await daemonRequest(req: const Request.wallpaperList());
        _library = r is Reply_Wallpapers ? r.field0 : const [];
      } catch (_) {
        _library = const [];
      }
    }
    if (!mounted || _wallpaperWords(_query.text) != words) return;
    setState(() => _walls = _library!.where((w) => w.name.toLowerCase().contains(words)).take(8).toList());
  }

  void _setWallpaper(WallpaperItem w) {
    ShellState.instance.daemon(Request.wallpaperSet(target: w.path));
    ShellState.instance.closePopup();
  }
  Timer? _fileTimer;

  @override
  void dispose() {
    _query.dispose();
    _fileTimer?.cancel();
    super.dispose();
  }

  List<DesktopApp> _results() {
    final s = ShellState.instance;
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) return s.apps;
    final scored = <(int, DesktopApp)>[];
    for (final a in s.apps) {
      final sc = scoreApp(q, a);
      if (sc != null) scored.add((sc, a));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final x in scored.take(40)) x.$2];
  }

  void _changed(String _) {
    setState(() => _selected = 0);
    _fileTimer?.cancel();
    final q = _query.text.trim();
    final words = _wallpaperWords(_query.text);
    if (words != null) {
      setState(() => _files = const []);
      _searchWallpapers(words);
      return;
    }
    if (_walls.isNotEmpty) setState(() => _walls = const []);
    if (q.length < 3) {
      setState(() => _files = const []);
      return;
    }
    _fileTimer = Timer(const Duration(milliseconds: 250), () async {
      final hits = await searchFiles(query: q, limit: 8);
      if (mounted && _query.text.trim() == q) setState(() => _files = hits);
    });
  }

  void _activate(List<DesktopApp> results, String? calc) {
    final s = ShellState.instance;
    if (calc != null && _selected == 0) {
      Clipboard.setData(ClipboardData(text: calc));
      s.closePopup();
      return;
    }
    if (_walls.isNotEmpty && _wallpaperWords(_query.text) != null) {
      _setWallpaper(_walls.first);
      return;
    }
    final i = _selected - (calc != null ? 1 : 0);
    if (i >= 0 && i < results.length) {
      s.launch(results[i]);
    } else if (_files.isNotEmpty) {
      openPath(path: _files.first.path);
      s.closePopup();
    } else if (_query.text.trim().isNotEmpty) {
      s.run(_query.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final results = _results();
    final calc = calculate(expr: _query.text);
    final count = results.length + (calc != null ? 1 : 0);
    return GlassPanel(
      palette: p,
      width: 620,
      padding: const EdgeInsets.all(14),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowDown): () => setState(() => _selected = (_selected + 1).clamp(0, count - 1)),
                const SingleActivator(LogicalKeyboardKey.arrowUp): () => setState(() => _selected = (_selected - 1).clamp(0, count - 1)),
              },
              child: TextField(
                controller: _query,
                autofocus: true,
                onChanged: _changed,
                onSubmitted: (_) => _activate(results, calc),
                style: TextStyle(fontSize: 18, color: p.text),
                decoration: InputDecoration(
                  hintText: 'Search apps, files, or type a sum…',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: p.card,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
                ),
              ),
            ),
            const SizedBox(height: 10),
            if (_query.text.isEmpty) _ForgeRow(p: p),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (calc != null)
                    _Row(
                      selected: _selected == 0,
                      leading: Icon(Icons.calculate_rounded, color: p.accent, size: 28),
                      title: '= $calc',
                      subtitle: 'Enter copies the result',
                      onTap: () => _activate(results, calc),
                    ),
                  for (final (i, a) in results.indexed)
                    _Row(
                      selected: _selected == i + (calc != null ? 1 : 0),
                      leading: AppIcon(path: a.iconPath, name: a.name, size: 30),
                      title: a.name,
                      subtitle: a.comment.isNotEmpty ? a.comment : a.genericName,
                      onTap: () => s.launch(a),
                    ),
                  if (_walls.isNotEmpty) ...[
                    Padding(
                        padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
                        child: Text('Wallpapers (Enter sets the first)', style: TextStyle(color: p.dimText, fontSize: 12))),
                    for (final w in _walls)
                      _Row(
                        selected: false,
                        leading: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.file(File(w.thumbnail ?? w.path), width: 48, height: 30, fit: BoxFit.cover, cacheWidth: 120,
                              errorBuilder: (_, _, _) => Icon(Icons.wallpaper_rounded, color: p.accent)),
                        ),
                        title: w.name,
                        subtitle: w.cast ? 'Forge wallpaper' : w.folder,
                        onTap: () => _setWallpaper(w),
                      ),
                  ],
                  if (_files.isNotEmpty) ...[
                    Padding(padding: const EdgeInsets.fromLTRB(8, 10, 8, 4), child: Text('Files', style: TextStyle(color: p.dimText, fontSize: 12))),
                    for (final f in _files)
                      _Row(
                        selected: false,
                        leading: Icon(f.isDir ? Icons.folder_rounded : Icons.insert_drive_file_rounded, color: p.accent),
                        title: f.name,
                        subtitle: f.path,
                        onTap: () {
                          openPath(path: f.path);
                          s.closePopup();
                        },
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The Forge apps, always one click away.
class _ForgeRow extends StatelessWidget {
  const _ForgeRow({required this.p});
  final dynamic p;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    const items = [
      (Icons.terminal_rounded, 'Terminal', 'terminal'),
      (Icons.folder_rounded, 'Files', 'files'),
      (Icons.public_rounded, 'Browser', 'browser'),
      (Icons.code_rounded, 'Code', 'editor'),
      (Icons.thermostat_rounded, 'Thermal', 'thermal'),
      (Icons.palette_rounded, 'Theming', 'theming'),
      (Icons.wallpaper_rounded, 'Wallpapers', 'wallpapers'),
      (Icons.sports_esports_rounded, 'Games', 'games'),
      (Icons.videogame_asset_rounded, 'Arcade', 'arcade'),
      (Icons.settings_rounded, 'Settings', 'settings'),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final (icon, label, role) in items)
            HoverButton(
              onTap: () => s.runRole(role),
              padding: const EdgeInsets.all(8),
              child: SizedBox(
                width: 46,
                child: Column(children: [
                  Icon(icon, size: 24, color: s.palette.accent),
                  const SizedBox(height: 4),
                  Text(label, style: const TextStyle(fontSize: 10), overflow: TextOverflow.ellipsis),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.selected, required this.leading, required this.title, required this.subtitle, required this.onTap});
  final bool selected;
  final Widget leading;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    return HoverButton(
      selected: selected,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Row(children: [
        leading,
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(color: p.text, fontWeight: FontWeight.w500)),
            if (subtitle.isNotEmpty) Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.dimText, fontSize: 12)),
          ]),
        ),
      ]),
    );
  }
}
