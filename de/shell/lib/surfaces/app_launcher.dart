// The app launcher (Super): every app on the whole screen, by kind; typing
// filters (docs/design/start/Apps.dc.html). Arrows move the highlight, Enter
// opens, Tab steps through the kinds, the Menu key pins.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/catalog.dart';
import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import '../widgets/glide.dart';
import '../widgets/pin_menu.dart';

const launcherColumns = 7;

/// The design's numbers (1920x1080), drawn smaller on a smaller screen.
class AppGridLayout {
  AppGridLayout(Size screen)
      : scale = math.min(screen.width / 1920, screen.height / 1080).clamp(0.8, 1.0),
        width = screen.width {
    columns = ((width - 32) / cellWidth).floor().clamp(1, launcherColumns);
  }

  final double scale, width;
  late final int columns;
  double get cellWidth => (186 * scale).roundToDouble();
  double get cellHeight => (178 * scale).roundToDouble();
  double get icon => (84 * scale).roundToDouble();
  double get searchTop => (84 * scale).roundToDouble();
  // The box and the row of kinds keep their height, so the gaps are scaled.
  double get kindsTop => searchTop + 60 + (24 * scale).roundToDouble();
  double get gridTop => kindsTop + 44 + (40 * scale).roundToDouble();
  double get left => ((width - columns * cellWidth) / 2).floorToDouble();
}

class AppLauncher extends StatefulWidget {
  const AppLauncher({super.key});

  @override
  State<AppLauncher> createState() => _AppLauncherState();
}

class _AppLauncherState extends State<AppLauncher> {
  final _query = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  String _group = appGroups.first;
  int? _index;
  PinMenu? _menu;
  bool _open = false, _tookEscape = false;

  (String, String, List<DesktopApp>)? _foundFor;
  List<DesktopApp> _found = const [];

  ShellState get _s => ShellState.instance;

  List<DesktopApp> get _list {
    final key = (_query.text, _group, _s.apps);
    if (key != _foundFor) {
      _foundFor = key;
      _found = filterApps(_s.apps, _group, _query.text);
    }
    return _found;
  }

  /// The highlighted one: what was pointed at, else the first match while
  /// something is typed.
  int? get _chosen {
    final count = _list.length;
    if (count == 0) return null;
    if (_index != null) return math.min(_index!, count - 1);
    return _query.text.trim().isEmpty ? null : 0;
  }

  void _opened() {
    _query.clear();
    _group = appGroups.first;
    _index = null;
    _menu = null;
    _tookEscape = false;
    _s.holdEscape = _holdEscape;
    // What was installed since the last time.
    _s.refreshApps().catchError((Object e) => debugPrint('apps: $e'));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final open = PaneScope.maybeOf(context)?.open ?? true;
    if (open && !_open) _opened();
    _open = open;
  }

