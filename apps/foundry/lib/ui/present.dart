// Presenting. With one screen the slides take all of it, and V (or Alt+F5)
// changes to the presenter view and back. With two, the slides go on the
// second in a window of their own and the presenter view stays on the first;
// S changes them over. Hidden slides are passed over.
import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/deck_session.dart';
import '../doc/session.dart';
import 'presenter_view.dart';
import 'show.dart';

const _window = MethodChannel('forge/window');

/// The runner's second window (linux/runner/screens.cc).
const _screens = MethodChannel('foundry/screens');

Future<void> present(BuildContext context, DocSession s, {int from = 0, bool presenter = false, ForgePalette? palette}) async {
  var monitors = 1;
  try {
    monitors = await _screens.invokeMethod<int>('count') ?? 1;
    await _window.invokeMethod<void>('fullscreen');
  } on MissingPluginException {
    // Tests.
  }
  // Out of a box being typed in, or its frame is drawn in the show.
  s.endTyping();
  // A show changes nothing: LibreOffice would count the copy made for it, and
  // the marks put away, as changes.
  final modified = s.modified;
  // No spelling marks on the screen people are watching.
  final spelling = s.isOn('.uno:SpellOnline');
  if (spelling) s.look('.uno:SpellOnline');
  // Nor the little tags where comments are.
  void comments(bool on) => s.look('.uno:ShowAnnotations', {'ShowAnnotations': ('boolean', on)});
  comments(false);
  final slides = await s.show();
  if (context.mounted) {
    await Navigator.of(context).push(PageRouteBuilder<void>(
        pageBuilder: (context, _, _) => _Presentation(
            palette: palette ?? ForgePalette.current(),
            make: (still, end) => Show(s, slides, from: from, still: still, onEnd: end),
            presenter: presenter,
            two: monitors > 1),
        transitionDuration: Duration.zero));
  }
  try {
    await _screens.invokeMethod<void>('close');
    await _window.invokeMethod<void>('unfullscreen');
  } on MissingPluginException {
    // Tests.
  }
  if (spelling) s.look('.uno:SpellOnline');
  comments(true);
  await s.settled();
  s.modified = modified;
  s.thumbnail();
}

class _Presentation extends StatefulWidget {
  const _Presentation({required this.palette, required this.make, required this.presenter, required this.two});

  final ForgePalette palette;
  final Show Function(bool still, VoidCallback end) make;
  final bool presenter, two;

  @override
  State<_Presentation> createState() => _PresentationState();
}

class _PresentationState extends State<_Presentation> with WidgetsBindingObserver {
  Show? _show;
  late bool _presenter;

  /// The second window's view, and its number while it is being made.
  FlutterView? _audience;
  int? _audienceId;
  final _time = Stopwatch()..start();
  final _focus = FocusNode();
  String _typed = '';
  bool _ended = false;

  @override
  void initState() {
    super.initState();
    _presenter = widget.presenter;
    WidgetsBinding.instance.addObserver(this);
    // Not through the focus: with two screens the keyboard may be on either
    // window.
    HardwareKeyboard.instance.addHandler(_key);
    _screens.setMethodCallHandler((call) async {
      // A screen unplugged, or the second window closed: the show comes back
      // to the one that is left.
      if (call.method != 'lost') return;
      await _closeAudience();
      // Taking a screen away can take the window out of full screen.
      await _window.invokeMethod<void>('fullscreen');
    });
    if (widget.two) _openAudience();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _show ??= widget.make(MediaQuery.disableAnimationsOf(context) || !widget.palette.motion, _end);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_key);
    _screens.setMethodCallHandler(null);
    _show?.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _end() {
    if (_ended || !mounted) return;
    _ended = true;
    // The second window's view goes before the window does (present()).
    setState(() {
      _audience = null;
      _audienceId = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.pop(context);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _openAudience() async {
    try {
      _audienceId = await _screens.invokeMethod<int>('open');
      _findView();
    } on MissingPluginException {
      // Tests.
    } on PlatformException {
      // No second window: the show is on one screen.
    }
  }

  void _findView() {
    final id = _audienceId;
    if (id == null || !mounted) return;
    final view = WidgetsBinding.instance.platformDispatcher.views.where((v) => v.viewId == id).firstOrNull;
    if (view != _audience) setState(() => _audience = view);
  }

  @override
  void didChangeMetrics() => _findView();

  Future<void> _closeAudience() async {
    if (_audienceId == null) return;
    setState(() {
      _audience = null;
      _audienceId = null;
      _presenter = false;
    });
    await WidgetsBinding.instance.endOfFrame;
    await _screens.invokeMethod<void>('close');
  }

  void _swap() => _screens.invokeMethod<void>('swap');

  bool _key(KeyEvent e) {
    if (e is! KeyDownEvent || _ended) return true;
    final show = _show!, k = e.logicalKey;
    final alt = HardwareKeyboard.instance.isAltPressed;
    final digit = e.character != null && RegExp(r'^\d$').hasMatch(e.character!);
    if (digit) {
      _typed += e.character!;
    } else if (k == LogicalKeyboardKey.enter && _typed.isNotEmpty) {
      show.go((int.parse(_typed) - 1).clamp(0, show.session.parts.length - 1));
      _typed = '';
    } else if (k == LogicalKeyboardKey.escape) {
      _end();
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.keyN) {
      show.forward();
    } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.backspace || k == LogicalKeyboardKey.keyP) {
      show.back();
    } else if (k == LogicalKeyboardKey.home) {
      show.go(0);
    } else if (k == LogicalKeyboardKey.end) {
      show.go(show.session.parts.length - 1);
    } else if (k == LogicalKeyboardKey.keyB || k == LogicalKeyboardKey.period) {
      show.blank();
    } else if (k == LogicalKeyboardKey.keyV || (alt && k == LogicalKeyboardKey.f5)) {
      if (_audienceId == null) setState(() => _presenter = !_presenter);
    } else if (alt && k == LogicalKeyboardKey.keyP) {
      final media = show.info(show.slide).media;
      if (media.isNotEmpty) show.play(media.first);
    } else if (k == LogicalKeyboardKey.keyS) {
      if (_audienceId != null) _swap();
    }
    return true;
  }

  Widget _slides() => GestureDetector(
        onSecondaryTap: _show!.back,
        child: Stage(show: _show!),
      );

  @override
  Widget build(BuildContext context) {
    final two = _audienceId != null;
    final audience = _audience;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      // Its buttons never take the keyboard from the show.
      descendantsAreFocusable: false,
      // Nothing under the show answers to a key.
      onKeyEvent: (_, _) => KeyEventResult.handled,
      child: ViewAnchor(
        view: audience == null ? null : View(view: audience, child: _slides()),
        child: two || _presenter
            ? PresenterView(
                palette: widget.palette,
                show: _show!,
                started: _time,
                onRestart: _time.reset,
                onSwap: two ? _swap : null,
                onSlidesOnly: two ? null : () => setState(() => _presenter = false))
            : _slides(),
      ),
    );
  }
}
