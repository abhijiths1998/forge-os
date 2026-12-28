// The Arcade window: a grid of covers on the left, the chosen game on the
// right. Arrows move, Enter plays, Esc quits; a gamepad does the same.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'gamepad.dart';
import 'games.dart';
import 'install.dart' as arch;
import 'scores.dart';
import 'title_strip.dart';

/// Where the selection goes for an arrow key in a grid of [columns].
/// Down from a short last row lands on its last card rather than nowhere.
int moveSelection(int index, int count, int columns, LogicalKeyboardKey key) {
  if (count == 0) return 0;
  final cols = columns < 1 ? 1 : columns;
  final next = switch (key) {
    LogicalKeyboardKey.arrowLeft => index - 1,
    LogicalKeyboardKey.arrowRight => index + 1,
    LogicalKeyboardKey.arrowUp => index - cols,
    LogicalKeyboardKey.arrowDown => index + cols,
    _ => index,
  };
  if (key == LogicalKeyboardKey.arrowDown && next >= count) {
    return index ~/ cols < (count - 1) ~/ cols ? count - 1 : index;
  }
  if (next < 0 || next >= count) return index;
  return next;
}

class ArcadeHome extends StatefulWidget {
  const ArcadeHome({
    super.key,
    required this.games,
    required this.palette,
    this.launch = launchGame,
    this.onQuit,
    this.loadScoresFor = loadScores,
    this.pad,
    this.padInfo,
    this.isInstalled = arch.gameInstalled,
    this.installPlan = arch.installPlan,
    this.install = arch.installPackage,
  });

  final List<Game> games;
  final ForgePalette palette;
  final Future<void> Function(Game) launch;
  final VoidCallback? onQuit;
  final Future<List<ScoreEntry>> Function(Game) loadScoresFor;

  /// Gamepad actions, if there is a pad.
  final Stream<PadAction>? pad;

  /// The pad that is plugged in now, for the button hints.
  final ValueListenable<PadInfo?>? padInfo;

  final bool Function(Game) isInstalled;
  final Future<List<String>> Function(String) installPlan;
  final Future<String?> Function(String) install;


  @override
  State<ArcadeHome> createState() => _ArcadeHomeState();
}

class _ArcadeHomeState extends State<ArcadeHome> with WidgetsBindingObserver {
  static const _cardWidth = 230.0;

  int _selected = 0;
  int _columns = 3;
  bool _active = true;
  String? _launching;
  String? _error;
  late Future<List<ScoreEntry>> _scores;
  StreamSubscription<PadAction>? _padSub;
  final _cardKeys = <int, GlobalKey>{};
  final _detailScroll = ScrollController();

  /// The open "install this?" question, and which of its buttons is chosen.
  List<String>? _asking;
  bool _yes = false;
  bool _installing = false;


  Game? get _game => widget.games.isEmpty ? null : widget.games[_selected];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scores = _loadScores();
    _padSub = widget.pad?.listen(_onPad);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _padSub?.cancel();
    _detailScroll.dispose();

