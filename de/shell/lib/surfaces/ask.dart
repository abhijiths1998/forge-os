// Touchstone's question (docs/design/setup-permissions/Prompts.dc.html), on a
// surface of its own ("touchstone-ask") above everything.
//
// Nobody may allow something by accident:
//  - nothing is listened to for 500 ms after the question is on screen;
//  - focus starts on "Don't allow", and Enter never allows;
//  - a key counts only if it goes down and up again after that, so one held
//    from before does nothing;
//  - the app's own words are boxed off as the app's.
//
// A share is the same card with the windows and screens to pick from, none
// picked beforehand. Their previews are pictures of the person's screen: they
// are decoded here, never put in Flutter's image cache, and freed with the
// card.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/access.dart';
import '../services/access_words.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';

/// How long all input is ignored (the broker refuses an early Allow too).
const armDelay = Duration(milliseconds: 500);

/// What the broker calls a program that isn't boxed and asks to share: there
/// is no app to name.
const hostSharer = 'local.program.hearth-portal';

/// A preview is at most 320 px a side; anything much bigger isn't one.
const _previewLimit = 1 << 20;

/// The design's scrim.
const _scrim = Color(0x9E0B0F24);

class AskSurface extends StatelessWidget {
  const AskSurface({super.key});

  @override
  Widget build(BuildContext context) {
    final q = Access.instance.shown;
    if (q == null) return const SizedBox.expand();
    return Material(
      type: MaterialType.transparency,
      child: ColoredBox(
        color: _scrim,
        child: LayoutBuilder(builder: (context, box) {
          final top = box.maxHeight < 700 ? 24.0 : 68.0;
          return Align(
            alignment: Alignment.topCenter,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(16, top, 16, 16),
              // A new question is a new card: its own 500 ms, focus on "no".
              child: AskCard(key: ValueKey((q.id, q.nonce)), question: q),
            ),
          );
        }),
      ),
    );
  }
}

