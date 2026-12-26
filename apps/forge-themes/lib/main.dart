// Forge Themes: the desktop's look in one app. Pages:
//   Themes            built-in and saved themes; a theme can bring a wallpaper
//   Wallpapers        the wallpaper engine's library (wallpapers.dart)
//   Colours & Glass   light/dark, accent (or colour from the wallpaper), glass,
//                     surfaces, shape: glass and shape apply live as sliders
//                     move, colours on release
//   Motion            how windows open, close, minimise and settle (motion.dart)
//   Terminal & Fetch  Forge Terminal's fetch screen (fetch.dart)
//
//   forge-themes [--page themes|wallpapers|live|colours|motion|fetch]
//   forge-themes --apply <theme>  apply a built-in or saved theme (by id) or a
//                                 theme .json file (and its wallpaper), and exit
//   forge-themes --list           the themes, one "id<TAB>name" per line
// (forge-themekit is a link to it, for the Theming Kit's old callers.)
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'apply.dart';
import 'engine.dart';
import 'fetch.dart';
import 'live.dart';
import 'motion.dart';
import 'wallpapers.dart';

enum Page { themes, wallpapers, live, colours, motion, fetch }

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (args.contains('--list')) {
    for (final t in [...builtInThemes, ...ForgeTheme.saved()]) {
      stdout.writeln('${t.id}\t${t.name}');
    }
    exit(0);
  }
  final i = args.indexOf('--apply');
  if (i >= 0) {
    final want = i + 1 < args.length ? args[i + 1] : '';
    final theme = _find(want);
    if (theme == null) {
      stderr.writeln('forge-themes: no theme "$want" '
          '(${[...builtInThemes, ...ForgeTheme.saved()].map((t) => t.id).join(', ')})');
      exit(1);
    }
    await Applier().all(theme);
    stdout.writeln('applied ${theme.name}');
    exit(0);
  }
  final di = args.indexOf('--motion-demo');
  if (di >= 0) {
    runApp(MotionDemo(ms: (di + 1 < args.length ? int.tryParse(args[di + 1]) : null) ?? 1800));
    return;
  }
  final pi = args.indexOf('--page');
  final page = pi >= 0 && pi + 1 < args.length
      ? Page.values.firstWhere((p) => p.name == args[pi + 1], orElse: () => Page.themes)
      : Page.themes;
  runApp(ThemeKitApp(page: page));
}

