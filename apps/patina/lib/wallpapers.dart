// The Wallpapers page: the library from the wallpaper engine (Forge's own,
// your folders, downloads, favourites), a preview of the picture behind a
// mock panel and window in the colours it would bring, and Set / Set +
// colour. Keyboard first: arrows move, Enter sets, F favourites, Delete
// removes a download (only), Esc closes.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'engine.dart';
import 'online.dart';

enum _Section { all, forge, folders, downloads, favourites, online }

const _sectionNames = {
  _Section.all: 'All',
  _Section.forge: 'Forge',
  _Section.folders: 'My folders',
  _Section.downloads: 'Downloaded',
  _Section.favourites: 'Favourites',
  _Section.online: 'Online',
};

class WallpapersPage extends StatefulWidget {
  const WallpapersPage({super.key, required this.theme, required this.onColourFromWallpaper});

  /// The theme now (the preview shows the picture's colours on it).
  final ForgeTheme theme;

  /// Turns "colour from wallpaper" on (Set + colour), before the picture is set.
  final Future<void> Function() onColourFromWallpaper;

  @override
  State<WallpapersPage> createState() => _WallpapersPageState();
}

class _WallpapersPageState extends State<WallpapersPage> {
  List<Wallpaper> _all = [];
  List<String> _folders = [];
  String? _current;
  _Section _section = _Section.all;
  int _index = 0;
  int _cols = 4;
  WallPalette? _palette;
  String? _paletteFor;
  String _status = '';
  Map<String, String> _rotation = {};
  bool _loading = true;
  final _focus = FocusNode();

  List<Wallpaper> get _shown => switch (_section) {
    _Section.all => _all,
    _Section.forge => _all.where((w) => w.cast).toList(),
    _Section.folders => _all.where((w) => !w.cast && !w.downloaded).toList(),
    _Section.downloads => _all.where((w) => w.downloaded).toList(),
    _Section.favourites => _all.where((w) => w.favourite).toList(),
    _Section.online => const <Wallpaper>[],
  };