/// The app's desktop entry, matched by the broker's id alone.
DesktopApp? entryFor(String app, List<DesktopApp> apps) {
  String element(String s) {
    var out = String.fromCharCodes(s.runes.take(40).map((c) {
      final ok = (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45;
      return ok ? c : 95;
    }));
    if (out.isEmpty || RegExp(r'^[0-9-]').hasMatch(out)) out = '_$out';
    return out;
  }

  for (final a in apps) {
    if (a.id == app) return a;
  }
  for (final a in apps) {
    if (app == 'app.local.${element(a.id)}') return a;
  }
  return null;
}

/// "Video calls, installed on this computer". Where it came from is what the
/// broker found, never a guess of ours.
String cameFrom(String app, DesktopApp? entry, AccessOrigin from) {
  final origin = switch (from) {
    AccessOrigin.package => 'installed on this computer',
    AccessOrigin.flatpak => 'installed as a Flatpak',
    AccessOrigin.website => 'a website app',
    AccessOrigin.downloadedFile => 'from a downloaded file',
    AccessOrigin.downloadedPackage => 'from a downloaded package',
    AccessOrigin.unknown => app,
  };
  final kind = entry?.genericName ?? '';
  if (kind.isNotEmpty) return '$kind, $origin';
  return origin == app ? origin : '${origin[0].toUpperCase()}${origin.substring(1)}';
}

class AskCard extends StatefulWidget {
  const AskCard({super.key, required this.question});
  final AccessQuestion question;

  @override
  State<AskCard> createState() => _AskCardState();
}

class _AskCardState extends State<AskCard> {
  late final List<AccessSource> _sources = widget.question.pick;
  bool get _picking => _sources.isNotEmpty;

  late final List<AccessTerm> _terms = [
    for (final t in widget.question.terms)
      if (!(t == AccessTerm.always && neverAlways(widget.question.permission))) t,
  ];

  // What can be focused: the things to share or the terms, then "Don't
  // allow", then "Allow".
  int get _choices => _picking ? _sources.length : _terms.length;
  int get _deny => _choices;
  int get _allow => _choices + 1;

  /// The picked source (none to start with), the one the grid was left at,
  /// and how many stand in a row.
  int? _source;
  int _at = 0, _columns = 3;
  late final List<GlobalKey> _tiles = List.generate(_sources.length, (_) => GlobalKey());
  final _previews = <int, ui.Image>{};

  bool _closed(int i) => Access.instance.gone.contains(_sources[i].id);

  /// The source Share would share: a picked one that has closed is not.
  int? get _picked => _source == null || _closed(_source!) ? null : _source;

  late int _focus = _deny;
  late int _term = risky(widget.question.permission) || !_terms.contains(AccessTerm.whileOpen) ? 0 : _terms.indexOf(AccessTerm.whileOpen);

  bool _armed = false, _sending = false, _failed = false;
  Timer? _arm;

  /// Keys pressed since the question was armed, and where the focus was.
  final _downs = <LogicalKeyboardKey, int>{};

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    // Counted from when it is on screen, not from when it was asked for.
    WidgetsBinding.instance.addPostFrameCallback((_) => _rearm());
    _loadPreviews();
  }

  /// One at a time. A preview that can't be read is left out, and nothing
  /// about it is written anywhere.
  Future<void> _loadPreviews() async {
    for (final (i, source) in _sources.indexed) {
      final path = source.preview;
      if (path == null) continue;
      if (!mounted) return;
      try {
        final file = File(path);
        if (await file.length() > _previewLimit) continue;
        final codec = await ui.instantiateImageCodec(await file.readAsBytes());
        final image = (await codec.getNextFrame()).image;
        codec.dispose();
        if (!mounted) {
          image.dispose();
          return;
        }
        setState(() => _previews[i] = image);
      } catch (_) {}
    }
  }

  void _rearm() {
    if (!mounted) return;
    _arm?.cancel();
    _arm = Timer(armDelay, () {
      if (mounted) setState(() => _armed = true);
    });
  }

  @override
  void dispose() {
    _arm?.cancel();
    HardwareKeyboard.instance.removeHandler(_key);
    for (final image in _previews.values) {
      image.dispose();
    }
    _previews.clear();
    super.dispose();
  }

  bool _key(KeyEvent e) {
    if (!_armed || _sending || e.synthesized) return true;
    final key = e.logicalKey;
    if (e is KeyDownEvent) {
      final back = key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowLeft;
      final forth = key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowRight;
      if (key == LogicalKeyboardKey.tab) {
        final by = HardwareKeyboard.instance.isShiftPressed ? -1 : 1;
        _picking ? _tab(by) : _move(by);
      } else if (back || forth) {
        _picking ? _arrow(key) : _move(back ? -1 : 1);
      } else {
        _downs[key] = _focus;
      }
    } else if (e is KeyUpEvent) {
      final at = _downs.remove(key);
      if (at == null) return true;
      if (key == LogicalKeyboardKey.escape) {
        _send(null);
      } else if (at == _focus) {
        final enter = key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
        // Enter doesn't allow.
        if (enter && at != _allow) _press(at);
        if (key == LogicalKeyboardKey.space) _press(at);
      }
    }
    return true;
  }

  void _move(int by) => _focusOn((_focus + by) % (_choices + 2));

  void _focusOn(int at) {
    setState(() {
      _focus = at;
      if (_picking && at < _choices) _at = at;
    });
    if (!_picking || at >= _choices) return;
    // Scrolled into view with its ring, which is outside it.
    final tile = _tiles[at].currentContext?.findRenderObject();
    tile?.showOnScreen(rect: tile.paintBounds.inflate(5));
  }

  // With many windows the grid is one stop for Tab; the arrows move in it.
  void _tab(int by) {
    final stops = [_focus < _choices ? _focus : (_source ?? _at), _deny, _allow];
    final now = _focus < _choices ? 0 : stops.indexOf(_focus);
    _focusOn(stops[(now + by) % 3]);
  }

  void _arrow(LogicalKeyboardKey key) {
    final up = key == LogicalKeyboardKey.arrowUp, down = key == LogicalKeyboardKey.arrowDown;
    final back = up || key == LogicalKeyboardKey.arrowLeft;
    if (_focus >= _choices) {
      if (up) {
        _focusOn(_source ?? _at);
      } else if (!down) {
        _focusOn(back ? _deny : _allow);
      }
      return;
    }
    final next = _focus + (back ? -1 : 1) * (up || down ? _columns : 1);
    if (next >= 0 && next < _choices) {
      _focusOn(next);
    } else if (down) {
      // The last row may be short; below it are the buttons.
      _focusOn(_focus ~/ _columns < (_choices - 1) ~/ _columns ? _choices - 1 : _deny);
    }
  }

  void _press(int at) {
    if (!_armed || _sending) return;
    if (at == _deny) {
      _send(null);
    } else if (at == _allow) {
      if (_picking ? _picked != null : _terms.isNotEmpty) _send(_picking ? AccessTerm.once : _terms[_term]);
    } else if (_picking) {
      if (_closed(at)) return;
      setState(() => _source = _at = _focus = at);
    } else {
      setState(() => _term = _focus = at);
    }
  }

  Future<void> _send(AccessTerm? allow) async {
    setState(() {
      _sending = true;
      _failed = false;
    });
    final access = Access.instance;
    final took = _picking && allow != null
        ? await access.choose(widget.question, _sources[_source!].id)
        : await access.answer(widget.question, allow);
    if (took || !mounted) return;
    // Refused (too soon, or the broker is in trouble): ask again from scratch.
    _downs.clear();
    setState(() {
      _sending = _armed = false;
      _failed = true;
    });
    _rearm();
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.question;
    final s = ShellState.instance;
    final style = StillWater.of(s.palette);
    final entry = entryFor(q.app, s.apps);
    final words = q.appWords;
    final host = _picking && q.app == hostSharer;
    final title = !_picking
        ? questionFor(q.permission, q.name)
        : host
            ? 'What do you want to share?'
            : 'What may ${q.name} see?';
    final why = !_picking
        ? whyFor(q.permission)
        : "${host ? "A program that isn't limited is asking. " : ''}It gets only what you pick, and nothing while the screen is locked.";
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: title,
      child: IgnorePointer(
        ignoring: !_armed || _sending,
        child: SizedBox(
          width: 560,
          child: CustomPaint(
            foregroundPainter: _Rim(style.dark),
            child: Container(
              decoration: _glass(style.dark),
              padding: const EdgeInsets.all(29),
              child: DefaultTextStyle(
                style: weighted(500, size: 15, color: style.ink, height: 1.45),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (!host) ...[
                  Row(children: [
                    AppTile(path: entry?.iconPath ?? '', name: q.name, size: 60),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(q.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 17, color: style.ink, height: 1.4)),
                        Text(cameFrom(q.app, entry, q.origin),
                            maxLines: 2, overflow: TextOverflow.ellipsis, style: _dim(style)),
                      ]),
                    ),
                  ]),
                  const SizedBox(height: 22),
                  ],
                  Text(title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: weighted(500, size: 29, color: style.ink, height: 1.2, letterSpacing: -0.58)),
                  const SizedBox(height: 8),
                  Text(why, style: weighted(500, size: 15, color: style.ink.withValues(alpha: 0.9), height: 1.45)),
                  if (words != null && words.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _AppWords(name: q.name, words: words, style: style),
                  ],
                  const SizedBox(height: 18),
                  if (_picking) ...[
                    _grid(context, style),
                    const SizedBox(height: 12),
                    Text('Only this once. It asks again next time.', style: _dim(style)),
                  ] else
                  for (final (i, t) in _terms.indexed) ...[
                    if (i > 0) const SizedBox(height: 9),
                    _Term(
                      words: termWords(t, q.permission),
                      chosen: i == _term,
                      focused: i == _focus,
                      style: style,
                      onTap: () => _press(i),
                    ),
                  ],
                  if (_failed) ...[
                    const SizedBox(height: 12),
                    Text("That didn't go through. Nothing was ${_picking ? 'shared' : 'allowed'}.", style: _dim(style)),
                  ],
                  const SizedBox(height: 20),
                  Row(children: [
                    Expanded(child: _Button(label: _picking ? "Don't share" : "Don't allow", focused: _focus == _deny, style: style, onTap: () => _press(_deny))),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _Button(
                          label: _picking ? 'Share' : 'Allow',
                          primary: true,
                          ready: _armed && (!_picking || _picked != null),
                          focused: _focus == _allow,
                          style: style,
                          onTap: () => _press(_allow)),
                    ),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The windows and screens, a few rows at a time.
  Widget _grid(BuildContext context, StillWater style) {
    final apps = ShellState.instance.apps;
    final most = (MediaQuery.sizeOf(context).height - 450).clamp(150.0, 430.0);
    return LayoutBuilder(builder: (context, box) {
      _columns = box.maxWidth >= 440 ? 3 : (box.maxWidth >= 280 ? 2 : 1);
      // Room for the focus ring, and for the scroll bar beside it.
      final width = (box.maxWidth - 17 - 10 * (_columns - 1)) / _columns;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: most),
        child: _Scroll(
          child: Wrap(spacing: 10, runSpacing: 10, children: [
            for (final (i, source) in _sources.indexed)
              SizedBox(
                key: _tiles[i],
                width: width,
                child: _Tile(
                  source: source,
                  app: source.window ? (entryFor(source.app, apps)?.name ?? source.app.split('.').last) : '',
                  preview: _closed(i) ? null : _previews[i],
                  closed: _closed(i),
                  chosen: i == _picked,
                  focused: i == _focus,
                  style: style,
                  onTap: () => _press(i),
                ),
              ),
          ]),
        ),
      );
    });
  }
}

/// A scroll with its bar always there when there is more than fits.
class _Scroll extends StatefulWidget {
  const _Scroll({required this.child});
  final Widget child;

  @override
  State<_Scroll> createState() => _ScrollState();
}

class _ScrollState extends State<_Scroll> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: Scrollbar(
          controller: _controller,
          thumbVisibility: true,
          child: SingleChildScrollView(controller: _controller, padding: const EdgeInsets.fromLTRB(5, 5, 12, 5), child: widget.child),
        ),
      );
}