ForgeTheme? _find(String want) {
  for (final t in [...builtInThemes, ...ForgeTheme.saved()]) {
    if (t.id == want || t.name.toLowerCase() == want.toLowerCase()) return t;
  }
  final f = File(want);
  if (want.endsWith('.json') && f.existsSync()) {
    try {
      return ForgeTheme.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {}
  }
  return null;
}

class ThemeKitApp extends StatefulWidget {
  const ThemeKitApp({super.key, this.page = Page.themes});

  final Page page;

  @override
  State<ThemeKitApp> createState() => _ThemeKitAppState();
}

class _ThemeKitAppState extends State<ThemeKitApp> {
  final _applier = Applier();
  late Page _page = widget.page;
  bool _keepWallpaper = keepWallpaper;
  StreamSubscription<FileSystemEvent>? _watch;

  @override
  void initState() {
    super.initState();
    // theme.json changed by someone else (the wallpaper engine's colours,
    // `forge theme`): show it. The app's own writes come back the same.
    final dir = ForgeTheme.currentFile.parent;
    if (dir.existsSync()) {
      _watch = dir.watch().listen((e) {
        if (!ForgeTheme.isThemeChange(e)) return;
        final now = ForgeTheme.current();
        if (now != null && mounted) setState(() => _theme = _theme.id == now.id ? now : now.copyWith(id: _theme.id, name: _theme.name));
      });
    }
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }
  late ForgeTheme _theme = ForgeTheme.current() ?? ForgePalette.current().theme;
  List<ForgeTheme> _saved = ForgeTheme.saved();
  Timer? _glassTimer;
  bool _busy = false;
  bool _pendingColours = false;

  ForgePalette get _p => ForgePalette.of(_theme);

  /// The preset the current settings came from (null once edited).
  String? get _selectedId {
    for (final t in [...builtInThemes, ..._saved]) {
      if (t.id == _theme.id && _same(t, _theme)) return t.id;
    }
    return null;
  }

  static bool _same(ForgeTheme a, ForgeTheme b) {
    // Motion is the desktop's, not the theme's.
    Map<String, Object?> look(ForgeTheme t) => t.toJson()..removeWhere((k, _) => k == 'name' || motionKeys.contains(k));
    final ja = look(a), jb = look(b);
    return ja.toString() == jb.toString();
  }

  // --- Applying -------------------------------------------------------------

  void _edit(ForgeTheme t, {bool glass = false, bool colours = false}) {
    setState(() => _theme = t.id == 'custom' ? t : t.copyWith(id: 'custom', name: 'Custom'));
    if (glass) {
      _glassTimer?.cancel();
      _glassTimer = Timer(const Duration(milliseconds: 140), () => _applier.glass(_theme));
    }
    if (colours) _applyColours();
  }

  Future<void> _applyColours() async {
    if (_busy) {
      _pendingColours = true;
      return;
    }
    setState(() => _busy = true);
    try {
      await _applier.colours(_theme);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (_pendingColours) {
      _pendingColours = false;
      _applyColours();
    }
  }

  Future<void> _pick(ForgeTheme t) async {
    setState(() {
      _theme = t;
      _busy = true;
    });
    try {
      await _applier.all(t);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAs() async {
    final name = await showDialog<String>(
      context: _navigator.currentContext!,
      builder: (context) => _NameDialog(palette: _p, initial: _theme.id == 'custom' ? '' : _theme.name),
    );
    if (name == null || name.trim().isEmpty) return;
    final id = name.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    // A saved theme keeps the wallpaper it was made with.
    final t = keepMotion(_theme.copyWith(id: 'user-$id', name: name.trim(), wallpaper: await Engine.current()));
    t.writeTo(File('${ForgeTheme.savedDir.path}/${t.id}.json'));
    t.writeTo(ForgeTheme.currentFile);
    setState(() {
      _theme = t;
      _saved = ForgeTheme.saved();
    });
  }

  void _delete(ForgeTheme t) {
    final f = File('${ForgeTheme.savedDir.path}/${t.id}.json');
    if (f.existsSync()) f.deleteSync();
    setState(() => _saved = ForgeTheme.saved());
  }

  final _navigator = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return MaterialApp(
      navigatorKey: _navigator,
      debugShowCheckedModeBanner: false,
      title: 'Forge Themes',
      color: Colors.transparent,
      theme: p.materialTheme(),
      home: Scaffold(
        backgroundColor: p.window,
        body: Row(children: [
          _Rail(palette: p, page: _page, onPage: (pg) => setState(() => _page = pg)),
          Expanded(
            child: switch (_page) {
              // In a narrow window the gallery gives way, so the theme's
              // own side stays readable.
              Page.themes => LayoutBuilder(
                  builder: (context, box) => Row(children: [
                    _Gallery(
                      width: (box.maxWidth - 300).clamp(170, 300).toDouble(),
                      palette: p,
                      selectedId: _selectedId,
                      saved: _saved,
                      onPick: _pick,
                      onDelete: _delete,
                    ),
                    Expanded(child: _themeDetail(p)),
                  ]),
                ),
              Page.wallpapers => WallpapersPage(theme: _theme, onColourFromWallpaper: _colourFromWallpaper),
              Page.live => LivePage(palette: p),
              Page.colours => _controls(p),
              Page.motion => MotionPage(theme: _theme, onTheme: (t) => setState(() => _theme = t)),
              Page.fetch => FetchPage(palette: p),
            },
          ),
        ]),
      ),
    );
  }

  /// "Set + colour": the accent follows the wallpaper from now on.
  Future<void> _colourFromWallpaper() async {
    final t = keepMotion(_theme.copyWith(accentFromWallpaper: true));
    setState(() => _theme = t);
    t.writeTo(ForgeTheme.currentFile);
  }

  /// The theme's name and "Save as theme", which drops below it when there
  /// isn't room for both.
  Widget _head(ForgePalette p, String name, String line) => SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 10,
          children: [
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text)),
              Text(line, style: TextStyle(fontSize: 13, color: p.dimText)),
            ]),
            PillButton(palette: p, label: 'Save as theme', icon: Icons.bookmark_add_rounded, filled: true, onTap: _saveAs),
          ],
        ),
      );

  /// The Themes page's right side: the theme, its preview and wallpaper.
  Widget _themeDetail(ForgePalette p) {
    final t = _theme;
    return ListView(padding: const EdgeInsets.fromLTRB(28, 22, 28, 28), children: [
      _head(p, t.name, _busy ? 'Applying…' : 'Pick a theme on the left; it applies at once'),
      const SizedBox(height: 16),
      _Preview(theme: t),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Keep my wallpaper', style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
            Text(
                t.wallpaper == null
                    ? 'This theme doesn\'t bring a wallpaper'
                    : 'Themes bring their wallpaper (this one: ${t.wallpaper!.split('/').last}) unless this is on',
                style: TextStyle(color: p.dimText, fontSize: 12)),
          ]),
        ),
        Switch(
          value: _keepWallpaper,
          onChanged: (v) {
            keepWallpaper = v;
            setState(() => _keepWallpaper = v);
          },
        ),
      ]),
    ]);
  }

  Widget _controls(ForgePalette p) {
    final t = _theme;
    String pct(double v) => '${v.round()}%';
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 12),
        child: _head(p, t.name, _busy ? 'Applying…' : 'Applied to the desktop as you change it'),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 28),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: _Preview(theme: t),
            ),
            _section(p, 'Colour'),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
              child: Row(children: [
                Text('Mode', style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                const Spacer(),
                Segmented<bool>(
                  palette: p,
                  options: const {true: 'Dark', false: 'Light'},
                  value: t.dark,
                  onChanged: (v) => _edit(t.copyWith(dark: v, followWallpaperBrightness: false), colours: true),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Colour from wallpaper', style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                    Text('The accent and glass tint follow the picture; picking an accent turns it off',
                        style: TextStyle(color: p.dimText, fontSize: 12)),
                  ]),
                ),
                Switch(value: t.accentFromWallpaper, onChanged: (v) => _edit(t.copyWith(accentFromWallpaper: v), colours: true)),
              ]),
            ),
            if (t.accentFromWallpaper)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Row(children: [
                  Expanded(
                    child: Text('Dark or light follows the picture too',
                        style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                  ),
                  Switch(
                      value: t.followWallpaperBrightness,
                      onChanged: (v) => _edit(t.copyWith(followWallpaperBrightness: v), colours: true)),
                ]),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
              child: Wrap(spacing: 10, runSpacing: 10, children: [
                for (final c in _accents)
                  _Swatch(
                    colour: c,
                    selected: c.toARGB32() == t.accent.toARGB32(),
                    onTap: () => _edit(t.copyWith(accent: c, accentFromWallpaper: false), colours: true),
                  ),
              ]),
            ),
            ForgeSlider(
              palette: p,
              label: 'Accent',
              value: HSLColor.fromColor(t.accent).hue,
              min: 0,
              max: 359,
              track: hueGradient,
              format: (v) => hex(t.accent),
              onChanged: (v) => _edit(t.copyWith(
                  accent: HSLColor.fromColor(t.accent).withHue(v).toColor())),
              onChangeEnd: (_) => _applyColours(),
            ),
            ForgeSlider(
              palette: p,
              label: 'Glass tint',
              value: t.tintHue,
              min: 0,
              max: 359,
              track: hueGradient,
              format: (v) => '${v.round()}°',
              hint: 'The colour the glass leans towards',
              onChanged: (v) => _edit(t.copyWith(tintHue: v)),
              onChangeEnd: (_) => _applyColours(),
            ),
            ForgeSlider(
              palette: p,
              label: 'Tint strength',
              value: t.tintStrength,
              min: 0,
              max: 2,
              format: (v) => v == 0 ? 'Neutral' : '${(v * 100).round()}%',
              hint: '0 is neutral grey glass, 100% is Forge Glass',
              onChanged: (v) => _edit(t.copyWith(tintStrength: v)),
              onChangeEnd: (_) => _applyColours(),
            ),
            _section(p, 'Liquid glass'),
            ForgeSlider(
              palette: p, label: 'Blur', value: t.blur.toDouble(), min: 1, max: 15, divisions: 14,
              hint: 'How frosted: low is clear glass, high is frosted',
              onChanged: (v) => _edit(t.copyWith(blur: v.round()), glass: true),
            ),
            ForgeSlider(
              palette: p, label: 'Vibrancy', value: t.saturation, min: 0.5, max: 2.5,
              format: (v) => '${(v * 100).round()}%',
              hint: 'How rich the colours behind the glass look',
              onChanged: (v) => _edit(t.copyWith(saturation: v), glass: true),
            ),
            ForgeSlider(
              palette: p, label: 'Edge width', value: t.lensWidth, min: 0, max: 4,
              format: (v) => v == 0 ? 'Off' : '${(v / 2).round().clamp(1, 3)} px',
              hint: 'How wide the lit edge around each window is',
              onChanged: (v) => _edit(t.copyWith(lensWidth: v), glass: true),
            ),
            ForgeSlider(
              palette: p, label: 'Edge light', value: t.lensStrength.toDouble(), min: 0, max: 20,
              divisions: 20, format: (v) => v == 0 ? 'Off' : v.round().toString(),
              hint: 'How bright the edge catches the light',
              onChanged: (v) => _edit(t.copyWith(lensStrength: v.round()), glass: true),
            ),
            ForgeSlider(
              palette: p, label: 'Grain', value: t.grain.toDouble(), min: 0, max: 14,
              divisions: 14, format: (v) => v == 0 ? 'Off' : v.round().toString(),
              hint: 'A fine noise texture over the frost',
              onChanged: (v) => _edit(t.copyWith(grain: v.round()), glass: true),
            ),
            _section(p, 'Surfaces'),
            ForgeSlider(
              palette: p, label: 'Windows', value: t.windowOpacity.toDouble(), min: 15, max: 100,
              divisions: 85, format: pct,
              hint: 'How solid window backgrounds are; lower shows more glass',
              onChanged: (v) => _edit(t.copyWith(windowOpacity: v.round())),
              onChangeEnd: (_) => _applyColours(),
            ),
            ForgeSlider(
              palette: p, label: 'Menus and toolbars', value: t.menuOpacity.toDouble(), min: 15,
              max: 100, divisions: 85, format: pct,
              hint: 'Apps opened after the change pick it up',
              onChanged: (v) => _edit(t.copyWith(menuOpacity: v.round())),
              onChangeEnd: (_) => _applyColours(),
            ),
            ForgeSlider(
              palette: p, label: 'Terminal', value: t.terminalOpacity.toDouble(), min: 15,
              max: 100, divisions: 85, format: pct,
              onChanged: (v) => _edit(t.copyWith(terminalOpacity: v.round())),
              onChangeEnd: (_) => _applyColours(),
            ),
            // Forge Terminal's 16 colours, the prompt's and Forge Code's
            // (docs/terminal-palette.md).
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 2, 24, 10),
              child: Row(children: [
                Text('Terminal colours', style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                const Spacer(),
                Segmented<String>(
                  palette: p,
                  options: const {'accent': 'From the accent', 'classic': 'Classic'},
                  value: t.terminalPalette,
                  onChanged: (v) => _edit(t.copyWith(terminalPalette: v), colours: true),
                ),
              ]),
            ),
            _section(p, 'Shape'),
            ForgeSlider(
              palette: p, label: 'Corner radius', value: t.cornerRadius.toDouble(), min: 0, max: 24,
              divisions: 24, format: (v) => '${v.round()} px',
              hint: 'Windows and menus (the dock keeps its own)',
              onChanged: (v) => _edit(t.copyWith(cornerRadius: v.round()), glass: true),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget _section(ForgePalette p, String text) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: SectionLabel(text, palette: p),
      );
}