    super.dispose();
  }

  // While a game has focus the pad belongs to it, not to the Arcade.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
  }

  Future<List<ScoreEntry>> _loadScores() {
    final g = _game;
    return g == null ? Future.value(const []) : widget.loadScoresFor(g);
  }

  void _select(int i) {
    if (i == _selected) return;
    setState(() {
      _selected = i;
      _error = null;
      _scores = _loadScores();
    });
    if (_detailScroll.hasClients) _detailScroll.jumpTo(0);
    final ctx = _cardKeys[i]?.currentContext;
    if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 150));
  }

  void _quit() => (widget.onQuit ?? () => exit(0))();

  Future<void> _play() async {
    final g = _game;
    if (g == null || _launching != null || _installing) return;
    if (g.package != null && !widget.isInstalled(g)) return _ask(g);

    setState(() {
      _launching = g.id;
      _error = null;
    });
    try {
      await widget.launch(g);
      // The game opens its own window; leave the message up while it does.
      await Future<void>.delayed(const Duration(seconds: 3));
    } on Exception catch (e) {
      if (mounted) setState(() => _error = 'Couldn\'t start ${g.name}: $e');
    }
    if (mounted) setState(() => _launching = null);
  }

  // Nothing is installed without the list being shown and a yes; then the
  // system's own password prompt follows.
  Future<void> _ask(Game g) async {
    final plan = await widget.installPlan(g.package!);
    if (!mounted) return;
    setState(() {
      _error = plan.isEmpty ? "Couldn't look up ${g.package}. Is the package list up to date?" : null;
      _asking = plan.isEmpty ? null : plan;
      _yes = false;
    });
  }

  Future<void> _answer(bool yes) async {
    final g = _game!;
    setState(() {
      _asking = null;
      _installing = yes;
    });
    if (!yes) return;
    final error = await widget.install(g.package!);
    if (!mounted) return;
    setState(() {
      _installing = false;
      _error = error;
    });
  }

  void _onPad(PadAction a) {
    if (!_active) return;
    if (_asking != null) {
      switch (a) {
        case PadAction.left || PadAction.right:
          setState(() => _yes = !_yes);
        case PadAction.select:
          _answer(_yes);
        case PadAction.back:
          _answer(false);
        default:
          break;
      }
      return;
    }

    switch (a) {
      case PadAction.select:
        _play();
      case PadAction.back:
        _quit();
      case PadAction.left:
        _select(moveSelection(_selected, widget.games.length, _columns, LogicalKeyboardKey.arrowLeft));
      case PadAction.right:
        _select(moveSelection(_selected, widget.games.length, _columns, LogicalKeyboardKey.arrowRight));
      case PadAction.up:
        _select(moveSelection(_selected, widget.games.length, _columns, LogicalKeyboardKey.arrowUp));
      case PadAction.down:
        _select(moveSelection(_selected, widget.games.length, _columns, LogicalKeyboardKey.arrowDown));
      case PadAction.scrollUp:
        _scrollDetails(-160);
      case PadAction.scrollDown:
        _scrollDetails(160);
    }
  }

  void _scrollDetails(double by) {
    if (!_detailScroll.hasClients) return;
    _detailScroll.animateTo(
      (_detailScroll.offset + by).clamp(0.0, _detailScroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (_asking != null) {
      if (k == LogicalKeyboardKey.escape) {
        _answer(false);
      } else if (k == LogicalKeyboardKey.enter ||
          k == LogicalKeyboardKey.numpadEnter ||
          k == LogicalKeyboardKey.space) {
        _answer(_yes);
      } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
        setState(() => _yes = !_yes);
      }
      return KeyEventResult.handled;
    }

    if (k == LogicalKeyboardKey.escape) {
      _quit();
    } else if (k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.space) {
      _play();
    } else if (const [
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
    ].contains(k)) {
      _select(moveSelection(_selected, widget.games.length, _columns, k));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: p.window,
        body: Column(
          children: [
            TitleStrip(palette: p, onClose: widget.onQuit),
            Expanded(
              child: widget.games.isEmpty
                  ? _empty(p)
                  : _asking != null
                  ? _question(p, _game!)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _grid(p)),
                          const SizedBox(width: 20),
                          SizedBox(width: 360, child: _details(p, _game!)),
                        ],
                      ),
                    ),
            ),
            if (widget.padInfo != null) _padHints(p),
          ],
        ),
      ),
    );
  }

  Widget _padHints(ForgePalette p) => ValueListenableBuilder<PadInfo?>(
        valueListenable: widget.padInfo!,
        builder: (context, pad, _) => pad == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  _asking != null
                      ? '${pad.selectLabel}: choose    ${pad.backLabel}: cancel'
                      : '${pad.selectLabel}: play    ${pad.backLabel}: quit    Right stick: scroll',
                  style: TextStyle(fontSize: 12, color: p.dimText),
                ),
              ),
      );

  Widget _question(ForgePalette p, Game g) => Center(
        child: SizedBox(
          width: 460,
          child: GlassCard(
            palette: p,
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Install ${g.name}?',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: p.text)),
                const SizedBox(height: 8),
                Text('These packages will be installed from Arch Linux. The system will ask for your password.',
                    style: TextStyle(fontSize: 13, height: 1.4, color: p.text)),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final line in _asking!)
                        Text(line, style: TextStyle(fontSize: 12.5, color: p.dimText)),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(children: [
                  Expanded(child: _choice(p, 'Cancel', !_yes, () => _answer(false))),
                  const SizedBox(width: 10),
                  Expanded(child: _choice(p, 'Install', _yes, () => _answer(true))),
                ]),
              ],
            ),
          ),
        ),
      );

  Widget _choice(ForgePalette p, String label, bool chosen, VoidCallback onTap) => Material(
        color: chosen ? p.accent : p.hover,
        borderRadius: BorderRadius.circular(24),
        child: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: onTap,
          child: SizedBox(
            height: 46,
            child: Center(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w800, color: chosen ? p.onAccent : p.text)),
            ),
          ),
        ),
      );

  Widget _empty(ForgePalette p) => Center(
        child: Text('No games installed. Is forge-games installed?',
            style: TextStyle(color: p.dimText, fontSize: 15)),
      );

  Widget _grid(ForgePalette p) {
    return LayoutBuilder(builder: (context, box) {
      _columns = (box.maxWidth / _cardWidth).floor().clamp(1, 6);
      return GridView.builder(
        padding: const EdgeInsets.only(right: 4),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: _columns,
          mainAxisSpacing: 14,
          crossAxisSpacing: 14,
          childAspectRatio: 1.42,
        ),
        itemCount: widget.games.length,
        itemBuilder: (context, i) => _card(p, i),
      );
    });
  }

  Widget _card(ForgePalette p, int i) {
    final g = widget.games[i];
    return GlassCard(
      key: _cardKeys.putIfAbsent(i, GlobalKey.new),
      palette: p,
      selected: i == _selected,
      padding: const EdgeInsets.all(8),
      onTap: () => _select(i),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(fit: StackFit.expand, children: [
              Cover(game: g, palette: p, radius: 8),
              if (g.padTested) const Positioned(right: 6, bottom: 6, child: PadMark()),
            ]),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 2),
            child: Text(g.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: p.text)),
          ),
        ],
      ),
    );
  }

  Widget _details(ForgePalette p, Game g) {
    return GlassCard(
      palette: p,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              controller: _detailScroll,
              padding: EdgeInsets.zero,

              children: [
                AspectRatio(aspectRatio: 1.6, child: Cover(game: g, palette: p, radius: 10)),
                const SizedBox(height: 14),
                Row(children: [
                  GameIcon(id: g.id),
                  Expanded(
                    child: Text(g.name,
                        style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: p.text)),
                  ),
                  if (g.needsGpu) GpuBadge(palette: p),
                ]),
                if (g.padTested) ...[
                  const SizedBox(height: 8),
                  Row(children: [
                    Icon(Icons.sports_esports, size: 16, color: p.accent),
                    const SizedBox(width: 6),
                    Text('Works with a controller', style: TextStyle(fontSize: 12, color: p.text)),
                  ]),
                ],

                const SizedBox(height: 8),
                Text(g.description,
                    style: TextStyle(fontSize: 13, height: 1.4, color: p.text.withValues(alpha: 0.8))),
                SectionLabel('Controls', palette: p),
                ControlsTable(controls: g.controls, palette: p),
                if (g.highScoreFile != null) ...[
                  SectionLabel(g.lowerIsBetter ? 'Best round' : 'High scores', palette: p),
                  _scoresView(p, g),
                ],
              ],
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_error!, style: TextStyle(fontSize: 12, color: p.negative)),
            ),
          PlayButton(
            palette: p,
            label: _installing
                ? 'Installing...'
                : g.package != null && !widget.isInstalled(g)
                    ? (g.sizeMb == null ? 'Install' : 'Install (${g.sizeMb} MB)')
                    : _launching == g.id
                        ? 'Starting...'
                        : 'Play',
            onTap: _launching == null && !_installing ? _play : null,
          ),
        ],
      ),
    );
  }

  Widget _scoresView(ForgePalette p, Game g) {
    return FutureBuilder<List<ScoreEntry>>(
      future: _scores,
      builder: (context, snap) {
        final list = snap.data ?? const [];
        if (list.isEmpty) {
          return Text(snap.connectionState == ConnectionState.done ? 'Nothing yet.' : '',
              style: TextStyle(fontSize: 12.5, color: p.dimText));
        }
        final shown = list.take(5).toList();
        return Column(
          children: [
            for (var i = 0; i < shown.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(children: [
                  SizedBox(
                    width: 22,
                    child: Text('${i + 1}.', style: TextStyle(fontSize: 12.5, color: p.dimText)),
                  ),
                  Expanded(
                    child: Text(shown[i].name ?? (g.lowerIsBetter ? 'Strokes' : 'Best'),
                        style: TextStyle(fontSize: 12.5, color: p.text)),
                  ),
                  Text('${shown[i].score}',
                      style: TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w700, color: p.text)),
                ]),
              ),
          ],
        );
      },
    );
  }
}