  Wallpaper? get _selected {
    final s = _shown;
    return s.isEmpty ? null : s[_index.clamp(0, s.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// The theme changed (often a wallpaper set elsewhere bringing its
  /// colours): the current wallpaper may have too.
  @override
  void didUpdateWidget(WallpapersPage old) {
    super.didUpdateWidget(old);
    if (old.theme.accent != widget.theme.accent) {
      Engine.current().then((c) {
        if (mounted && c != _current) setState(() => _current = c);
      });
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    Engine.rotation().then((r) {
      if (mounted) setState(() => _rotation = r);
    });
    final results = await Future.wait([Engine.list(), Engine.folders(), Engine.current()]);
    if (!mounted) return;
    setState(() {
      _all = results[0] as List<Wallpaper>;
      _folders = results[1] as List<String>;
      _current = results[2] as String?;
      _loading = false;
      final at = _shown.indexWhere((w) => w.path == _current);
      _index = at < 0 ? 0 : at;
    });
    _focus.requestFocus();
    _loadPalette();
  }

  Future<void> _loadPalette() async {
    final w = _selected;
    if (w == null || w.path == _paletteFor) return;
    _paletteFor = w.path;
    final p = await Engine.palette(w.path);
    if (mounted && _paletteFor == w.path) setState(() => _palette = p);
  }

  void _select(int i) {
    final n = _shown.length;
    if (n == 0) return;
    setState(() => _index = i.clamp(0, n - 1));
    _loadPalette();
  }

  Future<void> _set({bool colour = false}) async {
    final w = _selected;
    if (w == null) return;
    setState(() => _status = 'Setting ${w.name}…');
    if (colour) await widget.onColourFromWallpaper();
    final err = await Engine.set(w.path);
    if (!mounted) return;
    setState(() {
      _status = err ?? (colour ? 'Set, with its colours' : 'Set');
      if (err == null) _current = w.path;
    });
  }

  Future<void> _favourite() async {
    final w = _selected;
    if (w == null) return;
    w.favourite = !w.favourite;
    setState(() {});
    await Engine.favourite(w.path, w.favourite);
  }

  Future<void> _delete() async {
    final w = _selected;
    if (w == null || !w.downloaded) return;
    try {
      File(w.path).deleteSync();
      final sidecar = File('${w.path}.json');
      if (sidecar.existsSync()) sidecar.deleteSync();
    } catch (_) {}
    setState(() => _all.remove(w));
    _select(_index);
  }

  Future<void> _addFolder() async {
    final dir = await showDialog<String>(
      context: context,
      builder: (c) => _FolderDialog(palette: ForgePalette.of(widget.theme)),
    );
    if (dir == null || dir.trim().isEmpty) return;
    _folders = await Engine.folders('add', dir.trim());
    _load();
  }

  Future<void> _removeFolder(String dir) async {
    _folders = await Engine.folders('remove', dir);
    _load();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight) {
      _select(_index + 1);
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _select(_index - 1);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _select(_index + _cols);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      _select(_index - _cols);
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _set();
    } else if (k == LogicalKeyboardKey.keyF) {
      _favourite();
    } else if (k == LogicalKeyboardKey.delete) {
      _delete();
    } else if (k == LogicalKeyboardKey.escape) {
      exit(0);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.of(widget.theme);
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Row(
        children: [
          Expanded(child: _library(p)),
          SizedBox(width: 380, child: _previewPane(p)),
        ],
      ),
    );
  }

  Widget _library(ForgePalette p) {
    final shown = _shown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 22, 28, 6),
          child: Text(
            'Wallpapers',
            style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in _Section.values)
                _Chip(
                  palette: p,
                  label: _sectionNames[s]!,
                  selected: s == _section,
                  onTap: () {
                    setState(() {
                      _section = s;
                      _index = 0;
                    });
                    _loadPalette();
                  },
                ),
            ],
          ),
        ),
        if (_section == _Section.online)
          Expanded(
            child: OnlinePane(
              palette: p,
              onSet: (path) async {
                final err = await Engine.set(path);
                if (!mounted) return;
                setState(() {
                  _status = err ?? 'Set';
                  if (err == null) _current = path;
                });
                _load();
              },
            ),
          ),
        if (_section != _Section.online)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final f in _folders)
                  _Chip(
                    palette: p,
                    label: f.split('/').last,
                    icon: Icons.close_rounded,
                    onTap: () => _removeFolder(f),
                    tooltip: 'Stop showing $f',
                  ),
                _Chip(palette: p, label: 'Add a folder', icon: Icons.create_new_folder_rounded, onTap: _addFolder),
              ],
            ),
          ),
        if (_section != _Section.online)
          Expanded(
            child: _loading
                ? Center(
                    child: Text('Looking for pictures…', style: TextStyle(color: p.dimText)),
                  )
                : shown.isEmpty
                ? Center(
                    child: Text('Nothing here yet', style: TextStyle(color: p.dimText)),
                  )
                : LayoutBuilder(
                    builder: (context, c) {
                      _cols = math.max(2, (c.maxWidth / 210).floor());
                      return GridView.builder(
                        padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: _cols,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 16 / 10,
                        ),
                        itemCount: shown.length,
                        itemBuilder: (context, i) => _Tile(
                          wallpaper: shown[i],
                          palette: p,
                          selected: i == _index,
                          current: shown[i].path == _current,
                          onTap: () {
                            _select(i);
                            _focus.requestFocus();
                          },
                          onDoubleTap: _set,
                        ),
                      );
                    },
                  ),
          ),
      ],
    );
  }

  Widget _previewPane(ForgePalette p) {
    final w = _selected;
    final pal = _palette != null && _paletteFor == w?.path ? _palette : null;
    // The theme as this picture would make it (with colour from wallpaper).
    var t = widget.theme;
    if (pal != null) {
      t = t.copyWith(accent: parseHex(t.dark ? pal.darkPrimary : pal.lightPrimary), tintHue: pal.hue);
    }
    return Container(
      color: p.sidebar,
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _MockDesktop(image: w?.path, theme: t),
          const SizedBox(height: 14),
          Text(
            w?.name ?? '',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.text),
          ),
          Text(
            w == null ? '' : (w.cast ? 'Forge wallpaper' : w.folder),
            style: TextStyle(fontSize: 12, color: p.dimText),
          ),
          const SizedBox(height: 12),
          if (pal != null)
            Row(
              children: [
                for (final c in [pal.source, pal.darkPrimary, pal.lightPrimary])
                  Container(
                    width: 26,
                    height: 26,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(color: parseHex(c), shape: BoxShape.circle),
                  ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    'Its colours: the accent would be ${t.dark ? pal.darkPrimary : pal.lightPrimary}',
                    style: TextStyle(fontSize: 12, color: p.dimText),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PillButton(
                palette: p,
                label: 'Set',
                icon: Icons.wallpaper_rounded,
                filled: true,
                onTap: w == null ? null : () => _set(),
              ),
              PillButton(
                palette: p,
                label: 'Set + colour',
                icon: Icons.palette_rounded,
                onTap: w == null ? null : () => _set(colour: true),
              ),
              PillButton(
                palette: p,
                label: w?.favourite == true ? 'Favourite' : 'Add to favourites',
                icon: w?.favourite == true ? Icons.star_rounded : Icons.star_outline_rounded,
                onTap: w == null ? null : _favourite,
              ),
            ],
          ),
          const Spacer(),
          if (_rotation.isNotEmpty) _rotationCard(p),
          const SizedBox(height: 10),
          Text(_status, style: TextStyle(fontSize: 12, color: p.dimText)),
          Text(
            'Arrows move · Enter sets · F favourites · Delete removes a download · Esc closes',
            style: TextStyle(fontSize: 11, color: p.dimText),
          ),
        ],
      ),
    );
  }
}

