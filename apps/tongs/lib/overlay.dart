// The overlay: a search field, the three tabs and their contents. Focus
// stays in the search field; the arrows, Enter and the rest act on the list
// under it.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'actions.dart' as actions;
import 'clip_row.dart';
import 'emoji.dart';
import 'emoji_style.dart';
import 'history.dart';
import 'native.dart';
import 'search.dart';
import 'store.dart';
import 'symbols.dart';

enum Tab { clipboard, emoji, symbols }

/// One line of the clipboard list: a pin, or an entry of the history.
class Item {
  Item.entry(ClipEntry this.entry) : pin = null;
  Item.pin(Pin this.pin) : entry = null;

  final ClipEntry? entry;
  final Pin? pin;

  ClipKind get kind => entry?.kind ?? pin!.kind;
  String get preview => entry?.preview ?? pin!.preview;
  String get lower => entry?.lower ?? pin!.lower;
  String get mime => entry?.mime ?? pin!.mime;
  Object get key => entry?.id ?? pin!.key;
}

const _columns = 9;
const _rowExtent = 64.0;

class Overlayed extends StatefulWidget {
  const Overlayed({
    super.key,
    required this.palette,
    required this.history,
    required this.store,
    required this.emoji,
    required this.onOpen,
  });

  final ForgePalette palette;
  final Cliphist history;
  final Store store;
  final Future<EmojiSet> emoji;
  final VoidCallback onOpen;

  @override
  State<Overlayed> createState() => _OverlayedState();
}

class _OverlayedState extends State<Overlayed> {
  late final FocusNode _focus = FocusNode(onKeyEvent: _key);
  final _query = TextEditingController();
  final _scroll = ScrollController();

  bool _visible = false;
  Tab _tab = Tab.clipboard;
  int _opening = 0;
  int _selected = 0;

  /// The category shown in the emoji or symbols tab; -1 is "recent".
  int _group = 0;
  bool _confirmClear = false;
  String _notice = '';

  HistoryState _state = HistoryState.ok;
  List<ClipEntry> _entries = [];
  final _contents = <Object, Future<Uint8List?>>{};
  EmojiSet? _emoji;

  /// False when no colour emoji font is installed.
  bool _emojiFont = true;

  String _focusedApp = '';
  bool _canPaste = false;

  ForgePalette get p => widget.palette;
  Store get store => widget.store;

