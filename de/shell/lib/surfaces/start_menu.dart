// The start menu, under the panel's logo: pinned apps, recent files, places,
// Settings and Updates, and lock, sleep, restart, shut down
// (docs/design/start/Desk.dc.html). Arrows and Tab move the highlight, Enter
// runs it, the Menu key pins; Restart and Shut down ask once, in place.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/catalog.dart';
import '../services/panes.dart';
import '../services/places.dart';
import '../services/recent.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import '../widgets/glide.dart';
import '../widgets/pin_menu.dart';
import 'overlay.dart' show overlaySide, overlayTop;

const startMenuWidth = 800.0;
const _pad = 22.0, _placesWidth = 196.0, _gap = 22.0;
const _columns = 5, _pinHeight = 112.0, _rowHeight = 50.0;

enum StartZone { allApps, pins, recent, places, power }

const _places = [('house', 'Home'), ('file-text', 'Documents'), ('download', 'Downloads'), ('image', 'Pictures'), ('sliders-horizontal', 'Settings'), ('refresh-cw', 'Updates')];
const _power = [(PowerAction.lock, 'Lock'), (PowerAction.suspend, 'Sleep'), (PowerAction.reboot, 'Restart'), (PowerAction.shutdown, 'Shut down')];

/// The app that opens a kind of file, for its picture in the recent list.
const _openers = {
  'ods': 'lattice', 'xlsx': 'lattice', 'csv': 'lattice',
  'odt': 'typecast', 'docx': 'typecast', 'doc': 'typecast',
  'odp': 'showpiece', 'pptx': 'showpiece',
  'md': 'etch', 'txt': 'etch',
};

class StartMenu extends StatefulWidget {
  const StartMenu({super.key});

  /// Replaced by tests.
  @visibleForTesting
  static Future<List<RecentFile>> Function() recentFiles = loadRecent;

  @override
  State<StartMenu> createState() => _StartMenuState();
}

class _StartMenuState extends State<StartMenu> {
  final _focus = FocusNode(debugLabel: 'start menu');
  final _pinScroll = ScrollController();
  final _panel = GlobalKey();

  StartZone? _zone;
  int _index = 0;

  /// The power button that has been asked once.
  PowerAction? _asked;
  PinMenu? _menu;
  bool _open = false, _tookEscape = false;

  /// What was found last time shows at once.
  static List<RecentFile> _lastRecent = const [];
  List<RecentFile> _recent = _lastRecent;
  String _name = '';

  ShellState get _s => ShellState.instance;

  @override
  void initState() {
    super.initState();
    _name = userName();
  }

  /// Each time it opens (a dismissed panel stays a moment and can turn back).
  void _opened() {
    _zone = null;
    _asked = null;
    _menu = null;
    _tookEscape = false;
    _s.holdEscape = _holdEscape;
    StartMenu.recentFiles().then((r) {
      _lastRecent = r;
      if (mounted) setState(() => _recent = r);
    });
    _s.refreshApps().catchError((Object e) => debugPrint('apps: $e'));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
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
    _focus.dispose();
    _pinScroll.dispose();
    super.dispose();
  }

  /// Takes back the last step: the pin menu, or the question. False when
  /// there is none, and Escape closes the start menu.
  bool _back() {
    if (!mounted || (_menu == null && _asked == null)) return false;
    setState(() {
      if (_menu != null) {
        _menu = null;
      } else {
        _asked = null;
      }
    });
    return true;
  }

  bool _holdEscape() => _tookEscape = _open && _back();

  // ---- what is chosen ----

  List<DesktopApp> get _pins => _s.startApps();
  List<RecentFile> get _files => _recent.take(3).toList();

  int _count(StartZone z) => switch (z) {
        StartZone.allApps => 1,
        StartZone.pins => _pins.length,
        StartZone.recent => _files.length,
        StartZone.places => _places.length,
        StartZone.power => _power.length,
      };