  @override
  void dispose() {
    if (_s.holdEscape == _holdEscape) _s.holdEscape = null;
    _query.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _back() {
    if (!mounted || _menu == null) return false;
    setState(() => _menu = null);
    return true;
  }

  bool _holdEscape() => _tookEscape = _open && _back();

  void _point(int? index) {
    if (index == null && _menu != null) return;
    if (index != _index) setState(() => _index = index);
  }

  void _pick(String group) {
    setState(() {
      _group = group;
      _index = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _launch(int? index) {
    final list = _list;
    if (index != null && index < list.length) _s.launch(list[index]);
  }

  void _move(int by) {
    final count = _list.length;
    if (count == 0) return;
    final from = _chosen;
    setState(() => _index = from == null ? 0 : (from + by).clamp(0, count - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  void _reveal() {
    if (!mounted || !_scroll.hasClients || _index == null) return;
    final l = AppGridLayout(MediaQuery.sizeOf(context));
    final at = _scroll.position, top = (_index! ~/ l.columns) * l.cellHeight;
    final to = top < at.pixels ? top : math.max(at.pixels, top + l.cellHeight - at.viewportDimension);
    if (to != at.pixels) _scroll.jumpTo(to);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      final took = _tookEscape || _back();
      _tookEscape = false;
      return took ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    final menu = _menu;
    if (menu != null) {
      setState(() {
        if (menu.key(key)) _menu = null;
      });
      return KeyEventResult.handled;
    }
    final l = AppGridLayout(MediaQuery.sizeOf(context));
    if (asksForMenu(e)) {
      final i = _chosen;
      if (i != null) {
        final scrolled = _scroll.hasClients ? _scroll.offset : 0.0;
        setState(() => _menu = PinMenu(_list[i], Offset(l.left + i % l.columns * l.cellWidth + 30, l.gridTop + (i ~/ l.columns) * l.cellHeight - scrolled + l.icon)));
      }
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _move(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _move(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(-l.columns);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _move(l.columns);
    } else if (key == LogicalKeyboardKey.tab) {
      final by = HardwareKeyboard.instance.isShiftPressed ? -1 : 1;
      _pick(appGroups[(appGroups.indexOf(_group) + by) % appGroups.length]);
    } else if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _launch(_chosen);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = _s.palette;
    final style = StillWater.of(p);
    final screen = MediaQuery.sizeOf(context);
    final l = AppGridLayout(screen);
    final glide = glideDuration(context, p);
    final list = _list;
    final chosen = _chosen;
    final text = weighted(500, size: 16, color: style.ink, height: 1.4);
    final input = weighted(500, size: 19, color: style.ink, height: 1.35);
    final rows = (list.length / l.columns).ceil();

    final search = GlassSurface(
      id: PaneId.appsSearch,
      radius: 30,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _focus.requestFocus,
        child: SizedBox(
          height: 60,
          child: Row(children: [
            const SizedBox(width: 24),
            LineIcon('search', size: 22, color: style.ink, stroke: 1.8),
            const SizedBox(width: 16),
            Expanded(
              child: TextField(
                controller: _query,
                focusNode: _focus,
                autofocus: true,
                onChanged: (_) {
                  setState(() => _index = null);
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                },
                onEditingComplete: () {},
                style: input,
                cursorColor: style.accent,
                decoration: bareField.copyWith(hintText: 'Type to find an app', hintStyle: input.copyWith(color: style.dim)),
              ),
            ),
            const SizedBox(width: 24),
          ]),
        ),
      ),
    );

    final kinds = Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      for (final g in appGroups)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Semantics(
            button: true,
            selected: g == _group,
            child: Press(
              key: ValueKey('kind-$g'),
              onTap: () => _pick(g),
              fill: g == _group ? style.selected : style.selected.withValues(alpha: 0),
              hover: style.selected,
              radius: 22,
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Center(widthFactor: 1, child: Text(g, style: weighted(600, size: 16, color: style.ink))),
            ),
          ),
        ),
    ]);

    final grid = SingleChildScrollView(
      controller: _scroll,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _s.closePopup,
        child: SizedBox(
          width: l.columns * l.cellWidth,
          height: rows * l.cellHeight,
          child: MouseRegion(
            onExit: (_) => _point(null),
            child: Stack(children: [
              Glide(
                key: const ValueKey('apps-highlight'),
                rect: chosen == null ? null : Rect.fromLTWH(chosen % l.columns * l.cellWidth, (chosen ~/ l.columns) * l.cellHeight, l.cellWidth, l.cellHeight),
                duration: glide,
                color: style.selected,
                radius: 26,
              ),
              for (final (i, a) in list.indexed)
                Positioned(
                  key: ValueKey('app-${a.id}'),
                  left: i % l.columns * l.cellWidth,
                  top: (i ~/ l.columns) * l.cellHeight,
                  width: l.cellWidth,
                  height: l.cellHeight,
                  child: GlideEntry(
                    label: '${a.name}, ${kindOf(a).$1}',
                    selected: chosen == i,
                    onPoint: () => _point(i),
                    onTap: () => _launch(i),
                    onMenu: (at) => setState(() => _menu = PinMenu(a, at)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        AppTile(path: a.iconPath, name: a.name, size: l.icon),
                        const SizedBox(height: 12),
                        Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(600, size: 16, color: style.ink, height: 1.4)),
                        Text(kindOf(a).$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 14, color: style.dim, height: 1.4)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );

    // The whole screen is one pane of hearth-comp's glass: the blurred, veiled
    // desktop. Everything is inside it, so none shows before the glass does.
    return GlassSurface(
      id: PaneId.apps,
      radius: 0,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _menu == null ? _s.closePopup : () => setState(() => _menu = null),
        child: Material(
          type: MaterialType.transparency,
          textStyle: text,
          child: Focus(
            onKeyEvent: _key,
            child: SizedBox.fromSize(
              size: screen,
              child: Stack(children: [
                Positioned(top: l.searchTop, left: (screen.width - math.min(560, screen.width - 32)) / 2, width: math.min(560, screen.width - 32), child: search),
                Positioned(top: l.kindsTop, left: 0, right: 0, child: FittedBox(fit: BoxFit.scaleDown, child: kinds)),
                if (list.isEmpty)
                  Positioned(
                    top: l.gridTop + 48,
                    left: 16,
                    right: 16,
                    child: Text('No app with that name. Bloomery can look for it in the store.', textAlign: TextAlign.center, style: text.copyWith(fontSize: 18)),
                  )
                else
                  Positioned(top: l.gridTop, left: l.left, width: l.columns * l.cellWidth, bottom: 16, child: Align(alignment: Alignment.topCenter, child: grid)),
                if (_menu case final menu?)
                  Positioned.fill(
                    child: PinMenuView(menu: menu, bounds: screen, onSelect: (i) => setState(() => menu.selected = i), onClose: () => setState(() => _menu = null)),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
