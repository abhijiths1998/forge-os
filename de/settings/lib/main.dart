// Temper: every page edits ~/.config/forge/forge.toml through
// forge_bridge (hearth-comp and hearth-daemon apply changes at once), or acts
// on the live system through hearth-daemon (network, sound, power).

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import 'pages.dart';
import 'permissions.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  final model = SettingsModel();
  await model.load();
  // `temper bluetooth` or `temper --page bluetooth`.
  final i = args.indexOf('--page');
  final page = i >= 0 && i + 1 < args.length ? args[i + 1] : (args.isNotEmpty ? args.first : null);
  runApp(SettingsApp(model: model, initialPage: page));
}

/// The config being edited, the live system, and saving.
class SettingsModel extends ChangeNotifier {
  late Config config;
  /// Touchstone's side; it listens from when its page is first shown.
  final permissions = PermissionsModel();
  String? loadError;
  CompState? compState;
  DaemonState? system;
  ForgePalette palette = ForgePalette.current();
  Timer? _saveTimer;
  bool saved = true;
  /// The open page shows the daemon's state, which changes all the time.
  bool showsSystem = false;
  /// forge.toml couldn't be read: nothing is saved over it unless asked.
  bool broken = false;
  /// forge.toml as last read or written, to notice edits made elsewhere.
  String? _disk;
  StreamSubscription<FileSystemEvent>? _fileWatch;
  bool _closed = false;

  Future<void> load() async {
    await loadFile();
    listen();
  }

  /// Read forge.toml and keep up with it.
  Future<void> loadFile() async {
    await _read();
    _watchFile();
  }

  String? _text() {
    try {
      return File(configPath()).readAsStringSync();
    } catch (_) {
      return null;
    }
  }

  Future<void> _read() async {
    _disk = _text();
    config = await loadConfig();
    loadError = await configError();
    broken = loadError != null;
    saved = true;
    notifyListeners();
  }

  void _watchFile() {
    final dir = File(configPath()).parent;
    if (_fileWatch != null || !dir.existsSync()) return;
    _fileWatch = dir.watch().listen((_) {
      // Changes of our own that aren't saved yet come first, unless the file
      // is broken: then there is nothing of ours to write.
      final pending = !broken && (!saved || (_saveTimer?.isActive ?? false));
      if (!pending && _text() != _disk) _read();
    });
  }

  /// A save or a reply may still be on its way when the window closes.
  @override
  void notifyListeners() {
    if (!_closed) super.notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    _saveTimer?.cancel();
    _fileWatch?.cancel();
    permissions.dispose();
    super.dispose();
  }

  /// Live state from the compositor and the daemon, and the theme.
  void listen() {
    compEvents().listen((e) {
      switch (e) {
        case Event_Outputs():
        case Event_Workspaces():
          compRequest(req: const Request.compState()).then((r) {
            if (r case Reply_Comp(field0: final s)) {
              compState = s;
              notifyListeners();
            }
          }).catchError((_) {});
        default:
      }
    });
    daemonEvents().listen((e) {
      if (e case Event_Daemon(:final state)) {
        system = state;
        // A rebuild is a frame on screen: not for things nobody is shown.
        if (showsSystem) notifyListeners();
      }
    });
    final themeFile = ForgeTheme.currentFile;
    if (themeFile.parent.existsSync()) {
      themeFile.parent.watch().listen((ev) {
        if (ForgeTheme.isThemeChange(ev)) {
          palette = ForgePalette.current();
          notifyListeners();
        }
      });
    }
  }

  /// Something changed: save shortly after (typing in a field saves once).
  void changed() {
    saved = false;
    notifyListeners();
    _saveTimer?.cancel();
    if (!broken) _saveTimer = Timer(const Duration(milliseconds: 400), save);
  }

  /// The user asked for these settings to be on disk ("Overwrite with these
  /// settings"): a file that doesn't parse is put aside first.
  Future<void> save() async {
    if (await _write()) return;
    if (await _setAside()) await _write();
  }

  /// Save what changed. False if the file doesn't parse, so was left alone.
  Future<bool> _write() async {
    final before = _text();
    final handEdited = before != _disk;
    try {
      await saveConfig(config: config);
    } catch (e) {
      final unparsed = '$e'.contains("doesn't parse");
      broken = broken || unparsed;
      loadError = 'Couldn\'t save: $e';
      notifyListeners();
      return !unparsed;
    }
    // A change made meanwhile is still waiting for its own save.
    final pending = _saveTimer?.isActive ?? false;
    saved = !pending;
    broken = false;
    loadError = null;
    _watchFile();
    if (!handEdited) {
      _disk = _text();
    } else if (!pending) {
      // Someone else's edit was merged in: show it. (With a save still to
      // come, _disk stays old and that one reads it.)
      await _read();
    }
    notifyListeners();
    return true;
  }