/// One thing that could be shared. Its title is its own program's words: one
/// line, and what it really is said underneath.
class _Tile extends StatelessWidget {
  const _Tile(
      {required this.source,
      required this.app,
      required this.preview,
      required this.closed,
      required this.chosen,
      required this.focused,
      required this.style,
      required this.onTap});
  final AccessSource source;
  final String app;
  final ui.Image? preview;
  final bool closed, chosen, focused;
  final StillWater style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final name = closed
        ? 'Closed'
        : !source.window
            ? 'Whole screen'
            : (source.title.isEmpty ? 'Untitled' : source.title);
    final kind = !source.window ? 'Screen ${source.title}' : (app.isEmpty ? 'Window' : '$app window');
    return Semantics(
      button: true,
      selected: chosen,
      focused: focused,
      enabled: !closed,
      label: '$name. $kind',
      excludeSemantics: true,
      onTap: closed ? null : onTap,
      child: GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: closed ? MouseCursor.defer : SystemMouseCursors.click,
          child: _Ring(
            on: focused,
            radius: 16,
            color: style.accent,
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: _fill(style, chosen),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: chosen ? style.accent : Colors.transparent, width: 1.5),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Container(
                  height: 72,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(color: _fill(style, true), borderRadius: BorderRadius.circular(10)),
                  child: preview != null
                      ? RawImage(image: preview, fit: BoxFit.contain, filterQuality: FilterQuality.medium)
                      : Icon(closed ? Icons.close_rounded : (source.window ? Icons.web_asset_rounded : Icons.monitor_rounded), size: 28, color: style.dim),
                ),
                const SizedBox(height: 8),
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textDirection: TextDirection.ltr,
                    style: weighted(650, size: 13.5, color: style.ink, height: 1.35)),
                Text(kind, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 12, color: style.dim, height: 1.35)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

TextStyle _dim(StillWater style) => weighted(500, size: 13.5, color: style.dim, height: 1.4);

/// A tile or field on the card: white on dark glass, ink on light.
Color _fill(StillWater style, [bool strong = false]) => style.dark
    ? Colors.white.withValues(alpha: strong ? 0.19 : 0.09)
    : style.ink.withValues(alpha: strong ? 0.11 : 0.06);

/// The design's glass, painted here and so nearly solid: the compositor
/// draws no pane behind this surface.
BoxDecoration _glass(bool dark) => BoxDecoration(
      borderRadius: BorderRadius.circular(28),
      gradient: LinearGradient(
        begin: const Alignment(-0.3, -1),
        end: const Alignment(0.3, 1),
        stops: const [0, 0.38],
        colors: dark ? const [Color(0xFF373B52), Color(0xFF1D2139)] : const [Color(0xFFFFFFFF), Color(0xFFEFF2F7)],
      ),
      boxShadow: const [BoxShadow(color: Color(0x990A0E22), blurRadius: 50, offset: Offset(0, 18), spreadRadius: -12)],
    );

/// The pane's rim, brighter along the top.
class _Rim extends CustomPainter {
  _Rim(this.dark);
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(0.5), const Radius.circular(27.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0, 0.25],
          colors: [Color(dark ? 0x8CFFFFFF : 0xFFFFFFFF), Color(dark ? 0x3DFFFFFF : 0xCCFFFFFF)],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Rim old) => old.dark != dark;
}