const _accents = [
  Color(0xFF7F8EF5), Color(0xFF5CC8FF), Color(0xFF4FE3C1), Color(0xFF22A884),
  Color(0xFFA3D65C), Color(0xFFFFC145), Color(0xFFFF8A4C), Color(0xFFFF5C6C),
  Color(0xFFFF7AA8), Color(0xFFB57BFF),
];

class _Swatch extends StatelessWidget {
  const _Swatch({required this.colour, required this.selected, required this.onTap});

  final Color colour;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: colour,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: selected ? 3 : 0),
          boxShadow: [BoxShadow(color: colour.withValues(alpha: 0.5), blurRadius: selected ? 10 : 0)],
        ),
      ),
    );
  }
}

/// A small mock of the theme: wallpaper-like backdrop, a window with a
/// sidebar, text and an accent button, in the theme's own colours.
class _Preview extends StatelessWidget {
  const _Preview({required this.theme});

  final ForgeTheme theme;

  @override
  Widget build(BuildContext context) {
    final p = ForgePalette.of(theme);
    final c = ThemeColours(theme);
    final r = theme.cornerRadius.toDouble();
    final backdrop = theme.dark
        ? [c.tint(const Color(0xFF2B2F6E)), c.tint(const Color(0xFF6B3A6E)), const Color(0xFFB0685A)]
        : [c.tint(const Color(0xFFB8C2F2)), c.tint(const Color(0xFFE6C3E8)), const Color(0xFFF2CFB8)];
    const least = 360.0;
    return LayoutBuilder(
      builder: (context, box) => FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: box.maxWidth < least ? least : box.maxWidth,
          child: _mock(p, c, r, backdrop),
        ),
      ),
    );
  }

  Widget _mock(ForgePalette p, ThemeColours c, double r, List<Color> backdrop) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: 190,
        decoration: BoxDecoration(gradient: LinearGradient(colors: backdrop)),
        padding: const EdgeInsets.fromLTRB(40, 26, 40, 26),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(r),
          child: Container(
            color: c.tint(c.base.window.$1).withAlpha(c.windowAlpha + 40),
            child: Row(children: [
              Container(
                width: 120,
                color: p.sidebar,
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final (i, label) in ['Home', 'Music', 'Photos'].indexed)
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: i == 0 ? p.accent.withValues(alpha: 0.88) : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Text(label,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: i == 0 ? p.onAccent : p.text)),
                    ),
                ]),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(theme.name,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: p.text)),
                    const SizedBox(height: 4),
                    Text('Liquid glass, your colours.',
                        style: TextStyle(fontSize: 12, color: p.dimText)),
                    const Spacer(),
                    Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(16)),
                        child: Text('Open',
                            style: TextStyle(color: p.onAccent, fontSize: 12, fontWeight: FontWeight.w600)),
                      ),
                      const SizedBox(width: 8),
                      Text('Link', style: TextStyle(color: c.link, fontSize: 12)),
                    ]),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The themes: built-in ones and the user's own.
