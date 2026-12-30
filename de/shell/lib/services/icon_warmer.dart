// The app icons are read, measured and parsed a little at a time once the
// shell is up, so that the first opening of the app launcher does not pay for
// all of them at once. One icon at a time with a rest between; nothing is
// drawn, so an idle desktop still draws no frames.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../surfaces/app_launcher.dart' show AppGridLayout;
import '../widgets/common.dart';
import 'pictures.dart';
import 'shell_state.dart';

class IconWarmer {
  IconWarmer(this.state);
  final ShellState state;

  /// After the shell's own first pictures; then between one icon and the next.
  static const delay = Duration(seconds: 2), rest = Duration(milliseconds: 30);

  Object? _of;
  Timer? _timer;
  int _round = 0;

  void start() {
    state.addListener(_check);
    _check();
  }

  void stop() {
    state.removeListener(_check);
    _timer?.cancel();
    _round++;
    _of = null;
  }

  /// Again when the apps or their icons have changed.
  void _check() {
    final of = (identityHashCode(state.apps), iconGeneration);
    if (state.apps.isEmpty || of == _of) return;
    _of = of;
    _timer?.cancel();
    final round = ++_round;
    final paths = {for (final a in state.apps) a.iconPath}.toList();
    // flutter_svg keeps 100: room for every app's and the shell's own.
    if (svg.cache.maximumSize < paths.length + 100) svg.cache.maximumSize = paths.length + 100;
    _timer = Timer(delay, () => _next(round, paths, 0));
  }

  Future<void> _next(int round, List<String> paths, int i) async {
    if (round != _round || i >= paths.length) return;
    try {
      await warm(paths[i]);
    } catch (e) {
      debugPrint('icon ${paths[i]}: $e');
    }
    if (round == _round) _timer = Timer(rest, () => _next(round, paths, i + 1));
  }

  /// What the launcher will ask of one icon.
  static Future<void> warm(String path) async {
    if (path.endsWith('.svg')) {
      final text = await svgText(path);
      if (text == null) return;
      await AppTile.look(path);
      // The key SvgPicture.string looks under.
      await SvgStringLoader(text).loadBytes(null);
    } else if (path.endsWith('.png')) {
      final full = await AppTile.look(path);
      final view = WidgetsBinding.instance.platformDispatcher.views
          .reduce((a, b) => a.physicalSize.width * a.physicalSize.height >= b.physicalSize.width * b.physicalSize.height ? a : b);
      final ratio = view.devicePixelRatio;
      final size = AppGridLayout(view.physicalSize / ratio).icon * (full ? 1 : 0.7);
      await _decode(PictureFile(path, side: (size * ratio).round(), generation: iconGeneration));
    }
  }

  /// Into Flutter's image cache.
  static Future<void> _decode(ImageProvider picture) {
    final done = Completer<void>();
    final stream = picture.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    void finish() {
      if (done.isCompleted) return;
      done.complete();
      stream.removeListener(listener);
    }

    listener = ImageStreamListener((image, _) {
      image.dispose();
      finish();
    }, onError: (_, _) => finish());
    stream.addListener(listener);
    return done.future;
  }
}
