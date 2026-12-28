// Touchstone, as the shell knows it: the questions waiting for an answer and
// what is in use. All of it comes from the broker's events (nothing polls),
// and all of it goes when the broker does.

import 'package:flutter/foundation.dart';
import 'package:forge_bridge/forge_bridge.dart';

import 'access_words.dart';

/// One app and everything it is using.
/// `ending`: taken back, but still running until the app is closed.
typedef AppUse = ({String app, String name, List<String> permissions, List<String> ending});

/// What "Stop" did, in words.
typedef Said = ({String title, String body});

class Access extends ChangeNotifier {
  Access._();
  static final Access instance = Access._();

  final List<AccessQuestion> _queue = [];
  List<AccessUse> _uses = const [];
  Map<String, AccessApp> apps = const {};
  Said? said;
  bool _locked = false;

  /// Windows and screens a picker offered that are gone since.
  final Set<String> gone = {};
  bool _shareFailed = false;

  /// True once after a share that could not be offered.
  bool takeShareFailed() {
    final failed = _shareFailed;
    _shareFailed = false;
    return failed;
  }

  /// The one question on screen; none while the screen is locked.
  AccessQuestion? get shown => _locked || _queue.isEmpty ? null : _queue.first;

  set locked(bool value) {
    if (value == _locked) return;
    _locked = value;
    notifyListeners();
  }

  bool get inUse => _uses.isNotEmpty;

  List<AppUse> get byApp {
    final out = <AppUse>[];
    for (final u in _uses) {
      final at = out.indexWhere((a) => a.app == u.app);
      if (at < 0) out.add((app: u.app, name: u.name, permissions: [], ending: []));
      final use = at < 0 ? out.last : out[at];
      (u.ending ? use.ending : use.permissions).add(u.permission);
    }
    return out;
  }

  /// Everything in use, in one line: for surfaces to see whether it changed.
  String get useKey => [for (final u in _uses) '${u.app} ${u.name} ${u.permission} ${u.ending}'].join('\n');

  /// What the dot says beside itself.
  String get pillText {
    final all = byApp;
    if (all.isEmpty) return '';
    if (all.length > 1) return '${all.length} apps have access';
    final p = [...all.single.permissions, ...all.single.ending];
    return p.length == 1 ? pillWords(p.single) : joinWords([for (final x in p) useWords(x)]);
  }

  void apply(AccessEvent e) {
    switch (e.kind) {
      case AccessKind.ask:
        final q = e.question;
        if (q == null) return;
        final at = _queue.indexWhere((x) => x.id == q.id);
        if (at < 0) {
          _queue.add(q);
        } else {
          _queue[at] = q;
        }
      case AccessKind.withdrawn:
        final before = _queue.length;
        _queue.removeWhere((q) => q.id == e.withdrawn);
        if (before == _queue.length) return;
      case AccessKind.inUse:
        final was = useKey;
        _uses = e.uses;
        // Nothing new is nothing to draw.
        if (useKey == was) return;
      case AccessKind.sourceGone:
        if (!_queue.any((q) => q.pick.any((s) => s.id == e.source))) return;
        gone.add(e.source);
      case AccessKind.shareFailed:
        _shareFailed = true;
      case AccessKind.gone:
        gone.clear();
        if (_queue.isEmpty && _uses.isEmpty && said == null) return;
        _queue.clear();
        _uses = const [];
        said = null;
    }
    notifyListeners();
  }

  /// Apps being stopped: the broker waits a moment to hear it is over.
  final Set<String> stopping = {};

  /// Which apps can't be held back.
  Future<void> refreshApps() async {
    try {
      final all = await accessApps();
      apps = {for (final a in all) a.app: a};
      notifyListeners();
    } catch (e) {
      debugPrint('touchstone: $e');
    }
  }

  /// The person's answer (`allow` null: don't). False if the broker didn't
  /// take it, and then the question stays.
  Future<bool> answer(AccessQuestion q, AccessTerm? allow) async {
    try {
      await accessAnswer(question: q.id, nonce: q.nonce, allow: allow);
    } catch (e) {
      debugPrint('touchstone: $e');
      return false;
    }
    _queue.removeWhere((x) => x.id == q.id);
    notifyListeners();
    return true;
  }

  /// The one window or screen the person chose to share; refusing is
  /// [answer] with null.
  Future<bool> choose(AccessQuestion q, String source) async {
    try {
      await accessChoose(question: q.id, nonce: q.nonce, source: source);
    } catch (e) {
      debugPrint('touchstone: $e');
      return false;
    }
    _queue.removeWhere((x) => x.id == q.id);
    notifyListeners();
    return true;
  }

  /// Takes back everything the app is using, and says truthfully what that
  /// did.
  Future<void> stop(AppUse use) async {
    if (!stopping.add(use.app)) return;
    said = null;
    notifyListeners();
    await refreshApps();
    final name = use.name;
    var worst = AccessEffect.now;
    var failed = false;
    // All at once: each may wait for its own gate.
    await Future.wait([
      for (final p in [...use.permissions])
        () async {
          try {
            final effect = await accessStop(app: use.app, permission: p);
            if (effect.index > worst.index) worst = effect;
          } catch (e) {
            debugPrint('touchstone: $e');
            failed = true;
          }
        }(),
    ]);
    stopping.remove(use.app);
    if (failed) {
      said = (title: "Couldn't stop $name", body: 'It may still have access. Close it to be sure.');
    } else if (apps[use.app]?.full ?? false) {
      said = (title: '$name has full access', body: "Stop can't hold it back. Close it to be sure.");
    } else {
      said = switch (worst) {
        AccessEffect.now => (title: "$name can't use that any more", body: 'It has to ask again.'),
        AccessEffect.openFilesStay => (
            title: 'Taken back from $name',
            body: 'Files it already has open stay open until you close it.',
          ),
        AccessEffect.needsRestart => (title: 'Not stopped yet', body: 'Close and reopen $name to finish.'),
      };
    }
    notifyListeners();
  }

  void dismiss() {
    if (said == null) return;
    said = null;
    notifyListeners();
  }

  @visibleForTesting
  void reset() {
    _queue.clear();
    _uses = const [];
    apps = const {};
    stopping.clear();
    said = null;
    _locked = false;
    gone.clear();
    _shareFailed = false;
  }
}