class _Gallery extends StatelessWidget {
  const _Gallery({
    required this.width,
    required this.palette,
    required this.selectedId,
    required this.saved,
    required this.onPick,
    required this.onDelete,
  });

  final ForgePalette palette;
  final String? selectedId;
  final List<ForgeTheme> saved;
  final void Function(ForgeTheme) onPick;
  final void Function(ForgeTheme) onDelete;
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    Widget grid(List<ForgeTheme> themes, {bool deletable = false}) => GridView.count(
          crossAxisCount: width < 230 ? 1 : 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.05,
          children: [
            for (final t in themes)
              _ThemeTile(
                theme: t,
                palette: p,
                selected: t.id == selectedId,
                onTap: () => onPick(t),
                onDelete: deletable ? () => onDelete(t) : null,
              ),
          ],
        );
    return Container(
      width: width,
      color: p.sidebar,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 22, 18, 22),
        children: [
          Row(children: [
            Icon(Icons.palette_rounded, color: p.accent, size: 24),
            const SizedBox(width: 10),
            Text('Themes',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.text)),
          ]),
          SectionLabel('Themes', palette: p),
          grid(builtInThemes),
          if (saved.isNotEmpty) ...[
            SectionLabel('Your themes', palette: p),
            grid(saved, deletable: true),
          ],
        ],
      ),
    );
  }
}

