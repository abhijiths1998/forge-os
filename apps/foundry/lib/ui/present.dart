// Presenting: each slide drawn by the engine at the screen's size, over the
// whole screen. With a second screen the slides go there is chosen by the
// window moving; notes and transitions are not played yet (docs/COVERAGE.md).
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../doc/session.dart';

const _window = MethodChannel('forge/window');

Future<void> present(BuildContext context, DocSession s, {int from = 0}) async {
  var monitor = -1;
  try {
    final n = await _window.invokeMethod<int>('monitors') ?? 1;
    if (n > 1) monitor = 1;
    await _window.invokeMethod<void>('fullscreen', {'monitor': monitor});
  } on MissingPluginException {
    // Tests.
  }
  // No spelling marks on the screen people are watching.
  final spelling = s.isOn('.uno:SpellOnline');
  if (spelling) s.look('.uno:SpellOnline');
  if (context.mounted) {
    await Navigator.of(context).push(PageRouteBuilder<void>(pageBuilder: (context, _, _) => _Show(session: s, from: from), transitionDuration: Duration.zero));
  }
  try {
    await _window.invokeMethod<void>('unfullscreen');
  } on MissingPluginException {
    // Tests.
  }
  if (spelling) s.look('.uno:SpellOnline');
  s.thumbnail();
}

class _Show extends StatefulWidget {
  const _Show({required this.session, required this.from});

  final DocSession session;
  final int from;

  @override
  State<_Show> createState() => _ShowState();
}

class _ShowState extends State<_Show> {
  late int _slide = widget.from;
  bool _black = false;
  final _focus = FocusNode();
  String _typed = '';
  int? _asked;
  Size _size = Size.zero;

  DocSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_changed);
  }

  @override
  void dispose() {
    s.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  void _go(int to) {
    if (to >= s.parts.length) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _slide = max(0, to);
      _black = false;
    });
  }

  void _ask(int slide) {
    if (_size.isEmpty || s.width <= 0) return;
    final aspect = s.width / s.height;
    final w = min(_size.width, _size.height * aspect).round();
    s.engine.send(['thumb', slide, w, (w / aspect).round()]);
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.handled;
    final k = e.logicalKey;
    final digit = e.character != null && RegExp(r'^\d$').hasMatch(e.character!);
    if (digit) {
      _typed += e.character!;
    } else if (k == LogicalKeyboardKey.enter && _typed.isNotEmpty) {
      _go((int.parse(_typed) - 1).clamp(0, s.parts.length - 1));
      _typed = '';
    } else if (k == LogicalKeyboardKey.escape) {
      Navigator.pop(context);
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.keyN) {
      _go(_slide + 1);
    } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.keyP) {
      _go(_slide - 1);
    } else if (k == LogicalKeyboardKey.home) {
      _go(0);
    } else if (k == LogicalKeyboardKey.end) {
      _go(s.parts.length - 1);
    } else if (k == LogicalKeyboardKey.keyB || k == LogicalKeyboardKey.period) {
      setState(() => _black = !_black);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: GestureDetector(
        onTap: () => _go(_slide + 1),
        onSecondaryTap: () => _go(_slide - 1),
        child: ColoredBox(
          color: Colors.black,
          child: LayoutBuilder(builder: (context, box) {
            final size = box.biggest * MediaQuery.devicePixelRatioOf(context);
            if (size != _size || _asked != _slide) {
              _size = size;
              _asked = _slide;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _ask(_slide);
                // The next one is ready before it is wanted.
                if (_slide + 1 < s.parts.length) Timer(const Duration(milliseconds: 100), () => _ask(_slide + 1));
              });
            }
            final picture = s.thumbnails[_slide];
            return Center(child: _black || picture == null ? const SizedBox.shrink() : RawImage(image: picture, fit: BoxFit.contain, width: box.maxWidth, height: box.maxHeight));
          }),
        ),
      ),
    );
  }
}
