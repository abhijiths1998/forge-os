// The now-playing card above the dock (.mus .np): there only while something
// plays, on its own "forge-playing" surface with hearth-comp's regular glass.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/pictures.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';

const playingWidth = 400.0, playingHeight = 82.0, playingBottom = 122.0;

class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key});

  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying> {
  static const _surfaces = MethodChannel('forge/surfaces');

  /// Paused from the card itself: it stays, so it can be resumed.
  bool _held = false;
  bool? _shown;
  void _surface(bool visible) {
    if (visible == _shown) return;
    _shown = visible;
    _surfaces.invokeMethod('playing', {'visible': visible, 'width': playingWidth.round(), 'height': playingHeight.round(), 'bottom': playingBottom.round()}).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final m = s.system?.media;
    if (m == null || m.playing) _held = false;
    final visible = m != null && !s.locked && (m.playing || _held);
    WidgetsBinding.instance.addPostFrameCallback((_) => _surface(visible));

    // Not yet (or no longer) the card's size.
    if (!visible || MediaQuery.sizeOf(context).width < 200) return const SizedBox.expand();

    return Material(
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: PlayingRow(m: m, style: StillWater.of(s.palette), onPlayPause: () => _held = m.playing),
      ),
    );
  }
}

/// Art, title and artist, how far in, and the three controls (s.css .np):
/// also quick settings' and the notification centre's.
class PlayingRow extends StatefulWidget {
  const PlayingRow({super.key, required this.m, required this.style, this.onPlayPause});
  final Media m;
  final StillWater style;
  final VoidCallback? onPlayPause;

  @override
  State<PlayingRow> createState() => _PlayingRowState();
}

class _PlayingRowState extends State<PlayingRow> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final m = widget.m;
    final style = widget.style;
    // The bar creeps along: a redraw every two seconds, only while playing.
    if (m.playing && m.lengthMs > BigInt.zero) {
      _tick ??= Timer.periodic(const Duration(seconds: 2), (_) => setState(() {}));
    } else {
      _tick?.cancel();
      _tick = null;
    }
    final art = artPath(m.artUrl);
    final length = m.lengthMs.toInt();
    final position = m.positionMs.toInt() + (m.playing ? DateTime.now().difference(s.mediaAt).inMilliseconds : 0);
    Widget button(String key, String icon, double size, MediaAction action, {VoidCallback? before}) => GestureDetector(
          key: ValueKey(key),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            before?.call();
            s.daemon(Request.media(action: action));
          },
          child: MouseRegion(cursor: SystemMouseCursors.click, child: LineIcon(icon, size: size, color: style.ink)),
        );
    Widget line(String text, TextStyle style) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);

    return Row(children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: SizedBox.square(
          dimension: 58,
          // hearth-daemon's own copy, or nothing.
          child: inDaemonFolder(art)
              ? Picture(art, size: 58, within: daemonFolder(), fallback: ColoredBox(color: style.selected, child: Center(child: LineIcon('music-2', size: 24, color: style.ink))))
              : ColoredBox(color: style.selected, child: Center(child: LineIcon('music-2', size: 24, color: style.ink))),
        ),
      ),
      const SizedBox(width: 14),
      Expanded(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          line(m.title.isEmpty ? m.player : m.title, style.strong),
          line(m.artist.isEmpty ? m.player : m.artist, style.small),
          const SizedBox(height: 9),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: SizedBox(
              height: 4,
              child: ColoredBox(
                color: style.selected,
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: length <= 0 ? 0 : (position / length).clamp(0.0, 1.0),
                  child: ColoredBox(color: style.ink),
                ),
              ),
            ),
          ),
        ]),
      ),
      const SizedBox(width: 14),
      button('previous', 'skip-back', 18, MediaAction.previous),
      const SizedBox(width: 10),
      button('play', m.playing ? 'pause' : 'play', 24, MediaAction.playPause, before: widget.onPlayPause),
      const SizedBox(width: 10),
      button('next', 'skip-forward', 18, MediaAction.next),
    ]);
  }
}
