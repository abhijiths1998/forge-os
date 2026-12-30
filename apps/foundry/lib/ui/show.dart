// A running slide show: which slide is up, and the slides drawn by the engine
// at the screen's size with their transitions. Both the slide show and the
// presenter view look at the same one.
import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../doc/fidelity.dart';
import '../doc/media.dart';
import '../doc/session.dart';
import '../doc/transitions.dart';
import 'transition_paint.dart';

class Show extends ChangeNotifier {
  Show(this.session, this.slides, {int from = 0, this.still = false, required this.onEnd}) {
    slide = visible(from, 1).clamp(0, max(0, session.parts.length - 1));
    before = slide;
    session.addListener(_changedDocument);
    _arm();
  }

  final DocSession session;
  final List<SlideInfo> slides;

  /// Nothing moves: reduced motion, or animations turned off.
  final bool still;
  final VoidCallback onEnd;

  int slide = 0, before = 0;
  bool black = false;

  /// What is being played, and a number that changes each time one starts.
  Transition? playing;
  int played = 0;
  Timer? _advance;
  int _width = 0;
  final _random = Random();

  /// The slides as drawn for the screen, kept here: the editor's small
  /// pictures take their place in the session whenever it redraws them.
  final _full = <int, ui.Image>{};
  void _changedDocument() {
    for (final i in [slide, next]) {
      final now = session.thumbnails[i];
      if (now != null && now.width >= _width && _width > 0 && _full[i]?.width != now.width) {
        _full[i]?.dispose();
        _full[i] = now.clone();
      }
    }
    notifyListeners();
  }

  ui.Image? picture(int i) => _full[i] ?? session.thumbnails[i];

  MediaPlayer? _player;
  SlideMedia? playingMedia;

  /// The video's picture as it plays.
  ui.Image? frame;

  /// Plays [m], or stops it if it is playing.
  void play(SlideMedia m) {
    final was = playingMedia;
    stopMedia();
    if (was == m) return;
    final aspect = session.width / session.height;
    final w = (m.width * 1280).clamp(160, 1280).round() ~/ 2 * 2;
    final h = (w * m.height / (m.width * aspect)).clamp(90, 1080).round() ~/ 2 * 2;
    final player = MediaPlayer(m, session.recovery.directory, width: w, height: h, onEnd: stopMedia, onFrame: (pixels) {
      ui.decodeImageFromPixels(pixels, w, h, ui.PixelFormat.rgba8888, (image) {
        if (_closed || playingMedia != m) return image.dispose();
        frame = image;
        notifyListeners();
      });
    });
    _player = player;
    playingMedia = m;
    player.start();
    notifyListeners();
  }

  void stopMedia() {
    if (_player == null) return;
    _player!.stop();
    _player = null;
    playingMedia = null;
    frame = null;
    if (!_closed) notifyListeners();
  }

  bool _closed = false;

  SlideInfo info(int i) => i < slides.length ? slides[i] : const SlideInfo();

  /// The next slide that is not hidden, going [step] from [i].
  int visible(int i, int step) {
    while (i >= 0 && i < session.parts.length && info(i).hidden) {
      i += step;
    }
    return i;
  }

  /// The slide after this one; the number of slides if this is the last.
  int get next => visible(slide + 1, 1);

  void go(int to) {
    to = visible(max(0, to), to < slide ? -1 : 1);
    if (to < 0) return;
    if (to >= session.parts.length) {
      onEnd();
      return;
    }
    final t = session.deck?.of(session.parts, to);
    stopMedia();
    // Played going forward, as PowerPoint does.
    playing = to > slide && !still && t != null ? playable(t, _random) : null;
    before = slide;
    slide = to;
    black = false;
    played++;
    _ask();
    _arm();
    notifyListeners();
  }

  void forward() => go(slide + 1);
  void back() => go(slide - 1);