class _ThemeTile extends StatelessWidget {
  const _ThemeTile({
    required this.theme,
    required this.palette,
    required this.selected,
    required this.onTap,
    this.onDelete,
  });

  final ForgeTheme theme;
  final ForgePalette palette;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final c = ThemeColours(theme);
    final glass = c.tint(c.base.window.$1);
    return GlassCard(
      palette: palette,
      selected: selected,
      padding: const EdgeInsets.all(8),
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [glass, c.tint(c.base.complementary.$1), theme.accent.withValues(alpha: 0.7)],
                stops: const [0, 0.6, 1],
              ),
            ),
            child: Stack(children: [
              Positioned(
                left: 10,
                bottom: 10,
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(color: theme.accent, shape: BoxShape.circle),
                ),
              ),
              if (onDelete != null)
                Positioned(
                  right: 2,
                  top: 2,
                  child: IconButton(
                    iconSize: 16,
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Delete theme',
                    icon: const Icon(Icons.close_rounded, color: Colors.white70),
                    onPressed: onDelete,
                  ),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 6),
        Text(theme.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: palette.text)),
      ]),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.palette, required this.initial});

  final ForgePalette palette;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return AlertDialog(
      backgroundColor: p.dark ? const Color(0xFF1E2139) : const Color(0xFFF7F6FC),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text('Save theme', style: TextStyle(color: p.text, fontWeight: FontWeight.w700)),
      content: TextField(
        controller: _name,
        autofocus: true,
        style: TextStyle(color: p.text),
        decoration: InputDecoration(hintText: 'Name', hintStyle: TextStyle(color: p.dimText)),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(context)),
        PillButton(palette: p, label: 'Save', filled: true, onTap: () => Navigator.pop(context, _name.text)),
      ],
    );
  }
}