  @override
  void initState() {
    super.initState();
    widget.emoji.then((set) async {
      try {
        _emojiFont = await Native.hasFont(emojiFamilies);
      } on MissingPluginException {
        // Tests have no runner.
      }
      // Leave out what the system's font is too old to draw.
      final recent = [for (final e in set.all) if (e.version >= 16) e];
      try {
        final ok = await Native.supported([for (final e in recent) e.chars]);
        final missing = {for (var i = 0; i < recent.length; i++) if (!ok[i]) recent[i].chars};
        set.all.removeWhere((e) => missing.contains(e.chars));
      } on MissingPluginException {
        // Tests have no runner.
      }
      if (mounted) setState(() => _emoji = set);
    });
    Native.listen(_command).then((first) {
      if (first.isNotEmpty) _command(first);
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // --- Opening and closing ---------------------------------------------------

  void _command(String command) {
    final tab = Tab.values.asNameMap()[command];
    if (tab != null) {
      if (_visible) {
        _switch(tab);
      } else {
        _open(tab);
      }
    } else if (command == 'toggle') {
      _visible ? _close() : _open(Tab.clipboard);
    } else if (command == 'hide' && _visible) {
      _close();
    }
  }

  Future<void> _open(Tab tab) async {
    final opening = ++_opening;
    _visible = true;
    widget.onOpen();
    store.load();
    // Before the overlay takes the keyboard: who had it.
    final app = actions.queryFocusedApp().then((a) => _focusedApp = a);
    actions.canPaste().then((ok) {
      if (mounted && ok != _canPaste) setState(() => _canPaste = ok);
    });
    final list = _reload();
    await Future.wait([app, list]).timeout(const Duration(milliseconds: 150), onTimeout: () => const []);
    if (!mounted || opening != _opening || !_visible) return;
    setState(() => _reset(tab));
    // The runner gives the surface its size; the picture follows it.
    await Native.present();
    if (mounted && opening == _opening) _focus.requestFocus();
  }

  void _reset(Tab tab) {
    _tab = tab;
    _query.clear();
    _confirmClear = false;
    _notice = '';
    _startGroup();
  }

  void _startGroup() {
    _selected = 0;
    final recent = _tab == Tab.emoji ? store.recentEmoji : store.recentSymbols;
    _group = recent.isEmpty ? 0 : -1;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _close() async {
    final opening = ++_opening;
    setState(() => _visible = false);
    // The blank is drawn before the surface shrinks, and is what the next
    // opening starts from.
    await WidgetsBinding.instance.endOfFrame.timeout(const Duration(milliseconds: 100), onTimeout: () {});
    if (opening != _opening) return;
    _contents.clear();
    _entries = [];
    await Native.hide();
  }

  Future<void> _reload() async {
    final (state, entries) = await widget.history.list();
    if (!mounted) return;
    setState(() {
      _state = state;
      _entries = entries;
    });
  }

  void _switch(Tab tab) {
    setState(() => _reset(tab));
    _focus.requestFocus();
  }

  // --- What is shown ---------------------------------------------------------

  List<Item> get _items {
    // A pinned text is listed once, among the pins.
    final pinned = {for (final pin in store.pins) if (pin.kind == ClipKind.text) pin.preview};
    return rank(
        _query.text,
        [
          for (final pin in store.pins) Item.pin(pin),
          for (final e in _entries) if (e.kind != ClipKind.text || !pinned.contains(e.preview)) Item.entry(e),
        ],
        (i, q) => score(q, i.lower));
  }

  bool get _searching => _query.text.trim().isNotEmpty;

  /// The characters in the grid and their names.
  List<(String, String)> get _glyphs {
    if (_tab == Tab.symbols) {
      final list = _searching
          ? searchSymbols(_query.text)
          : _group < 0
              ? [for (final c in store.recentSymbols) ...symbols.where((s) => s.chars == c).take(1)]
              : symbols.where((s) => s.group == _group).toList();
      return [for (final s in list) (s.chars, s.name)];
    }
    final set = _emoji;
    if (set == null) return const [];
    if (!_searching && _group < 0) {
      return [for (final c in store.recentEmoji) if (set.byChars[c] case final e?) (c, e.name)];
    }
    final list = _searching ? set.search(_query.text) : set.all.where((e) => e.group == _group);
    return [for (final e in list) (e.toned(store.tone), e.name)];
  }

  int get _count => _tab == Tab.clipboard ? _items.length : _glyphs.length;

  // --- Doing -----------------------------------------------------------------

  Future<Uint8List?> _content(Item item) => _contents[item.key] ??=
      item.pin != null ? Future.value(store.content(item.pin!)) : widget.history.decode(item.entry!.id);

  Future<void> _deliver(List<int> content, String mime, {required bool pasteIt}) async {
    if (!await actions.copy(content, mime)) {
      if (mounted) setState(() => _notice = 'Couldn’t copy: is wl-clipboard installed?');
      return;
    }
    final terminal = actions.isTerminal(_focusedApp);
    final canPaste = pasteIt && _canPaste;
    await _close();
    if (canPaste) {
      // The window needs the keyboard back first.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await actions.paste(terminal: terminal);
    }
  }

  Future<void> _pick(int index, {bool pasteIt = true}) async {
    if (_tab == Tab.emoji && !_emojiFont) return;
    if (_tab == Tab.clipboard) {
      final items = _items;
      if (index >= items.length) return;
      final content = await _content(items[index]);
      if (content == null) {
        if (mounted) setState(() => _notice = 'That entry is gone or too big to read');
        return;
      }
      await _deliver(content, items[index].mime, pasteIt: pasteIt);
      return;
    }
    final glyphs = _glyphs;
    if (index >= glyphs.length) return;
    final chars = glyphs[index].$1;
    await store.used(_tab == Tab.emoji ? store.recentEmoji : store.recentSymbols, chars);
    await _deliver(const Utf8Encoder().convert(chars), 'text/plain;charset=utf-8', pasteIt: pasteIt);
  }

  Pin? _pinOf(Item item) =>
      item.pin ?? store.pins.where((pin) => pin.kind == item.kind && pin.preview == item.preview).firstOrNull;

  Future<void> _togglePin(Item item) async {
    final pin = _pinOf(item);
    try {
      if (pin != null) {
        await store.unpin(pin);
      } else {
        final content = await _content(item);
        if (content == null) return;
        await store.pin(content, item.kind, item.preview, item.mime);
      }
      _notice = pin != null ? 'Unpinned' : 'Pinned: stays when history is cleared';
    } catch (_) {
      _notice = 'Couldn’t save the pin';
    }
    if (mounted) setState(_clamp);
  }

  Future<void> _delete(Item item) async {
    final entry = item.entry;
    if (entry == null) {
      await store.unpin(item.pin!);
    } else if (await widget.history.delete(entry.id)) {
      _entries.removeWhere((e) => e.id == entry.id);
    } else {
      _notice = 'Couldn’t remove that entry';
    }
    if (mounted) setState(_clamp);
  }

  Future<void> _clear() async {
    setState(() => _confirmClear = false);
    final ok = await widget.history.wipe();
    _contents.clear();
    await _reload();
    if (mounted) {
      setState(() {
        _notice = ok ? 'History cleared' : 'Couldn’t clear the history';
        _selected = 0;
      });
    }
  }

  void _setTone(int tone) {
    setState(() => store.tone = tone % 6);
    store.saveState();
  }

  void _setGroup(int group) {
    setState(() {
      _group = group;
      _selected = 0;
      _query.clear();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _cycleGroup(int by) {
    final count = _tab == Tab.emoji ? (_emoji?.groups.length ?? 0) : symbolGroups.length;
    final first = (_tab == Tab.emoji ? store.recentEmoji : store.recentSymbols).isEmpty ? 0 : -1;
    if (count == 0) return;
    _setGroup((_group - first + by) % (count - first) + first);
  }

  // --- Keys ------------------------------------------------------------------

  void _clamp() => _selected = _selected.clamp(0, math.max(0, _count - 1));

  void _move(int by) {
    final count = _count;
    if (count == 0) return;
    setState(() => _selected = (_selected + by).clamp(0, count - 1));
    _reveal();
  }

  /// Scrolls so the selected row or cell is in view.
  void _reveal() {
    if (!_scroll.hasClients) return;
    final list = _tab == Tab.clipboard;
    final extent = list ? _rowExtent : _cell;
    final top = (list ? _selected : _selected ~/ _columns) * extent;
    final view = _scroll.position.viewportDimension;
    final at = _scroll.offset;
    if (top < at) {
      _scroll.jumpTo(top);
    } else if (top + extent > at + view) {
      _scroll.jumpTo(top + extent - view);
    }
  }

  double _cell = 46;

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final selection = _query.selection;
    final atEnd = !selection.isValid || (selection.isCollapsed && selection.end == _query.text.length);
    final grid = _tab != Tab.clipboard;
    final items = _tab == Tab.clipboard ? _items : const <Item>[];
    final item = _selected < items.length ? items[_selected] : null;

    if (k == LogicalKeyboardKey.escape) {
      if (_confirmClear) {
        setState(() => _confirmClear = false);
      } else {
        _close();
      }
    } else if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      if (_confirmClear) {
        _clear();
      } else if (e is KeyDownEvent) {
        _pick(_selected, pasteIt: !shift);
      }
    } else if (k == LogicalKeyboardKey.tab) {
      _switch(Tab.values[(_tab.index + (shift ? -1 : 1)) % Tab.values.length]);
    } else if (ctrl && k == LogicalKeyboardKey.digit1) {
      _switch(Tab.clipboard);
    } else if (ctrl && k == LogicalKeyboardKey.digit2) {
      _switch(Tab.emoji);
    } else if (ctrl && k == LogicalKeyboardKey.digit3) {
      _switch(Tab.symbols);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _move(grid ? _columns : 1);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      _move(grid ? -_columns : -1);
    } else if (grid && k == LogicalKeyboardKey.arrowRight && atEnd) {
      _move(1);
    } else if (grid && k == LogicalKeyboardKey.arrowLeft && atEnd && _selected > 0) {
      _move(-1);
    } else if (k == LogicalKeyboardKey.pageDown) {
      grid ? _cycleGroup(1) : _move(6);
    } else if (k == LogicalKeyboardKey.pageUp) {
      grid ? _cycleGroup(-1) : _move(-6);
    } else if (ctrl && shift && k == LogicalKeyboardKey.delete) {
      if (!grid && _entries.isNotEmpty) setState(() => _confirmClear = true);
    } else if (k == LogicalKeyboardKey.delete && !grid && atEnd) {
      if (item != null && e is KeyDownEvent) _delete(item);
    } else if (ctrl && k == LogicalKeyboardKey.keyP && !grid) {
      if (item != null && e is KeyDownEvent) _togglePin(item);
    } else if (ctrl && k == LogicalKeyboardKey.keyT && _tab == Tab.emoji) {
      _setTone(store.tone + 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // --- The picture -----------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // At rest the surface is one pixel.
    if (!_visible || MediaQuery.sizeOf(context).width < 100) return const SizedBox.shrink();
    final s = StillWater.of(p);
    // Nearly solid: forge-comp puts no glass under this namespace yet, and
    // text behind would show through unblurred.
    final tint = p.dark ? const Color(0xFE181C34) : const Color(0xFEEEF1F6);
    return Material(
      color: tint,
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        // Nothing but the search field takes the focus.
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _search(s),
          const SizedBox(height: 8),
          ExcludeFocus(child: _tabs(s)),
          const SizedBox(height: 8),
          Expanded(child: ExcludeFocus(child: _body(s))),
          const SizedBox(height: 8),
          ExcludeFocus(child: SizedBox(height: 32, child: _footer(s))),
        ]),
      ),
    );
  }

  Widget _search(StillWater s) {
    return TextField(
      controller: _query,
      focusNode: _focus,
      autofocus: true,
      style: s.body,
      cursorColor: p.accent,
      onTapOutside: (_) {},
      onChanged: (_) {
        setState(() => _selected = 0);
        if (_scroll.hasClients) _scroll.jumpTo(0);
      },
      decoration: InputDecoration(
        hintText: switch (_tab) {
          Tab.clipboard => 'Search what you copied',
          Tab.emoji => 'Search emoji',
          Tab.symbols => 'Search symbols',
        },
        prefixIcon: Icon(Icons.search_rounded, size: 20, color: s.dim),
      ),
    );
  }

  Widget _tabs(StillWater s) {
    return Row(children: [
      for (final (tab, label, icon) in const [
        (Tab.clipboard, 'Clipboard', Icons.content_paste_rounded),
        (Tab.emoji, 'Emoji', Icons.emoji_emotions_outlined),
        (Tab.symbols, 'Symbols', Icons.functions_rounded),
      ]) ...[
        if (tab != Tab.clipboard) const SizedBox(width: 6),
        Expanded(
          child: _Chip(
            palette: p,
            selected: tab == _tab,
            onTap: () => _switch(tab),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 16, color: s.ink),
              const SizedBox(width: 6),
              Text(label, style: weighted(tab == _tab ? 700 : 500, size: 13, color: s.ink)),
            ]),
          ),
        ),
      ],
    ]);
  }

  Widget _empty(StillWater s, IconData icon, String title, String hint) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 40, color: s.dim),
          const SizedBox(height: 12),
          Text(title, textAlign: TextAlign.center, style: s.strong),
          const SizedBox(height: 4),
          Text(hint, textAlign: TextAlign.center, style: s.small),
        ]),
      ),
    );
  }

  Widget _body(StillWater s) => _tab == Tab.clipboard ? _list(s) : _grid(s);

  Widget _list(StillWater s) {
    final items = _items;
    if (items.isEmpty) {
      if (_searching) return _empty(s, Icons.search_off_rounded, 'No matches', 'Try fewer or other words.');
      if (_state == HistoryState.missing) {
        return _empty(s, Icons.content_paste_off_rounded, 'Clipboard history isn’t available',
            'Install cliphist, then copy something.\nEmoji and symbols work without it.');
      }
      return _empty(s, Icons.content_paste_rounded, 'Nothing copied yet', 'What you copy from now on shows up here.');
    }
    return ListView.builder(
      controller: _scroll,
      itemExtent: _rowExtent,
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        return ClipRow(
          key: ValueKey(item.key),
          palette: p,
          item: item,
          selected: i == _selected,
          pinned: _pinOf(item) != null,
          content: item.kind == ClipKind.image ? _content(item) : null,
          onPick: () => _pick(i),
          onPin: () => _togglePin(item),
          onDelete: () => _delete(item),
        );
      },
    );
  }

  Widget _grid(StillWater s) {
    final glyphs = _glyphs;
    final emoji = _tab == Tab.emoji;
    final recent = emoji ? store.recentEmoji : store.recentSymbols;
    final groups = emoji ? (_emoji?.groups ?? const <String>[]) : symbolGroups;
    // Outlines from a text font would pass for emoji: say what is missing.
    if (emoji && !_emojiFont) {
      return _empty(s, Icons.font_download_off_outlined, 'No colour emoji font',
          'Install the noto-fonts-emoji package,\nthen run “tongs quit” and open Tongs again.');
    }
    return Column(children: [
      SizedBox(
        height: 32,
        child: Row(children: [
          for (final g in [if (recent.isNotEmpty) -1, for (var i = 0; i < groups.length; i++) i])
            Expanded(
              flex: emoji ? 1 : (g < 0 ? 3 : (_short[groups[g]] ?? groups[g]).length + 2),
              child: _Chip(
                palette: p,
                selected: g == _group && !_searching,
                tooltip: g < 0 ? 'Recent' : groups[g],
                onTap: () => _setGroup(g),
                child: g < 0
                    ? Icon(Icons.history_rounded, size: 17, color: s.ink)
                    : emoji
                        ? Text(_groupIcons[groups[g]] ?? '•', style: emojiStyle(16))
                        : Text(_short[groups[g]] ?? groups[g],
                            maxLines: 1, softWrap: false, overflow: TextOverflow.fade, style: weighted(600, size: 11.5, color: s.ink)),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(
        child: glyphs.isEmpty
            ? _empty(s, Icons.search_off_rounded, _emoji == null && emoji ? 'Loading…' : 'No matches', 'Try another word.')
            : LayoutBuilder(builder: (context, box) {
                _cell = box.maxWidth / _columns;
                return GridView.builder(
                  controller: _scroll,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: _columns, mainAxisExtent: _cell),
                  itemCount: glyphs.length,
                  itemBuilder: (context, i) {
                    final (chars, name) = glyphs[i];
                    return Semantics(
                      label: name,
                      button: true,
                      child: Material(
                        color: i == _selected ? p.selected : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
                          hoverColor: p.hover,
                          onTap: () => _pick(i),
                          onHover: (over) {
                            if (over && i != _selected) setState(() => _selected = i);
                          },
                          child: Center(
                            child: Text(chars,
                                style: emoji
                                    ? emojiStyle(25, height: 1.15)
                                    : TextStyle(fontSize: 21, color: s.ink)),
                          ),
                        ),
                      ),
                    );
                  },
                );
              }),
      ),
    ]);
  }

  Widget _footer(StillWater s) {
    if (_confirmClear) {
      return Row(children: [
        const SizedBox(width: 6),
        Expanded(child: Text('Clear all history? Pins stay.', style: s.strong)),
        PillButton(palette: p, label: 'Cancel', onTap: () => setState(() => _confirmClear = false)),
        const SizedBox(width: 6),
        PillButton(palette: p, label: 'Clear', filled: true, onTap: _clear),
      ]);
    }
    final glyphs = _tab == Tab.clipboard || (_tab == Tab.emoji && !_emojiFont) ? const <(String, String)>[] : _glyphs;
    final verb = _canPaste ? 'paste' : 'copy';
    final text = _notice.isNotEmpty
        ? _notice
        : _tab == Tab.clipboard
            ? (_items.isEmpty ? 'Esc closes' : 'Enter $verb · Del remove · Ctrl+P pin')
            : _selected < glyphs.length
                ? glyphs[_selected].$2
                : _tab == Tab.emoji && !_emojiFont
                    ? 'Esc closes'
                    : 'Enter $verb';
    return Row(children: [
      const SizedBox(width: 6),
      Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: s.small)),
      if (_tab == Tab.emoji && _emojiFont)
        Tooltip(
          message: 'Skin tone (Ctrl+T)',
          child: _Chip(
            palette: p,
            selected: false,
            onTap: () => _setTone(store.tone + 1),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(const ['✋', '✋🏻', '✋🏼', '✋🏽', '✋🏾', '✋🏿'][store.tone],
                  style: emojiStyle(18, height: 1.2)),
            ),
          ),
        ),
      if (_tab == Tab.clipboard && _entries.isNotEmpty)
        PillButton(palette: p, label: 'Clear history', onTap: () => setState(() => _confirmClear = true)),
    ]);
  }
}

const _groupIcons = {
  'Smileys & Emotion': '😀',
  'People & Body': '👋',
  'Animals & Nature': '🐻',
  'Food & Drink': '🍔',
  'Travel & Places': '🚗',
  'Activities': '⚽',
  'Objects': '💡',
  'Symbols': '🔣',
  'Flags': '🏁',
};

const _short = {'Punctuation': 'Punct.', 'Currency': 'Money', 'Technical': 'Tech', 'Letters': 'Latin'};

class _Chip extends StatelessWidget {
  const _Chip({required this.palette, required this.selected, required this.onTap, required this.child, this.tooltip});

  final ForgePalette palette;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final chip = Pressable(
      palette: palette,
      child: Material(
        color: selected ? palette.selected : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: palette.hover,
          onTap: onTap,
          child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 32), child: Center(widthFactor: 1, child: child)),
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, waitDuration: const Duration(milliseconds: 500), child: chip);
  }
}