  /// A click on a video or sound plays it; elsewhere it moves on, unless the
  /// file says it must not. [at] is where, as parts of the slide.
  void click([Offset? at]) {
    if (at != null && !black) {
      for (final m in info(slide).media) {
        if (m.holds(at.dx, at.dy)) return play(m);
      }
    }
    if (session.deck?.of(session.parts, slide)?.onClick ?? true) forward();
  }

  void blank() {
    black = !black;
    notifyListeners();
  }

  /// "Advance after", where the file has it.
  void _arm() {
    _advance?.cancel();
    final t = session.deck?.of(session.parts, slide);
    if (t?.advanceAfter != null && next < session.parts.length) {
      _advance = Timer(Duration(milliseconds: t!.advanceAfter!) + (still ? Duration.zero : t.time), forward);
    }
  }

  /// The size of the screen the slides are on, in pixels.
  void screen(Size size) {
    if (size.isEmpty || session.width <= 0) return;
    final aspect = session.width / session.height;
    final width = min(size.width, size.height * aspect).round();
    if (width == _width) return;
    _width = width;
    _ask();
  }

  void _ask() {
    if (_width <= 0 || session.width <= 0) return;
    final height = (_width * session.height / session.width).round();
    void thumb(int i) {
      if (i >= 0 && i < session.parts.length) session.engine.send(['thumb', i, _width, height]);
    }

    thumb(slide);
    // The next one is ready before it is wanted.
    thumb(next);
  }

  @override
  void dispose() {
    _advance?.cancel();
    _closed = true;
    stopMedia();
    session.removeListener(_changedDocument);
    for (final i in _full.values) {
      i.dispose();
    }
    super.dispose();
  }
}

/// The slide that is up, over the whole of wherever it is put.
class Stage extends StatefulWidget {
  const Stage({super.key, required this.show, this.leads = true});

  final Show show;

  /// The screen the audience sees: the slides are drawn to its size.
  final bool leads;

  @override
  State<Stage> createState() => _StageState();
}

class _StageState extends State<Stage> with SingleTickerProviderStateMixin {
  late final _play = AnimationController(vsync: this, value: 1);
  late int _seen;

  @override
  void initState() {
    super.initState();
    _seen = widget.show.played;
    widget.show.addListener(_changed);
  }

  @override
  void dispose() {
    widget.show.removeListener(_changed);
    _play.dispose();
    super.dispose();
  }

  void _changed() {
    final show = widget.show;
    if (show.played != _seen) {
      _seen = show.played;
      final t = show.playing;
      if (t == null || (t.effect == 'cut' && t.options['thruBlk'] == null)) {
        _play.value = 1;
      } else {
        _play
          ..duration = t.time
          ..forward(from: 0);
      }
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final show = widget.show;
    return LayoutBuilder(builder: (context, box) {
      if (widget.leads) {
        final size = box.biggest * MediaQuery.devicePixelRatioOf(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) show.screen(size);
        });
      }
      final now = show.picture(show.slide);
      // Black is what a projector shows of nothing: not the theme's colour.
      if (show.black || now == null) return const ColoredBox(color: Colors.black, child: SizedBox.expand());
      final painter = TransitionPainter(from: show.picture(show.before), to: now, transition: show.playing, progress: _play);
      final slide = painter.place(box.biggest);
      final m = show.playingMedia, frame = show.frame;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (tap) {
          final at = tap.localPosition - slide.topLeft;
          show.click(Offset(at.dx / slide.width, at.dy / slide.height));
        },
        child: Stack(children: [
          CustomPaint(size: box.biggest, painter: painter),
          if (m != null && frame != null)
            Positioned(
              left: slide.left + m.left * slide.width,
              top: slide.top + m.top * slide.height,
              width: m.width * slide.width,
              height: m.height * slide.height,
              child: RawImage(image: frame, fit: BoxFit.fill),
            ),
        ]),
      );
    });
  }
}
