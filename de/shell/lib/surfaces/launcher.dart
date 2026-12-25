// The launcher (Super, or the Forge button): fuzzy app search, a
// calculator, recent files and file search, and every app one key away.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/panes.dart';
import '../services/recent.dart';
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

/// One line of the results.
class LauncherItem {
  const LauncherItem({required this.leading, required this.title, required this.subtitle, required this.run});
  final Widget leading;
  final String title, subtitle;
  final VoidCallback run;
}

const launcherWidth = 680.0;

/// Where its top edge is: about a quarter down (250 on 1080).
double launcherTop(Size screen) => (screen.height * 250 / 1080).roundToDouble();

class Launcher extends StatefulWidget {
  const Launcher({super.key});

  @override
  State<Launcher> createState() => _LauncherState();
}

class _LauncherState extends State<Launcher> {
  final _query = TextEditingController();
  final _focus = FocusNode();
  final _selectedRow = GlobalKey();
  int _selected = 0;

  /// Every app, without having typed anything.
  bool _all = false;
  List<FileHit> _files = const [];
  List<RecentFile> _recent = const [];

  /// "wallpaper words": matching pictures from the wallpaper library.
  List<WallpaperItem> _walls = const [];
  List<WallpaperItem>? _library;
  Timer? _fileTimer;

  static String? _wallpaperWords(String q) {
    final t = q.trimLeft();
    if (t == 'wallpaper' || t.startsWith('wallpaper ')) return t.substring(9).trim().toLowerCase();
    return null;
  }

  @override
  void initState() {
    super.initState();
    loadRecent().then((r) {
      if (mounted) setState(() => _recent = r);
    });
  }

  /// Takes the keyboard whenever it is (re)opened; autofocus alone would
  /// lose to whatever the overlay focused before.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (PaneScope.maybeOf(context)?.open ?? true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    _fileTimer?.cancel();
    super.dispose();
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

  List<DesktopApp> _apps() {
    final s = ShellState.instance;
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) return _all ? s.apps : const [];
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

  void _open(String path) {
    openPath(path: path);
    ShellState.instance.closePopup();
  }

