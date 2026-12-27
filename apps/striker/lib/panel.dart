// The panel: what was asked, what Striker did (a card per change, each with
// its Undo), and the text field.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core.dart';

const _window = MethodChannel('forge/striker');

Future<void> panelWindow(String method) async {
  try {
    await _window.invokeMethod<void>(method);
  } on MissingPluginException {
    // Tests.
  }
}

/// A change, or a question about one, as the core describes it.
class CardData {
  CardData(this.map);
  final Map<String, dynamic> map;

  int get id => map['id'] as int? ?? 0;
  String get title => map['title'] as String? ?? '';
  String get from => map['from'] as String? ?? '';
  String get to => map['to'] as String? ?? '';
  String get note => map['note'] as String? ?? '';
  String get state => map['state'] as String? ?? 'failed';
  bool get undoable => map['undoable'] == true && state == 'done';
}

sealed class Entry {}

class Asked extends Entry {
  Asked(this.text);
  final String text;
}

class Said extends Entry {
  Said(this.kind, this.text);
  final String kind;
  String text;
}

class Change extends Entry {
  Change(this.card);
  CardData card;
}

class Panel extends StatefulWidget {
  const Panel({super.key, required this.core, required this.palette, this.onClose});

  final Core core;
  final ForgePalette palette;
  final VoidCallback? onClose;

  @override
  State<Panel> createState() => _PanelState();
}

class _PanelState extends State<Panel> {
  final _entries = <Entry>[];
  final _field = TextEditingController();
  late final _focus = FocusNode(onKeyEvent: _key);
  final _scroll = ScrollController();
  StreamSubscription<Map<String, dynamic>>? _events;
  bool _busy = false;
  bool _thinking = false;
  Said? _answer;

  ForgePalette get p => widget.palette;

  @override
  void initState() {
    super.initState();
    _events = widget.core.events.listen(_event);
    widget.core.send({'type': 'history'});
  }

