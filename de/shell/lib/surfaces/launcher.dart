// The search (Super+Space): fuzzy app search, a
// calculator, recent files, file search (by name and by what is inside),
// Ask (the local model) and every app one key away.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/focus.dart';
import '../services/pictures.dart';
import '../services/ask.dart';
import '../services/panes.dart';
import '../services/programs.dart';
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
  const LauncherItem({required this.leading, required this.title, required this.subtitle, required this.run, this.aside = '', this.marked});
  final Widget leading;
  final String title, subtitle;

  /// Quiet, after the title: the folder.
  final String aside;

  /// The subtitle with the match marked: what is before it, it, and after.
  final (String, String, String)? marked;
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
  final _scroll = ScrollController();
  int _selected = 0;

  /// Every row is this high: its 40 and the padding around it.
  static const _rowHeight = 62.0;

  /// A search for what is typed now has not answered yet; meanwhile the list
  /// does not get shorter.
  bool _pending = false;
  double _height = 0;

  /// The apps for (query, every app, the installed list), found once.
  (String, bool, List<DesktopApp>)? _foundFor;
  List<DesktopApp> _found = const [];

  /// Every app, without having typed anything.
  bool _all = false;
  List<FileHit> _files = const [];
  List<RecentFile> _recent = const [];

  /// "wallpaper words": matching pictures from the wallpaper library.
  List<WallpaperItem> _walls = const [];
  List<WallpaperItem>? _library;
  Timer? _searchTimer;

  /// Lines inside files that match; [_searches] numbers the keys typed.
  List<TextHit> _texts = const [];
  static int _searches = 0;
  final _ask = AskController();

  Search? get _settings => ShellState.instance.config?.search;

  /// Looked up once per launcher: Ask needs Ollama.
  late final bool _ollama = hasProgram('ollama');
  bool get _canAsk => _ollama && (_settings?.ask ?? true);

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
    // What was installed since the last time.
    ShellState.instance.refreshApps().then((_) {
      if (mounted) setState(() {});
    }).catchError((Object e) => stderr.writeln('apps: $e'));
    _ask.addListener(_answered);
    ShellState.instance.holdEscape = _holdEscape;
  }

  void _answered() {
    if (!mounted) return;
    // Not the selection: the arrows work while the words arrive.
    setState(() {});
  }

  bool _holdEscape() {
    if (!mounted || !_ask.running) return false;
    _ask.stop();
    return true;
  }

  /// Nothing goes on once the launcher is closed, and nothing is kept.
  void _forget() {
    _searchTimer?.cancel();
    _stopTextSearch();
    _ask.clear();
  }

  void _stopTextSearch() => cancelTextSearch(seq: BigInt.from(++_searches));

  /// Takes the keyboard whenever it is (re)opened; autofocus alone would
  /// lose to whatever the overlay focused before.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (PaneScope.maybeOf(context)?.open ?? true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    } else if (_ask.active || _texts.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _forget();
      });
    }
  }

  @override
  void dispose() {
    _ask.removeListener(_answered);
    if (ShellState.instance.holdEscape == _holdEscape) ShellState.instance.holdEscape = null;
    _forget();
    _query.dispose();
    _focus.dispose();
    _scroll.dispose();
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
    final key = (_query.text.trim().toLowerCase(), _all, ShellState.instance.apps);
    if (key != _foundFor) {
      _foundFor = key;
      _found = _match(key.$1);
    }
    return _found;
  }

  List<DesktopApp> _match(String q) {
    final s = ShellState.instance;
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
    _searchTimer?.cancel();
    _stopTextSearch();
    final q = _query.text.trim();
    final lower = q.toLowerCase();
    final words = _wallpaperWords(_query.text);
    final search = words == null && q.length >= 3;
    setState(() {
      _selected = 0;
      // What still matches stays until the new results replace it, so rows
      // don't vanish and come back at every key.
      _files = search ? [for (final f in _files) if (f.name.toLowerCase().contains(lower)) f] : const [];
      _texts = search ? [for (final h in _texts) if (_line(h).toLowerCase().contains(lower)) h] : const [];
      _walls = words != null ? [for (final w in _walls) if (w.name.toLowerCase().contains(words)) w] : const [];
      _pending = search;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (words != null) _searchWallpapers(words);
    if (!search) return;
    final seq = _searches;
    _searchTimer = Timer(const Duration(milliseconds: 300), () => _search(seq, q));
  }

  static String _line(TextHit h) => '${h.before}${h.matched}${h.after}';

  /// Files by name and by what is inside, shown in one go (unless reading
  /// inside them takes long). A newer key stops both.
  Future<void> _search(int seq, String q) async {
    bool stale() => !mounted || seq != _searches;
    try {
      final names = searchFiles(seq: BigInt.from(seq), query: q, limit: 8);
      final inside = (_settings?.files ?? true)
          ? searchText(seq: BigInt.from(seq), query: q, skip: _settings?.skip ?? const [], limit: 6)
          : Future.value(const <TextHit>[]);
      final files = await names;
      var done = false;
      inside.then((_) => done = true, onError: (_) => done = true);
      await Future.any([inside, Future<void>.delayed(const Duration(milliseconds: 150))]);
      if (stale()) return;
      if (!done) setState(() => _files = files);
      final texts = await inside;
      if (stale()) return;
      setState(() {
        _files = files;
        _texts = texts;
        _pending = false;
      });
    } catch (e) {
      stderr.writeln('search: $e');
      if (!stale()) setState(() => _pending = false);
    }
  }

  void _open(String path) {
    openPath(path: path);
    ShellState.instance.closePopup();
  }

  void _askNow() {
    final q = _query.text.trim();
    if (q.isEmpty || !_canAsk) return;
    _searchTimer?.cancel();
    _stopTextSearch();
    _query.clear();
    setState(() {
      _selected = 0;
      _all = false;
      _files = const [];
      _texts = const [];
      _walls = const [];
      _pending = false;
    });
    _ask.ask(q, model: _settings?.model ?? '', skip: _settings?.skip ?? const []);
  }

  void _openHit(TextHit h) {
    final s = ShellState.instance;
    openAt(path: h.path, line: h.line, editor: s.defaultApp('editor'), terminal: s.defaultApp('terminal'));
    s.closePopup();
  }

  /// The answer stays up while the box is empty, or holds a follow-up: no
  /// app is called that, and it is a question or finds no file either.
  bool get _conversing {
    final q = _query.text.trim();
    return _ask.active && (q.isEmpty || _apps().isEmpty && (readsLikeQuestion(q) || _files.isEmpty && _texts.isEmpty));
  }

  LauncherItem _askRow(StillWater style, String q) => LauncherItem(
        leading: _glyph(style, 'circle-help'),
        title: 'Ask: $q',
        subtitle: '${_ask.active ? 'A follow-up' : 'The model on this computer'} · Ctrl+Enter',
        run: _askNow,
      );

  LauncherItem _hitRow(StillWater style, TextHit h, [String typed = '']) {
    // A hit kept from a shorter query marks what is typed now.
    final line = _line(h);
    final at = typed.isEmpty ? -1 : line.toLowerCase().indexOf(typed);
    final marked = at < 0 || line.toLowerCase().length != line.length
        ? (h.before, h.matched, h.after)
        : (line.substring(0, at), line.substring(at, at + typed.length), line.substring(at + typed.length));
    return LauncherItem(leading: _glyph(style, 'file-text'), title: h.name, aside: h.folder, subtitle: '', marked: marked, run: () => _openHit(h));
  }

  /// Under an answer: the one next step, if there is one, and the sources.
  List<LauncherItem> _answerItems(StillWater style) {
    LauncherItem step(String icon, String title, String subtitle, VoidCallback run) =>
        LauncherItem(leading: _glyph(style, icon), title: title, subtitle: subtitle, run: run);
    return [
      if (_ask.phase == AskKind.noOllama)
        step('terminal', _ask.installed ? 'Copy the command that starts Ollama' : 'Copy the command that installs Ollama', _ask.detail, () {
          Clipboard.setData(ClipboardData(text: _ask.detail));
          ShellState.instance.closePopup();
        }),
      if (_ask.phase == AskKind.noModel) step('download', 'Download ${_ask.detail}', 'A download of ${_ask.size}, by Ollama', _ask.download),
      if (_ask.phase == AskKind.busy) step('cpu', 'Answer on the processor (slower)', 'The graphics card is left alone', () => _ask.again(processor: true)),
      if (_ask.phase == AskKind.failed) step('rotate-ccw', 'Try again', 'Ask the same question', _ask.again),
      for (final h in _ask.sources) _hitRow(style, h),
    ];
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
    if (_conversing) {
      if (q.isEmpty) return _answerItems(style);
      return [
        if (_canAsk) _askRow(style, q),
        if (!readsLikeQuestion(q)) LauncherItem(leading: _glyph(style, 'terminal'), title: q, subtitle: 'Run this command', run: () => s.run(q)),
      ];
    }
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
              child: Picture(w.thumbnail ?? w.path, size: 40, fallback: _glyph(style, 'image')),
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
      for (final h in _texts)
        if (!recent.any((r) => r.path == h.path) && !_files.any((f) => f.path == h.path)) _hitRow(style, h, lower),
      if (words == null && lower.length >= 3 && ('focus'.startsWith(lower) || lower.startsWith('focus')))
        LauncherItem(
          leading: _glyph(style, 'focus'),
          title: s.system?.focus == null ? 'Start Focus' : 'Turn off Focus',
          subtitle: s.system?.focus == null ? 'Hold notifications until you are done' : focusLine(s.system!.focus!),
          run: () {
            s.daemon(Request.setFocus(enabled: s.system?.focus == null, profile: ''));
            s.closePopup();
          },
        ),
      if (words == null && lower.length >= 2 && ('find a wallpaper'.contains(lower)))
        LauncherItem(leading: _glyph(style, 'image'), title: 'Find a wallpaper', subtitle: 'Patina', run: () => s.runRole('wallpapers')),
    ];
    // As the start menu's button: found by "lock" and "lock screen".
    if (words == null && lower.length >= 3 && 'lock screen'.startsWith(lower)) {
      final item = LauncherItem(
        leading: _glyph(style, 'lock'),
        title: 'Lock',
        subtitle: 'Lock the screen',
        run: () {
          s.closePopup();
          s.comp(const Request.lock());
        },
      );
      // Its whole name, or no app starts that way: Enter locks.
      final first = lower == 'lock' || lower == 'lock screen' || !_apps().any((a) => a.name.toLowerCase().startsWith(lower));
      items.insert(first ? 0 : items.length, item);
    }
    // (A question is not a command, when it can be asked.)
    if (items.isEmpty && q.isNotEmpty && words == null && !(_canAsk && readsLikeQuestion(q))) {
      items.add(LauncherItem(leading: _glyph(style, 'terminal'), title: q, subtitle: 'Run this command', run: () => s.run(q)));
    }
    if (_canAsk && words == null && calc == null && q.length >= 3) {
      // First for a question, unless it is also the name of an app.
      final first = readsLikeQuestion(q) && (q.endsWith('?') || _apps().isEmpty);
      items.insert(first ? 0 : items.length, _askRow(style, q));
    }
    return items;
  }

  void _move(int by, int count) {
    if (_query.text.trim().isEmpty && !_all && !_ask.active) {
      setState(() {
        _all = true;
        _selected = 0;
      });
      return;
    }
    if (count == 0) return;
    setState(() => _selected = (_selected + by).clamp(0, count - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  /// Scrolls no further than it takes to show the selected row, built or not.
  void _reveal() {
    if (!mounted || !_scroll.hasClients) return;
    final at = _scroll.position, top = _selected * _rowHeight;
    final to = top < at.pixels ? top : math.max(at.pixels, top + _rowHeight - at.viewportDimension);
    if (to != at.pixels) _scroll.jumpTo(to);
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final style = StillWater.of(p);
    final screen = MediaQuery.sizeOf(context);
    final items = _items(style);
    final selected = items.isEmpty ? 0 : _selected.clamp(0, items.length - 1);
    final conversing = _conversing;
    final collapsed = _query.text.trim().isEmpty && !_all && !conversing;
    // Eight rows, or what a small screen has room for.
    final room = (screen.height - launcherTop(screen) - 12 - 68 - 12 - 24).clamp(62.0, 496.0);
    final input = weighted(500, size: 25, color: style.ink, height: 1.35);
    // Under an answer, three rows at most: the rest of the room is its text's.
    final rows = conversing ? room.clamp(62.0, 186.0) : room;
    final need = math.min(rows, items.length * _rowHeight);
    // One change of height when the results are in, not two at every key.
    _height = _pending && !conversing ? math.max(need, math.min(rows, _height)) : need;
    return GlassPanel(
      id: PaneId.launcher,
      palette: p,
      // A closed overlay shrinks to a pixel while this is still mounted.
      width: launcherWidth.clamp(0, screen.width < 24 ? 0 : screen.width - 24),
      padding: const EdgeInsets.all(12),
      radius: 28,
      origin: Alignment.topCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, _height == 0 && !_all && !conversing ? 14 : 20),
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
                    const SingleActivator(LogicalKeyboardKey.enter, control: true): _askNow,
                    const SingleActivator(LogicalKeyboardKey.numpadEnter, control: true): _askNow,
                    // While an answer is coming, Esc stops it, not the launcher.
                    if (_ask.running) const SingleActivator(LogicalKeyboardKey.escape): _ask.stop,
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
                    decoration: bareField.copyWith(hintText: _ask.active ? 'Ask a follow-up, or search' : 'Search apps, files, or type a sum', hintStyle: input.copyWith(color: style.dim)),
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
          if (conversing) _Answer(style: style, ask: _ask, room: (room - rows).clamp(72.0, 300.0), below: items.isNotEmpty),
          if (_height > 0)
            SizedBox(
              height: _height,
              // Only the rows in sight are built.
              child: ListView.builder(
                controller: _scroll,
                padding: EdgeInsets.zero,
                itemExtent: _rowHeight,
                itemCount: items.length,
                itemBuilder: (_, i) => _Row(style: style, item: items[i], selected: i == selected),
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

/// The answer, on the launcher's own glass: what was asked, the model's
/// words as plain text (nothing in them can be opened or run), and one line
/// that says where things stand.
class _Answer extends StatelessWidget {
  const _Answer({required this.style, required this.ask, required this.room, required this.below});
  final StillWater style;
  final AskController ask;
  final double room;
  final bool below;

  String get _status {
    final maybe = ask.fromFiles ? 'From your files · may be wrong' : 'Local model, may be wrong';
    return switch (ask.phase) {
      null => '',
      AskKind.searching => 'Looking in your files… Esc stops',
      AskKind.sources || AskKind.thinking => 'Thinking… Esc stops',
      AskKind.loading => 'Loading the model… Esc stops',
      AskKind.chunk => 'Answering… Esc stops',
      AskKind.done => maybe,
      AskKind.stopped => 'Stopped. Type to ask again.',
      AskKind.nothingFound => 'Nothing about this in your files. Try a word the file holds; PDF and Office files are not read.',
      AskKind.noOllama => ask.installed ? 'Ollama, which runs the model, is not running.' : 'Ollama, which runs the model, is not installed.',
      AskKind.noModel => 'The model ${ask.detail} is not on this computer yet.',
      AskKind.notLocal => 'Ask is off: Ollama is set to ${ask.detail}, which is not this computer. Set OLLAMA_HOST (or ollama= in mind.conf) to 127.0.0.1.',
      AskKind.busy => ask.detail == 'game'
          ? 'A game is running, so the model stays off the graphics card.'
          : 'The graphics card has too little free memory for the model.',
      AskKind.pulling => ask.total == BigInt.zero ? 'Starting the download… Esc stops' : 'Downloading: ${progressText(ask.done, ask.total)} · Esc stops',
      AskKind.pulled => 'Downloaded.',
      AskKind.failed => 'The model did not answer: ${ask.detail}',
    };
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, below ? 14 : 8),
      child: SizedBox(
        width: double.infinity,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(ask.question, maxLines: 2, overflow: TextOverflow.ellipsis, style: style.small),
          if (ask.answer.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: room),
                // Holds to the newest words as they arrive.
                child: SingleChildScrollView(
                  reverse: true,
                  child: SizedBox(width: double.infinity, child: Text(ask.answer.trimRight(), style: weighted(500, size: 15.5, color: style.ink, height: 1.5))),
                ),
              ),
            ),
          const SizedBox(height: 8),
          Text(_status, key: const ValueKey('ask-status'), maxLines: 3, overflow: TextOverflow.ellipsis, style: style.small),
        ]),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.style, required this.item, required this.selected});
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
              Text.rich(
                TextSpan(text: item.title, children: [if (item.aside.isNotEmpty) TextSpan(text: '  ${item.aside}', style: style.small)]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: weighted(650, size: 15.5, color: style.ink, height: 1.35),
              ),
              if (item.subtitle.isNotEmpty) Text(item.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.small.copyWith(height: 1.35)),
              if (item.marked case (final before, final matched, final after))
                Text.rich(
                  TextSpan(text: before, children: [
                    // The match, in full ink on the accent's wash.
                    TextSpan(text: matched, style: weighted(700, size: 12.5, color: style.ink).copyWith(backgroundColor: style.accent.withValues(alpha: 0.28))),
                    TextSpan(text: after),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.small.copyWith(height: 1.35),
                ),
            ]),
          ),
          if (selected) LineIcon('corner-down-left', size: 14, color: style.dim),
        ]),
      ),
    );
  }
}