  Widget _glyph(StillWater style, String icon) => Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(12)),
        child: LineIcon(icon, size: 18, color: style.ink),
      );

  /// Everything listed, in order: what Enter and the arrows go through.
  List<LauncherItem> _items(StillWater style) {
    final s = ShellState.instance;
    final q = _query.text.trim();
    final lower = q.toLowerCase();
    final calc = calculate(expr: _query.text);
    final words = _wallpaperWords(_query.text);
    final recent = q.length < 2 || words != null ? const <RecentFile>[] : [for (final r in _recent) if (r.name.toLowerCase().contains(lower)) r].take(4).toList();
    final now = DateTime.now();
    final items = <LauncherItem>[
      if (calc != null)
        LauncherItem(
          leading: _glyph(style, 'calculator'),
          title: '= $calc',
          subtitle: 'Enter copies the result',
          run: () {
            Clipboard.setData(ClipboardData(text: calc));
            s.closePopup();
          },
        ),
      if (words != null)
        for (final w in _walls)
          LauncherItem(
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.file(File(w.thumbnail ?? w.path), width: 40, height: 40, fit: BoxFit.cover, cacheWidth: 120, errorBuilder: (_, _, _) => _glyph(style, 'image')),
            ),
            title: w.name,
            subtitle: w.cast ? 'Forge wallpaper' : w.folder,
            run: () => _setWallpaper(w),
          ),
      for (final a in _apps())
        LauncherItem(
          leading: DecoratedBox(
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(40 * AppTile.radius), boxShadow: const [BoxShadow(color: Color(0x330B1024), blurRadius: 6, offset: Offset(0, 2))]),
            child: AppTile(path: a.iconPath, name: a.name, size: 40),
          ),
          title: a.name,
          subtitle: a.comment.isNotEmpty ? a.comment : (a.genericName.isNotEmpty ? a.genericName : 'App'),
          run: () => s.launch(a),
        ),
      for (final r in recent) LauncherItem(leading: _glyph(style, 'file-text'), title: r.name, subtitle: r.describe(now), run: () => _open(r.path)),
      for (final f in _files)
        if (!recent.any((r) => r.path == f.path))
          LauncherItem(leading: _glyph(style, f.isDir ? 'folder' : 'file'), title: f.name, subtitle: f.path, run: () => _open(f.path)),
      if (words == null && lower.length >= 2 && ('find a wallpaper'.contains(lower)))
        LauncherItem(leading: _glyph(style, 'image'), title: 'Find a wallpaper', subtitle: 'Forge Themes', run: () => s.runRole('wallpapers')),
    ];
    if (items.isEmpty && q.isNotEmpty && words == null) {
      items.add(LauncherItem(leading: _glyph(style, 'terminal'), title: q, subtitle: 'Run this command', run: () => s.run(q)));
    }
    return items;
  }

  void _move(int by, int count) {
    if (_query.text.trim().isEmpty && !_all) {
      setState(() {
        _all = true;
        _selected = 0;
      });
      return;
    }
    if (count == 0) return;
    setState(() => _selected = (_selected + by).clamp(0, count - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _selectedRow.currentContext;
      if (row != null) Scrollable.ensureVisible(row, alignmentPolicy: by > 0 ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd : ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final style = StillWater.of(p);
    final screen = MediaQuery.sizeOf(context);
    final items = _items(style);
    final selected = items.isEmpty ? 0 : _selected.clamp(0, items.length - 1);
    final collapsed = _query.text.trim().isEmpty && !_all;
    // Eight rows, or what a small screen has room for.
    final room = (screen.height - launcherTop(screen) - 12 - 68 - 12 - 24).clamp(62.0, 496.0);
    final input = weighted(500, size: 25, color: style.ink, height: 1.35);
    return GlassPanel(
      id: PaneId.launcher,
      palette: p,
      width: launcherWidth.clamp(0, screen.width - 24),
      padding: const EdgeInsets.all(12),
      radius: 28,
      origin: Alignment.topCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, items.isEmpty && !_all ? 14 : 20),
            child: Row(children: [
              LineIcon('search', size: 23, color: style.ink),
              const SizedBox(width: 15),
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1, items.length),
                    const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1, items.length),
                    const SingleActivator(LogicalKeyboardKey.tab): () => _move(1, items.length),
                    const SingleActivator(LogicalKeyboardKey.tab, shift: true): () => _move(-1, items.length),
                  },
                  child: TextField(
                    controller: _query,
                    focusNode: _focus,
                    autofocus: true,
                    onChanged: _changed,
                    onSubmitted: (_) {
                      if (items.isNotEmpty) items[selected].run();
                    },
                    // Enter never takes the keyboard from the box.
                    onEditingComplete: () {},
                    style: input,
                    cursorColor: style.accent,
                    cursorWidth: 2,
                    cursorHeight: 28,
                    decoration: InputDecoration.collapsed(hintText: 'Search apps, files, or type a sum', hintStyle: input.copyWith(color: style.dim)),
                  ),
                ),
              ),
              if (collapsed)
                Press(
                  key: const ValueKey('all-apps'),
                  onTap: () => setState(() => _all = true),
                  radius: 10,
                  padding: const EdgeInsets.all(6),
                  child: LineIcon('chevron-down', size: 18, color: style.dim),
                ),
            ]),
          ),
          if (_all && _query.text.trim().isEmpty) _ForgeRow(style: style),
          if (items.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: room),
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final (i, item) in items.indexed)
                    _Row(key: i == selected ? _selectedRow : null, style: style, item: item, selected: i == selected),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

/// The Forge apps, always one click away (with every app listed).
class _ForgeRow extends StatelessWidget {
  const _ForgeRow({required this.style});
  final StillWater style;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    const items = [
      ('terminal', 'Terminal', 'terminal'),
      ('folder', 'Files', 'files'),
      ('globe', 'Browser', 'browser'),
      ('code', 'Code', 'editor'),
      ('thermometer', 'Thermal', 'thermal'),
      ('palette', 'Theming', 'theming'),
      ('wallpaper', 'Wallpapers', 'wallpapers'),
      ('gamepad-2', 'Games', 'games'),
      ('joystick', 'Arcade', 'arcade'),
      ('settings', 'Settings', 'settings'),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(children: [
        for (final (icon, label, role) in items)
          Expanded(
            child: Press(
              onTap: () => s.runRole(role),
              radius: 14,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(children: [
                LineIcon(icon, size: 20, color: style.ink),
                const SizedBox(height: 5),
                Text(label, style: style.small.copyWith(fontSize: 11), maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
          ),
      ]),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.style, required this.item, required this.selected});
  final StillWater style;
  final LauncherItem item;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Press(
      onTap: item.run,
      fill: selected ? style.selected : Colors.transparent,
      hover: selected ? style.selected : style.fill,
      radius: 17,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: SizedBox(
        height: 40,
        child: Row(children: [
          item.leading,
          const SizedBox(width: 15),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 15.5, color: style.ink, height: 1.35)),
              if (item.subtitle.isNotEmpty) Text(item.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.small.copyWith(height: 1.35)),
            ]),
          ),
          if (selected) LineIcon('corner-down-left', size: 14, color: style.dim),
        ]),
      ),
    );
  }
}