  /// Keep the file that doesn't parse under a new name, then empty it where
  /// it is (a link stays a link). Nothing is touched if the copy fails.
  Future<bool> _setAside() async {
    final file = File(configPath());
    try {
      var name = '${file.path}.broken';
      for (var i = 1; FileSystemEntity.typeSync(name, followLinks: false) != FileSystemEntityType.notFound; i++) {
        name = '${file.path}.broken.$i';
      }
      final copy = File(name)..createSync(exclusive: true);
      try {
        file.copySync(copy.path);
      } catch (_) {
        copy.deleteSync();
        rethrow;
      }
      file.writeAsStringSync('');
      _disk = '';
      return true;
    } catch (e) {
      loadError = 'Couldn\'t keep a copy of the old file, so nothing was changed: $e';
      notifyListeners();
      return false;
    }
  }

  Future<void> resetAll() async {
    final fresh = await defaultConfig();
    // Asked for: replace whatever is there, after keeping a broken file.
    if (await configError() != null && !await _setAside()) return;
    config = fresh;
    broken = false;
    changed();
  }

  Future<void> daemon(Request r) async {
    try {
      await daemonRequest(req: r);
    } catch (_) {}
  }

  /// Like [daemon], but returns the error text (null when it worked).
  Future<String?> daemonResult(Request r) async {
    try {
      await daemonRequest(req: r);
      return null;
    } catch (e) {
      return e.toString().replaceFirst(RegExp(r'^\w*Exception:\s*'), '');
    }
  }

  Future<void> comp(Request r) async {
    try {
      await compRequest(req: r);
    } catch (_) {}
  }
}

class SettingsApp extends StatelessWidget {
  const SettingsApp({super.key, required this.model, this.initialPage});
  final SettingsModel model;
  final String? initialPage;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) => MaterialApp(
        title: 'Temper',
        debugShowCheckedModeBanner: false,
        theme: model.palette.materialTheme(),
        home: SettingsHome(model: model, initialPage: initialPage),
      ),
    );
  }
}

class SettingsHome extends StatefulWidget {
  const SettingsHome({super.key, required this.model, this.initialPage});
  final SettingsModel model;
  final String? initialPage;

  @override
  State<SettingsHome> createState() => _SettingsHomeState();
}

class _SettingsHomeState extends State<SettingsHome> {
  late int _page = () {
    final i = pages.indexWhere((p) => p.id == widget.initialPage);
    return i < 0 ? 0 : i;
  }();

  /// The page's head drags the window.
  Widget _head(SettingsModel m) {
    final p = m.palette;
    return SizedBox(height: 68, child: Stack(children: [
      const Positioned.fill(child: WindowDragArea()),
      Positioned.fill(child: Row(children: [
        Expanded(child: Text(pages[_page].title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: p.text))),
        // Updates and Firewall write nothing to forge.toml.
        if (!pages[_page].fills && pages[_page].id != 'updates' && pages[_page].id != 'firewall')
          AnimatedOpacity(
            opacity: m.saved ? 0.6 : 1,
            duration: const Duration(milliseconds: 200),
            child: Text(m.saved ? 'Saved · applies at once' : m.broken ? 'Not saved' : 'Saving…', style: TextStyle(color: p.dimText, fontSize: 12)),
          ),
      ])),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.model;
    final p = m.palette;
    m.showsSystem = const {'network', 'bluetooth', 'sound', 'power', 'about', 'focus'}.contains(pages[_page].id);
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) => Scaffold(
        backgroundColor: p.window,
        body: Row(
          children: [
            // A Material: the tiles paint their selection and hover on it.
            Material(
              color: p.sidebar,
              child: SizedBox(width: 212, child: Column(children: [
                SidebarHead(palette: p),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(11, 0, 11, 12),
                    children: [
                      for (final (i, page) in pages.indexed)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: ListTile(
                            dense: true,
                            visualDensity: const VisualDensity(vertical: -2),
                            horizontalTitleGap: 11,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 13),
                            selected: i == _page,
                            selectedTileColor: p.selected,
                            hoverColor: p.hover,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                            leading: Icon(page.icon, size: 18, color: i == _page ? p.text : p.dimText),
                            title: Text(page.title,
                                style: TextStyle(
                                    color: i == _page ? p.text : p.dimText,
                                    fontSize: 13.5,
                                    fontWeight: i == _page ? FontWeight.w700 : FontWeight.w500)),
                            onTap: () => setState(() => _page = i),
                          ),
                        ),
                    ],
                  ),
                ),
              ])),
            ),
            Expanded(
              child: Column(children: [
                if (m.loadError != null)
                  MaterialBanner(
                    content: Text('forge.toml: ${m.loadError}'),
                    actions: [TextButton(onPressed: m.save, child: const Text('Overwrite with these settings'))],
                  ),
                Expanded(
                  child: pages[_page].fills
                      ? Padding(
                          padding: const EdgeInsets.fromLTRB(26, 0, 26, 0),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            _head(m),
                            Expanded(child: pages[_page].build(m)),
                          ]),
                        )
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(26, 0, 26, 26),
                          children: [_head(m), pages[_page].build(m)],
                        ),
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}