/// The keyboard's ring, round whatever has the focus.
class _Ring extends StatelessWidget {
  const _Ring({required this.on, required this.radius, required this.color, required this.child});
  final bool on;
  final double radius;
  final Color color;
  final Widget child;

  // Drawn outside the thing, so focus moves nothing.
  @override
  Widget build(BuildContext context) => Stack(clipBehavior: Clip.none, fit: StackFit.passthrough, children: [
        child,
        if (on)
          Positioned(
            left: -4,
            top: -4,
            right: -4,
            bottom: -4,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(radius + 4), border: Border.all(color: color, width: 2)),
              ),
            ),
          ),
      ]);
}

/// What the app said, never dressed as the desktop's own words.
class _AppWords extends StatelessWidget {
  const _AppWords({required this.name, required this.words, required this.style});
  final String name, words;
  final StillWater style;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 3, decoration: BoxDecoration(color: style.ink.withValues(alpha: 0.3), borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 10),
          Expanded(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('$name says', maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 11.5, color: style.dim, height: 1.4)),
              Text('“$words”',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.ltr,
                  style: _dim(style).copyWith(fontStyle: FontStyle.italic)),
            ]),
          ),
        ]),
      );
}

class _Term extends StatelessWidget {
  const _Term({required this.words, required this.chosen, required this.focused, required this.style, required this.onTap});
  final (String, String) words;
  final bool chosen, focused;
  final StillWater style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: chosen,
        focused: focused,
        label: '${words.$1}. ${words.$2}',
        excludeSemantics: true,
        onTap: onTap,
        child: GestureDetector(
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: _Ring(
              on: focused,
              radius: 16,
              color: style.accent,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: _fill(style, chosen),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: chosen ? style.accent : Colors.transparent, width: 1.5),
                ),
                child: Row(children: [
                  Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: chosen ? style.accent : style.ink.withValues(alpha: 0.5), width: chosen ? 6 : 2),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(child: Text(words.$1, style: weighted(650, size: 15, color: style.ink, height: 1.35))),
                  Text(words.$2, style: _dim(style)),
                ]),
              ),
            ),
          ),
        ),
      );
}

class _Button extends StatelessWidget {
  const _Button({required this.label, required this.focused, required this.style, required this.onTap, this.primary = false, this.ready = true});
  final String label;
  final bool focused, primary, ready;
  final StillWater style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        enabled: ready,
        focused: focused,
        label: label,
        excludeSemantics: true,
        onTap: ready ? onTap : null,
        child: GestureDetector(
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: _Ring(
              on: focused,
              radius: 15,
              color: style.dark || !primary ? style.accent : style.ink,
              child: Container(
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: primary ? style.accent.withValues(alpha: ready ? 1 : 0.45) : _fill(style, true),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Text(label, style: weighted(650, size: 15, color: primary ? style.onAccent : style.ink)),
              ),
            ),
          ),
        ),
      );
}
