// Presenting: each slide drawn by the engine at the screen's size, over the
// whole screen. With a second screen the slides go there is chosen by the
// window moving. A slide's transition is played: a cut at once, any other as a
// fade. Hidden slides are passed over. Notes are not shown.
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../doc/fidelity.dart';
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
  final slides = await s.show();
  if (context.mounted) {
    await Navigator.of(context).push(PageRouteBuilder<void>(pageBuilder: (context, _, _) => _Show(session: s, from: from, slides: slides), transitionDuration: Duration.zero));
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
  const _Show({required this.session, required this.from, required this.slides});

  final DocSession session;
  final int from;
  final List<SlideInfo> slides;

  @override
  State<_Show> createState() => _ShowState();
}

class _ShowState extends State<_Show> {
  late int _slide = _visible(widget.from, 1).clamp(0, max(0, s.parts.length - 1));
  bool _black = false;
  final _focus = FocusNode();
  String _typed = '';
  int? _asked;
  Size _size = Size.zero;
  Duration _fade = Duration.zero;
  int _before = 0;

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

  SlideInfo _info(int i) => i < widget.slides.length ? widget.slides[i] : const SlideInfo();

  /// The next slide that is not hidden, going [step] from [i].
  int _visible(int i, int step) {
    while (i >= 0 && i < s.parts.length && _info(i).hidden) {
      i += step;
    }
    return i;
  }

  void _go(int to) {
    to = _visible(max(0, to), to < _slide ? -1 : 1);
    if (to < 0) return;
    if (to >= s.parts.length) {
      Navigator.pop(context);
      return;
    }
    final info = _info(to);
    setState(() {
      // Played going forward, as PowerPoint does; not for reduced motion.
      _fade = to > _slide && info.transition != null && info.transition != 'cut' && !MediaQuery.disableAnimationsOf(context) ? info.time : Duration.zero;
      _before = _slide;
      _slide = to;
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
                final next = _visible(_slide + 1, 1);
                if (next < s.parts.length) Timer(const Duration(milliseconds: 100), () => _ask(next));
              });
            }
            Widget? picture(int slide) {
              final image = s.thumbnails[slide];
              return image == null ? null : Center(child: RawImage(image: image, fit: BoxFit.contain, width: box.maxWidth, height: box.maxHeight));
            }

            if (_black) return const SizedBox.expand();
            final now = picture(_slide);
            if (now == null) return const SizedBox.expand();
            return Stack(fit: StackFit.expand, children: [
              // The slide before stays whole underneath while this one comes.
              if (_fade > Duration.zero) ?picture(_before),
              TweenAnimationBuilder<double>(
                key: ValueKey(_slide),
                tween: Tween(begin: _fade > Duration.zero ? 0 : 1, end: 1),
                duration: _fade,
                builder: (context, opacity, child) => Opacity(opacity: opacity, child: child),
                child: now,
              ),
            ]);
          }),
        ),
      ),
    );
  }
}