/// The game's installed icon (forge-games), beside its name.
class GameIcon extends StatelessWidget {
  const GameIcon({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context) {
    final env = Platform.environment;
    final dirs = [
      env['XDG_DATA_HOME'] ?? '${env['HOME']}/.local/share',
      ...(env['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share').split(':'),
    ];
    for (final d in dirs) {
      final file = File('$d/icons/hicolor/128x128/apps/$id.png');
      if (file.existsSync()) {
        return Padding(
          padding: const EdgeInsets.only(right: 10),
          child: Image.file(file, width: 36, height: 36, filterQuality: FilterQuality.medium),
        );
      }
    }
    return const SizedBox.shrink();
  }
}

/// A game's cover, or a plain panel with its name while the file is missing.
class Cover extends StatelessWidget {
  const Cover({super.key, required this.game, required this.palette, this.radius = 8});

  final Game game;
  final ForgePalette palette;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.file(
        File(game.cover),
        fit: BoxFit.cover,
        width: double.infinity,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => ColoredBox(
          color: palette.hover,
          child: Center(
            child: Text(game.name,
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.dimText, fontWeight: FontWeight.w700)),
          ),
        ),
      ),
    );
  }
}

/// On the card of a game that was played through with a controller.
class PadMark extends StatelessWidget {
  const PadMark({super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
        child: const Icon(Icons.sports_esports, size: 15, color: Colors.white),
      );
}

class GpuBadge extends StatelessWidget {
  const GpuBadge({super.key, required this.palette});
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Needs a GPU with OpenGL 3.3',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: palette.accent.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text('Needs a GPU',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: palette.text)),
      ),
    );
  }
}

class ControlsTable extends StatelessWidget {
  const ControlsTable({super.key, required this.controls, required this.palette});

  final List<(String, String)> controls;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) {
    return Table(
      columnWidths: const {0: FlexColumnWidth(5), 1: FlexColumnWidth(6)},
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      children: [
        for (final (keys, action) in controls)
          TableRow(children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 6, right: 10),
              child: Text(keys,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: palette.text)),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(action, style: TextStyle(fontSize: 12, color: palette.text.withValues(alpha: 0.8))),
            ),
          ]),
      ],
    );
  }
}

class PlayButton extends StatelessWidget {
  const PlayButton({super.key, required this.palette, required this.label, this.onTap});

  final ForgePalette palette;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.6 : 1,
      child: Material(
        color: palette.accent,
        borderRadius: BorderRadius.circular(28),
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: onTap,
          child: SizedBox(
            height: 56,
            child: Center(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: palette.onAccent)),
            ),
          ),
        ),
      ),
    );
  }
}
