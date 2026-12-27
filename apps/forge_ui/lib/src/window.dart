// A Forge window's own chrome: the three dots at the top left (the ones
// hearth-comp draws for every other window, see de/crates/hearth-comp/src/deco.rs)
// and the places that drag it. The runner moves and closes the window
// (linux/forge_titlebar.h).
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'palette.dart';

const _chrome = MethodChannel('forge/chrome');

/// Asks the runner: startDrag, close, minimize or toggleMaximize.
Future<void> windowChrome(String method) async {
  try {
    await _chrome.invokeMethod<void>(method);
  } on MissingPluginException {
    // Tests, or a runner without the channel.
  }
}

const _dot = 12.0, _pitch = 21.0, _hit = 28.0;

/// Close (in the accent), minimise and maximise: plain dots whose symbols show
/// while the pointer is over them. Neighbours split the gap between them, so
/// each is 28 px high and at least 21 wide.
class WindowDots extends StatefulWidget {
  const WindowDots({super.key, required this.palette, this.onClose});

  /// Where the first dot's centre is, from this widget's top left.
  static const firstCentre = Offset(_hit / 2, _hit / 2);

  final ForgePalette palette;

  /// Instead of closing the window.
  final VoidCallback? onClose;

  @override
  State<WindowDots> createState() => _WindowDotsState();
}

class _WindowDotsState extends State<WindowDots> with WidgetsBindingObserver {
  bool _hover = false;
  bool _focused = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _focused = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _focused = state == AppLifecycleState.resumed);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final dark = p.theme.dark;
    // The mockup's white at 55 % all but vanishes on light glass: the light
    // theme takes a little of the ink instead, so the dots can be found.
    final faint = dark ? Colors.white.withValues(alpha: 0.18) : p.text.withValues(alpha: 0.2);
    Widget dot(int i, String label, IconData symbol, VoidCallback onTap) {
      final close = i == 0;
      var fill = close ? p.accent : faint;
      if (!_focused && !_hover) fill = fill.withValues(alpha: fill.a * (close ? 0.5 : 0.7));
      final left = i == 0 ? _hit / 2 : _pitch / 2;
      final right = i == 2 ? _hit / 2 : _pitch / 2;
      return Positioned(
        left: _hit / 2 + i * _pitch - left,
        width: left + right,
        top: 0,
        bottom: 0,
        child: Semantics(
          button: true,
          label: label,
          child: GestureDetector(
            key: ValueKey('window-$label'),
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Stack(children: [
              Positioned(
                left: left - _dot / 2,
                top: (_hit - _dot) / 2,
                width: _dot,
                height: _dot,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
                  child: _hover
                      ? Icon(symbol, size: 9, color: close ? p.onAccent : p.text)
                      : null,
                ),
              ),
            ]),
          ),
        ),
      );
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: SizedBox(
        width: _hit + 2 * _pitch,
        height: _hit,
        child: Stack(children: [
          dot(0, 'Close', Icons.close, widget.onClose ?? () => windowChrome('close')),
          dot(1, 'Minimise', Icons.remove, () => windowChrome('minimize')),
          dot(2, 'Maximise', Icons.add, () => windowChrome('toggleMaximize')),
        ]),
      ),
    );
  }
}

/// Drags the window when pressed and moved where nothing else takes the
/// pointer; a double click maximises. Put it behind a header's controls
/// (it fills what it is given), so their taps aren't held back.
class WindowDragArea extends StatefulWidget {
  const WindowDragArea({super.key, this.child});

  final Widget? child;

  @override
  State<WindowDragArea> createState() => _WindowDragAreaState();
}

class _WindowDragAreaState extends State<WindowDragArea> {
  DateTime? _lastDown;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => windowChrome('startDrag'),
      onTapDown: (_) {
        final now = DateTime.now();
        final double = _lastDown != null && now.difference(_lastDown!) < kDoubleTapTimeout;
        _lastDown = double ? null : now;
        if (double) windowChrome('toggleMaximize');
      },
      child: widget.child ?? const SizedBox.expand(),
    );
  }
}

/// The title bar of a window without a sidebar: the dots, the title in the
/// middle, and [trailing] at the right.
class WindowBar extends StatelessWidget {
  const WindowBar({super.key, required this.palette, this.title, this.onClose, this.trailing = const []});

  static const height = 40.0;

  final ForgePalette palette;
  final String? title;
  final VoidCallback? onClose;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Stack(children: [
        const Positioned.fill(child: WindowDragArea()),
        if (title != null)
          Positioned.fill(
            child: IgnorePointer(
              child: Center(
                child: Text(title!,
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w500, color: palette.dimText)),
              ),
            ),
          ),
        Positioned(
          left: 28 - WindowDots.firstCentre.dx,
          top: (height - 28) / 2,
          child: WindowDots(palette: palette, onClose: onClose),
        ),
        Positioned(right: 8, top: 0, bottom: 0, child: Row(children: trailing)),
      ]),
    );
  }
}

/// The head of a window's sidebar: the dots, in a row that drags the window.
class SidebarHead extends StatelessWidget {
  const SidebarHead({super.key, required this.palette});

  final ForgePalette palette;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 52,
        child: Stack(children: [
          const Positioned.fill(child: WindowDragArea()),
          Positioned(left: 28 - WindowDots.firstCentre.dx, top: 26 - WindowDots.firstCentre.dy, child: WindowDots(palette: palette)),
        ]),
      );
}