  @override
  void dispose() {
    _events?.cancel();
    _field.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _event(Map<String, dynamic> m) {
    if (!mounted) return;
    setState(() {
      switch (m['type']) {
        case 'history':
          // The session's earlier changes, above whatever has happened since.
          final cards = [
            for (final c in m['cards'] as List? ?? [])
              if (c is Map<String, dynamic>) Change(CardData(c)),
          ];
          final shown = {for (final e in _entries.whereType<Change>()) e.card.id};
          _entries.insertAll(0, cards.where((c) => !shown.contains(c.card.id)));
        case 'thinking':
          _thinking = true;
        case 'chunk':
          _thinking = false;
          if (_answer == null) _entries.add(_answer = Said('answer', ''));
          _answer!.text += m['text'] as String? ?? '';
        case 'message':
          _thinking = false;
          _entries.add(Said(m['kind'] as String? ?? 'info', m['text'] as String? ?? ''));
        case 'card':
          _thinking = false;
          final card = CardData(m['card'] as Map<String, dynamic>);
          final at = _entries.indexWhere((e) => e is Change && e.card.id == card.id);
          at < 0 ? _entries.add(Change(card)) : (_entries[at] as Change).card = card;
          panelWindow('show');
        case 'hide':
          panelWindow('hide');
        case 'done':
          _busy = _thinking = false;
          _answer = null;
          panelWindow('show');
      }
    });
    _toEnd();
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _ask(String text) {
    text = text.trim();
    if (text.isEmpty || _busy) return;
    setState(() {
      _entries.add(Asked(text));
      _busy = true;
      _answer = null;
    });
    _field.clear();
    _focus.requestFocus();
    widget.core.send({'type': 'ask', 'text': text});
    _toEnd();
  }

  void _close() {
    final close = widget.onClose;
    close != null ? close() : panelWindow('quit');
  }

  void _escape() {
    if (_busy) {
      widget.core.send({'type': 'cancel'});
      setState(() {
        _busy = _thinking = false;
        _entries.add(Said('info', 'Stopped.'));
      });
    } else {
      _close();
    }
  }

  /// Ctrl+Z in an empty field undoes the last request; else it is the
  /// field's own.
  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.keyZ && HardwareKeyboard.instance.isControlPressed && _field.text.isEmpty) {
      widget.core.send({'type': 'undo'});
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _escape},
      child: Material(
        color: p.window,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _head(),
            const SizedBox(height: 6),
            Expanded(child: _entries.isEmpty && !_busy ? _welcome() : _list()),
            const SizedBox(height: 10),
            _input(),
            const SizedBox(height: 7),
            Text('Ctrl+Z undoes  ·  Tab reaches the buttons  ·  Esc closes', textAlign: TextAlign.center, style: weighted(600, size: 11.5, color: p.dimText)),
          ]),
        ),
      ),
    );
  }

  /// A button that can be seen on the glass, dark or light.
  Widget _button(String label, VoidCallback onTap, {IconData? icon, bool filled = false}) {
    final ink = filled ? textOn(p.accent) : p.text;
    return Pressable(
      palette: p,
      child: Material(
        color: filled ? p.accent : p.selected,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          focusColor: p.accent.withValues(alpha: 0.45),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 15, color: ink), const SizedBox(width: 5)],
              Text(label, style: weighted(650, size: 13, color: ink)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _head() => Row(children: [
        const SizedBox(width: 4),
        Icon(Icons.bolt_rounded, color: p.dark ? p.accent : p.text, size: 22),
        const SizedBox(width: 6),
        Text('Striker', style: weighted(700, size: 17, color: p.text)),
        const Spacer(),
        IconButton(
          tooltip: 'Close (Esc)',
          onPressed: _close,
          icon: Icon(Icons.close_rounded, size: 18, color: p.dimText),
        ),
      ]);

  Widget _welcome() {
    const ideas = ['Turn on light mode', 'Make it quieter', 'Open my notes and put them on the left', 'Remind me in 20 minutes to stretch'];
    return ListView(children: [
      const SizedBox(height: 28),
      Text('What should I change?', style: weighted(700, size: 20, color: p.text)),
      const SizedBox(height: 6),
      Text('Ask in your own words. Every change shows here with an Undo. Everything stays on this computer.',
          style: weighted(500, size: 13, color: p.dimText, height: 1.45)),
      const SizedBox(height: 16),
      for (final idea in ideas)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: GlassCard(
            palette: p,
            selected: true,
            radius: 14,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            onTap: () => _ask(idea),
            child: Text(idea, style: weighted(500, size: 13.5, color: p.text)),
          ),
        ),
    ]);
  }

  Widget _list() => ListView.builder(
        controller: _scroll,
        itemCount: _entries.length + (_thinking ? 1 : 0),
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: i == _entries.length ? _working() : _entry(_entries[i]),
        ),
      );

  Widget _working() => Row(children: [
        const SizedBox(width: 6),
        if (p.motion && !MediaQuery.disableAnimationsOf(context)) ...[
          SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)),
          const SizedBox(width: 8),
        ],
        Text('Thinking… (Esc stops)', style: weighted(500, size: 12.5, color: p.dimText)),
      ]);

  Widget _entry(Entry e) => switch (e) {
        Asked(:final text) => Align(
            alignment: Alignment.centerRight,
            child: Container(
              margin: const EdgeInsets.only(left: 40, top: 4),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(16)),
              child: Text(text, style: weighted(600, size: 13.5, color: textOn(p.accent), height: 1.35)),
            ),
          ),
        Said(kind: 'warn', :final text) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(children: [
              Icon(Icons.info_outline_rounded, size: 13, color: p.dimText),
              const SizedBox(width: 5),
              Expanded(child: Text(text, style: weighted(500, size: 11.5, color: p.dimText))),
            ]),
          ),
        Said(:final kind, :final text) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: SelectableText(text, style: weighted(500, size: 13.5, color: kind == 'error' ? p.negative : p.text, height: 1.45)),
          ),
        Change(:final card) => _card(card),
      };

  Widget _card(CardData c) {
    final pending = c.state == 'pending';
    final faded = c.state == 'undone' || c.state == 'cancelled';
    final (icon, colour) = switch (c.state) {
      'done' => (Icons.check_circle_rounded, p.positive),
      'pending' => (Icons.help_rounded, p.accent),
      'undone' => (Icons.undo_rounded, p.dimText),
      'cancelled' => (Icons.do_not_disturb_on_rounded, p.dimText),
      _ => (Icons.error_rounded, p.negative),
    };
    final value = weighted(650, size: 13, color: faded ? p.dimText : p.text);
    final old = weighted(500, size: 13, color: p.dimText);
    return Semantics(
      container: true,
      child: GlassCard(
        key: ValueKey('card-${c.id}'),
        palette: p,
        selected: !faded,
        radius: 16,
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Icon(icon, size: 17, color: colour),
            const SizedBox(width: 9),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c.title, style: weighted(700, size: 13.5, color: p.text)),
                if (c.to.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text.rich(TextSpan(children: [
                      if (c.from.isNotEmpty) TextSpan(text: '${c.from}  →  ', style: old),
                      TextSpan(text: c.to, style: value),
                    ])),
                  ),
              ]),
            ),
            if (c.undoable) ...[
              const SizedBox(width: 8),
              _button('Undo', () => widget.core.send({'type': 'undo', 'card': c.id}), icon: Icons.undo_rounded),
            ],
          ]),
          if (c.note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 4),
              child: Text(c.note, style: weighted(500, size: 12, color: p.dimText, height: 1.35)),
            ),
          if (pending)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                _button('No', () => _answerCard(c, false)),
                const SizedBox(width: 8),
                _button('Yes', () => _answerCard(c, true), filled: true),
              ]),
            ),
        ]),
      ),
    );
  }

  void _answerCard(CardData c, bool yes) {
    widget.core.send({'type': 'confirm', 'card': c.id, 'yes': yes});
    _focus.requestFocus();
  }

  Widget _input() => TextField(
        controller: _field,
        focusNode: _focus,
        autofocus: true,
        maxLength: 1000,
        onSubmitted: _ask,
        // Enter keeps the keyboard here.
        onEditingComplete: () {},
        style: weighted(500, size: 14, color: p.text),
        decoration: InputDecoration(
          hintText: 'Ask Striker…',
          counterText: '',
          suffixIcon: IconButton(
            tooltip: 'Send (Enter)',
            onPressed: _busy ? null : () => _ask(_field.text),
            icon: Icon(Icons.arrow_upward_rounded, size: 18, color: _busy ? p.dimText : p.accent),
          ),
        ),
      );
}