/// The pages, down the left.
class _Rail extends StatelessWidget {
  const _Rail({required this.palette, required this.page, required this.onPage});

  final ForgePalette palette;
  final Page page;
  final void Function(Page) onPage;

  static const _items = {
    Page.themes: (Icons.palette_rounded, 'Themes'),
    Page.wallpapers: (Icons.wallpaper_rounded, 'Wallpapers'),
    Page.live: (Icons.motion_photos_on_rounded, 'Live'),
    Page.colours: (Icons.tune_rounded, 'Colours\n& Glass'),
    Page.motion: (Icons.animation_rounded, 'Motion'),
    Page.fetch: (Icons.terminal_rounded, 'Terminal\n& Fetch'),
  };

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      width: 92,
      color: p.sidebar,
      child: Column(children: [
        SidebarHead(palette: p),
        // Scrolls in a window too short for them all.
        Expanded(
          child: ListView(padding: EdgeInsets.zero, children: [
        for (final MapEntry(key: pg, value: (icon, label)) in _items.entries)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => onPage(pg),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: pg == page ? p.accent.withAlpha(50) : null,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(children: [
                  Icon(icon, color: pg == page ? p.accent : p.dimText, size: 22),
                  const SizedBox(height: 4),
                  Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: p.text, height: 1.2)),
                ]),
              ),
            ),
          ),
          ]),
        ),
      ]),
    );
  }
}