  void _select(StartZone? zone, [int index = 0]) {
    // Under an open menu the pointer's leaving says nothing.
    if (zone == null && _menu != null) return;
    if (zone == _zone && index == _index) return;
    setState(() {
      _zone = zone;
      _index = index;
      if (zone != StartZone.power || _power[index].$1 != _asked) _asked = null;
    });
    if (zone == StartZone.pins) WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  void _reveal() {
    if (!mounted || !_pinScroll.hasClients) return;
    final at = _pinScroll.position, top = (_index ~/ _columns) * _pinHeight;
    final to = top < at.pixels ? top : math.max(at.pixels, top + _pinHeight - at.viewportDimension);
    if (to != at.pixels) _pinScroll.jumpTo(to);
  }

  /// Every entry in reading order, for Tab.
  void _step(int by) {
    final all = [for (final z in StartZone.values) for (var i = 0; i < _count(z); i++) (z, i)];
    final at = _zone == null ? (by > 0 ? -1 : 0) : all.indexOf((_zone!, _index));
    final next = all[(at + by) % all.length];
    _select(next.$1, next.$2);
  }

  /// An arrow, following what is on screen: the places are on the right.
  void _move(int dx, int dy) {
    final zone = _zone, i = _index, pins = _pins.length, files = _files.length;
    if (zone == null) return _select(pins > 0 ? StartZone.pins : StartZone.allApps);
    void lastPins([int column = 0]) {
      if (pins == 0) return _select(StartZone.allApps);
      _select(StartZone.pins, math.min((pins - 1) ~/ _columns * _columns + column, pins - 1));
    }

    void under() => files > 0 ? _select(StartZone.recent) : _select(StartZone.power);
    void places(int at) => _select(StartZone.places, at.clamp(0, _places.length - 1));
    switch (zone) {
      case StartZone.allApps:
        if (dy > 0) pins > 0 ? _select(StartZone.pins) : under();
        if (dx > 0) places(0);
      case StartZone.pins:
        final row = i ~/ _columns, column = i % _columns;
        if (dx > 0) column < _columns - 1 && i + 1 < pins ? _select(zone, i + 1) : places(row * 2);
        if (dx < 0 && column > 0) _select(zone, i - 1);
        if (dy < 0) row > 0 ? _select(zone, i - _columns) : _select(StartZone.allApps);
        if (dy > 0) row < (pins - 1) ~/ _columns ? _select(zone, math.min(i + _columns, pins - 1)) : under();
      case StartZone.recent:
        if (dy < 0) i > 0 ? _select(zone, i - 1) : lastPins();
        if (dy > 0) i + 1 < files ? _select(zone, i + 1) : _select(StartZone.power);
        if (dx > 0) places(3 + i);
      case StartZone.places:
        if (dy < 0) i > 0 ? _select(zone, i - 1) : _select(StartZone.allApps);
        if (dy > 0) i + 1 < _places.length ? _select(zone, i + 1) : _select(StartZone.power, _power.length - 1);
        if (dx < 0) {
          if (i >= 3 && files > 0) {
            _select(StartZone.recent, math.min(i - 3, files - 1));
          } else if (pins > 0) {
            _select(StartZone.pins, math.min((i ~/ 2) * _columns + _columns - 1, pins - 1));
          }
        }
      case StartZone.power:
        if (dx != 0) _select(zone, (i + dx).clamp(0, _power.length - 1));
        if (dy < 0) files > 0 ? _select(StartZone.recent, files - 1) : lastPins();
    }
  }

  void _run(StartZone zone, int i) {
    switch (zone) {
      case StartZone.allApps:
        _s.toggle(Popup.apps);
      case StartZone.pins:
        if (i < _pins.length) _s.launch(_pins[i]);
      case StartZone.recent:
        if (i < _files.length) _openFolder(_files[i].path);
      case StartZone.places:
        switch (i) {
          case 0:
            _openFolder(userDir('HOME', ''));
          case 1:
            _openFolder(userDir('DOCUMENTS', 'Documents'));
          case 2:
            _openFolder(userDir('DOWNLOAD', 'Downloads'));
          case 3:
            _openFolder(userDir('PICTURES', 'Pictures'));
          case 4:
            _s.runRole('settings');
          case 5:
            final app = _s.apps.where((a) => a.id == 'org.forgeos.updates').firstOrNull;
            app != null ? _s.launch(app) : _s.run('forge-updates');
        }
      case StartZone.power:
        _powerPressed(_power[i].$1);
    }
  }

  void _openFolder(String path) {
    // HOME has no line of its own in user-dirs.dirs.
    openPath(path: path.endsWith('/') ? path.substring(0, path.length - 1) : path);
    _s.closePopup();
  }

  void _powerPressed(PowerAction a) {
    if ((a == PowerAction.reboot || a == PowerAction.shutdown) && _asked != a) {
      setState(() => _asked = a);
      return;
    }
    _s.closePopup();
    if (a == PowerAction.lock) {
      _s.comp(const Request.lock());
    } else {
      _s.daemon(Request.power(action: a));
    }
  }

  void _openMenu(DesktopApp app, Offset global) {
    final box = _panel.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    setState(() => _menu = PinMenu(app, box.globalToLocal(global)));
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      // The shell's own handler may have stepped back for this one already.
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
    if (asksForMenu(e)) {
      if (_zone == StartZone.pins && _index < _pins.length) {
        final width = (_menuWidth - 2 * _pad - _placesWidth - _gap) / _columns;
        setState(() => _menu = PinMenu(_pins[_index], Offset(_pad + _index % _columns * width + 20, _pad + 48 + (_index ~/ _columns) * _pinHeight + 70)));
      }
      return KeyEventResult.handled;
    }
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _move(-1, 0);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _move(1, 0);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(0, -1);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _move(0, 1);
    } else if (key == LogicalKeyboardKey.tab) {
      _step(shift ? -1 : 1);
    } else if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.space) {
      if (_zone != null && e is KeyDownEvent) _run(_zone!, _index);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  double get _menuWidth => math.min(startMenuWidth, math.max(0, MediaQuery.sizeOf(context).width - 2 * overlaySide()));

  // ---- drawing ----

  @override
  Widget build(BuildContext context) {
    final p = _s.palette;
    final style = StillWater.of(p);
    final screen = MediaQuery.sizeOf(context);
    final width = _menuWidth;
    final glide = glideDuration(context, p);
    final leftWidth = math.max(0.0, width - 2 * _pad - _placesWidth - _gap);
    final heading = weighted(600, size: 15, color: style.dim);
    final text = weighted(500, size: 16, color: style.ink, height: 1.4);

    Widget button(String label, {required bool chosen, required VoidCallback onTap, required VoidCallback onPoint, Color? fill}) => GlideEntry(
          label: label,
          selected: chosen,
          onPoint: onPoint,
          onTap: onTap,
          child: AnimatedContainer(
            duration: glide == Duration.zero ? Duration.zero : const Duration(milliseconds: 200),
            height: 44,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(color: fill ?? (chosen ? style.selected : style.selected.withValues(alpha: 0)), borderRadius: BorderRadius.circular(18)),
            child: Text(label, style: text.copyWith(fontVariations: const [FontVariation.weight(600)], fontWeight: FontWeight.w600)),
          ),
        );

    final pins = _pins;
    final cell = leftWidth / _columns;
    Rect? at(StartZone z, Rect Function() rect) => _zone == z && _index < _count(z) ? rect() : null;

    final grid = SizedBox(
      height: math.max(1, math.min(2, (pins.length / _columns).ceil())) * _pinHeight,
      child: pins.isEmpty
          ? Center(child: Text('Right click an app under All apps to pin it here.', style: text.copyWith(color: style.dim, fontSize: 14)))
          : SingleChildScrollView(
              controller: _pinScroll,
              child: SizedBox(
                height: (pins.length / _columns).ceil() * _pinHeight,
                child: MouseRegion(
                  onExit: (_) => _select(null),
                  child: Stack(children: [
                    Glide(
                      key: const ValueKey('start-pins-highlight'),
                      rect: at(StartZone.pins, () => Rect.fromLTWH(_index % _columns * cell, (_index ~/ _columns) * _pinHeight, cell, _pinHeight)),
                      duration: glide,
                      color: style.selected,
                    ),
                    for (final (i, a) in pins.indexed)
                      Positioned(
                        left: i % _columns * cell,
                        top: (i ~/ _columns) * _pinHeight,
                        width: cell,
                        height: _pinHeight,
                        child: GlideEntry(
                          key: ValueKey('pin-${a.id}'),
                          label: '${a.name}, ${kindOf(a).$1}',
                          selected: _zone == StartZone.pins && _index == i,
                          onPoint: () => _select(StartZone.pins, i),
                          onTap: () => _run(StartZone.pins, i),
                          onMenu: (global) => _openMenu(a, global),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                              AppTile(path: a.iconPath, name: a.name, size: 54),
                              const SizedBox(height: 7),
                              Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(600, size: 14.5, color: style.ink, height: 1.25)),
                              Text(kindOf(a).$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 14, color: style.dim, height: 1.25)),
                            ]),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
    );

    /// A column of rows with the gliding highlight under them.
    Widget rows(StartZone zone, List<Widget Function(bool)> items, List<String> labels) => SizedBox(
          height: items.length * _rowHeight,
          child: MouseRegion(
            onExit: (_) => _select(null),
            child: Stack(children: [
              Glide(rect: at(zone, () => Rect.fromLTWH(0, _index * _rowHeight, zone == StartZone.places ? _placesWidth : leftWidth, _rowHeight)), duration: glide, color: style.selected),
              for (final (i, item) in items.indexed)
                Positioned(
                  left: 0,
                  right: 0,
                  top: i * _rowHeight,
                  height: _rowHeight,
                  child: GlideEntry(label: labels[i], selected: _zone == zone && _index == i, onPoint: () => _select(zone, i), onTap: () => _run(zone, i), child: item(_zone == zone && _index == i)),
                ),
            ]),
          ),
        );

    final now = DateTime.now();
    final files = _files;
    final recent = files.isEmpty
        ? Container(height: _rowHeight, alignment: Alignment.centerLeft, padding: const EdgeInsets.only(left: 10), child: Text('Nothing opened lately', style: text.copyWith(color: style.dim)))
        : rows(StartZone.recent, [
            for (final f in files)
              (_) => Padding(
                    padding: const EdgeInsets.only(left: 10, right: 14),
                    child: Row(children: [
                      _filePicture(f, style),
                      const SizedBox(width: 14),
                      Expanded(child: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: text)),
                      const SizedBox(width: 12),
                      Text(f.describe(now), style: text.copyWith(fontSize: 14, color: style.dim)),
                    ]),
                  ),
          ], [for (final f in files) '${f.name}, ${f.describe(now)}']);

    final places = rows(StartZone.places, [
      for (final (icon, label) in _places)
        (_) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(children: [
                LineIcon(icon, size: 20, color: style.ink, stroke: 1.8),
                const SizedBox(width: 13),
                Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text)),
              ]),
            ),
    ], [for (final (_, label) in _places) label]);

    final footer = Container(
      padding: const EdgeInsets.only(top: 16),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: style.selected.withValues(alpha: p.dark ? 0.14 : 0.6)))),
      child: MouseRegion(
        onExit: (_) => _select(null),
        child: Row(children: [
          const SizedBox(width: 8),
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: style.selected, shape: BoxShape.circle),
            child: Text(_name.characters.first.toUpperCase(), style: weighted(600, size: 18, color: style.ink)),
          ),
          const SizedBox(width: 14),
          Expanded(child: Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(600, size: 16, color: style.ink))),
          for (final (i, (action, label)) in _power.indexed) ...[
            const SizedBox(width: 4),
            button(
              _asked == action ? '$label?' : label,
              chosen: _zone == StartZone.power && _index == i,
              onPoint: () => _select(StartZone.power, i),
              onTap: () => _powerPressed(action),
              fill: _asked == action ? p.negative.withValues(alpha: 0.38) : null,
            ),
          ],
        ]),
      ),
    );

    final content = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: leftWidth,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
              height: 44,
              child: Row(children: [
                const SizedBox(width: 10),
                Expanded(child: Text('Pinned', style: heading)),
                button('All apps', chosen: _zone == StartZone.allApps, onPoint: () => _select(StartZone.allApps), onTap: () => _run(StartZone.allApps, 0)),
              ]),
            ),
            const SizedBox(height: 4),
            grid,
            Padding(padding: const EdgeInsets.fromLTRB(10, 20, 10, 8), child: Text('Recent files', style: heading)),
            recent,
          ]),
        ),
        const SizedBox(width: _gap),
        SizedBox(width: _placesWidth, child: Padding(padding: const EdgeInsets.only(top: 48), child: places)),
      ]),
      const SizedBox(height: 18),
      footer,
    ]);

    return GlassPanel(
      id: PaneId.start,
      palette: p,
      width: width,
      padding: EdgeInsets.zero,
      radius: 28,
      origin: Alignment.topLeft,
      onTap: () => setState(() => _menu = null),
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        child: Stack(key: _panel, children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.max(0, screen.height - overlayTop() - 12)),
            child: SingleChildScrollView(padding: const EdgeInsets.all(_pad), child: content),
          ),
          if (_menu case final menu?)
            Positioned.fill(
              child: LayoutBuilder(
                builder: (_, box) => PinMenuView(
                  menu: menu,
                  bounds: box.biggest,
                  onSelect: (i) => setState(() => menu.selected = i),
                  onClose: () => setState(() => _menu = null),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _filePicture(RecentFile f, StillWater style) {
    final ext = f.name.substring(f.name.lastIndexOf('.') + 1).toLowerCase();
    final app = _s.apps.where((a) => a.id == 'org.forgeos.${_openers[ext]}').firstOrNull;
    if (app != null) return AppTile(path: app.iconPath, name: app.name, size: 32);
    return Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(32 * AppTile.radius)),
      child: LineIcon('file-text', size: 17, color: style.ink),
    );
  }
}