extension on _WallpapersPageState {
  /// Change by itself: how often, from where, and at login (the full set,
  /// with pauses and times of day, is `hearthctl wallpaper rotation`).
  Widget _rotationCard(ForgePalette p) {
    void set(String k, String v) {
      // ignore: invalid_use_of_protected_member
      setState(() => _rotation = {..._rotation, k: v});
      Engine.setRotation({k: v});
    }

    final interval = _rotation['interval'] ?? 'off';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionLabel('Change by itself', palette: p),
      Segmented<String>(
        palette: p,
        options: const {'off': 'Off', '15m': '15 min', 'hourly': 'Hourly', 'daily@09:00': 'Daily'},
        value: interval.startsWith('daily@') ? 'daily@09:00' : interval,
        onChanged: (v) => set('interval', v),
      ),
      const SizedBox(height: 8),
      Segmented<String>(
        palette: p,
        options: const {'library': 'All', 'favourites': 'Favourites', 'forge': 'Forge', 'nasa': 'NASA daily'},
        value: const {'library', 'favourites', 'forge', 'nasa'}.contains(_rotation['source']) ? _rotation['source']! : 'library',
        onChanged: (v) => set('source', v),
      ),
      Row(children: [
        Expanded(child: Text('A new one at login', style: TextStyle(fontSize: 12.5, color: p.text))),
        Switch(value: _rotation['login'] == 'on', onChanged: (v) => set('login', v ? 'on' : 'off')),
      ]),
    ]);
  }
}

/// The picture with a panel and a window over it, in the theme's colours.
class _MockDesktop extends StatelessWidget {
  const _MockDesktop({required this.image, required this.theme});

  final String? image;
  final ForgeTheme theme;

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.of(theme);
    final c = ThemeColours(theme);
    final r = theme.cornerRadius.toDouble() * 0.6;
    return AspectRatio(
      aspectRatio: 16 / 10,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (image != null)
              Image.file(
                File(image!),
                fit: BoxFit.cover,
                cacheWidth: 760,
                errorBuilder: (_, _, _) => Container(color: p.window),
              )
            else
              Container(color: p.window),
            Align(
              alignment: Alignment.topCenter,
              child: Container(
                height: 18,
                color: c.tint(c.base.window.$1).withAlpha(c.windowAlpha + 40),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    Container(
                      width: 22,
                      height: 7,
                      decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(4)),
                    ),
                    const Spacer(),
                    Container(
                      width: 30,
                      height: 5,
                      decoration: BoxDecoration(color: p.dimText, borderRadius: BorderRadius.circular(3)),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(46, 40, 46, 26),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(r),
                child: Container(
                  color: c.tint(c.base.window.$1).withAlpha(c.windowAlpha + 40),
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 90,
                        height: 8,
                        decoration: BoxDecoration(color: p.text, borderRadius: BorderRadius.circular(4)),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        width: 140,
                        height: 6,
                        decoration: BoxDecoration(color: p.dimText, borderRadius: BorderRadius.circular(3)),
                      ),
                      const Spacer(),
                      Container(
                        width: 64,
                        height: 20,
                        decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(10)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.wallpaper,
    required this.palette,
    required this.selected,
    required this.current,
    required this.onTap,
    required this.onDoubleTap,
  });

  final Wallpaper wallpaper;
  final ForgePalette palette;
  final bool selected, current;
  final VoidCallback onTap, onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final src = wallpaper.thumbnail ?? wallpaper.path;
    return GestureDetector(
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? p.accent : Colors.transparent, width: 3),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.file(
                File(src),
                fit: BoxFit.cover,
                cacheWidth: 400,
                errorBuilder: (_, _, _) => Container(
                  color: p.sidebar,
                  child: Icon(Icons.broken_image_rounded, color: p.dimText),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(8, 14, 8, 6),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Color(0xAA000000)],
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          wallpaper.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 12),
                        ),
                      ),
                      if (current) const Icon(Icons.check_circle_rounded, color: Colors.white, size: 15),
                      if (wallpaper.favourite) const Icon(Icons.star_rounded, color: Colors.white, size: 15),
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

class _Chip extends StatelessWidget {
  const _Chip({
    required this.palette,
    required this.label,
    this.selected = false,
    this.icon,
    required this.onTap,
    this.tooltip,
  });

  final ForgePalette palette;
  final String label;
  final bool selected;
  final IconData? icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final chip = InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? p.accent.withAlpha(60) : p.sidebar,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? p.accent : Colors.transparent),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyle(fontSize: 12.5, color: p.text)),
            if (icon != null) ...[const SizedBox(width: 6), Icon(icon, size: 14, color: p.dimText)],
          ],
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, child: chip);
  }
}

class _FolderDialog extends StatefulWidget {
  const _FolderDialog({required this.palette});

  final ForgePalette palette;

  @override
  State<_FolderDialog> createState() => _FolderDialogState();
}

class _FolderDialogState extends State<_FolderDialog> {
  final _ctl = TextEditingController(text: '${Platform.environment['HOME'] ?? ''}/Pictures/');

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return AlertDialog(
      backgroundColor: p.window,
      title: Text('Add a folder', style: TextStyle(color: p.text)),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _ctl,
          autofocus: true,
          style: TextStyle(color: p.text),
          decoration: const InputDecoration(hintText: '/path/to/pictures'),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, _ctl.text), child: const Text('Add')),
      ],
    );
  }
}
