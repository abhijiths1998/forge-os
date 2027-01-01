// Foundry: Forge OS's office suite. Typecast (documents), Lattice (sheets)
// and Showpiece (slides) are one shell around LibreOffice's engine, one boxed
// engine process per open document.
//   foundry [--text|--sheet|--slides] [--new] [file…]
import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'doc/deck.dart';
import 'doc/deck_session.dart';
import 'doc/fidelity.dart';
import 'doc/files.dart';
import 'doc/keys.dart';
import 'doc/session.dart';
import 'doc/sheet_uno.dart';
import 'doc/sheet_paste.dart';
import 'doc/sheet_ops.dart';
import 'engine/engine.dart';
import 'ui/entry_box.dart';
import 'ui/headings.dart';
import 'ui/keyboard.dart';
import 'ui/notes_pane.dart';
import 'ui/actions.dart';
import 'doc/author.dart';
import 'doc/language.dart';
import 'ui/author.dart';
import 'ui/object_tools.dart';
import 'ui/spelling.dart';
import 'ui/dialogs.dart';
import 'ui/doc_view.dart';
import 'ui/file_picker.dart';
import 'ui/panels.dart';
import 'ui/present.dart';
import 'ui/print.dart';
import 'ui/sheet_headers.dart';
import 'ui/sheet_panels.dart';
import 'ui/sheet_tools.dart';
import 'ui/start.dart';
import 'ui/templates.dart';
import 'ui/transition_panel.dart';

Future<void> main(List<String> args) async {
  // Before there is a window: a launch that only asks for what another window
  // holds ends here.
  if (await shownElsewhere(args)) exit(0);
  runApp(FoundryApp(args: args));
}

/// A file named on the command line.
String _argumentPath(String a) => a.startsWith('file://') ? Uri.parse(a).toFilePath() : File(a).absolute.path;

/// Whether the Foundry window holding [path] has been brought forward.
Future<bool> _showHolder(String path) async {
  final holder = FileLock.holder(path)?.foundry;
  return holder != null && await Windows.show(holder, realPath(path));
}

/// True if every file asked for is open in another window, now in front.
Future<bool> shownElsewhere(List<String> args) async {
  final files = [for (final a in args) if (!a.startsWith('--')) _argumentPath(a)];
  if (files.isEmpty) return false;
  for (final f in files) {
    if (!await _showHolder(f)) return false;
  }
  return true;
}

class Tab {
  Tab(this.session);
  final DocSession session;
  final view = ViewState();
}

class FoundryApp extends StatefulWidget {
  const FoundryApp({super.key, this.args = const [], this.engine});

  final List<String> args;
  final EngineSpec? engine;

  @override
  State<FoundryApp> createState() => _FoundryAppState();
}

class _FoundryAppState extends State<FoundryApp> {
  static const _window = MethodChannel('forge/window');

  late final EngineSpec _engine = widget.engine ?? EngineSpec.find();
  ForgePalette _p = ForgePalette.current();
  final _navigator = GlobalKey<NavigatorState>();
  final _pageFocus = FocusNode(debugLabel: 'page');
  final _panelFocus = FocusNode(debugLabel: 'transitions');
  final _notesFocus = FocusNode(debugLabel: 'notes');

  /// The window's parts, in the order F6 goes round them.
  late final _parts = {for (final p in ['page', 'ribbon', 'slides', 'headings', 'panel', 'notes', 'status']) p: p == 'notes' ? _notesFocus : FocusNode(debugLabel: p)};
  final _tabFocus = <String, FocusNode>{};
  final _toolsFocus = FocusNode(debugLabel: 'tools');
  bool _altAlone = false;
  // Alt+Tab: the window goes, and Alt's being let go is not ours.
  late final _away = AppLifecycleListener(onInactive: () => _altAlone = false);
  final _tabs = <Tab>[];
  int _active = -1; // the start screen
  DocKind? _only;
  List<String> _recent = [];
  List<Recovery> _recovered = [];
  String _group = 'Home';
  bool _find = false, _replace = false, _review = false;

  /// What a small window has folded away until asked for: the ribbon's
  /// buttons, the list of slides and the speaker's notes.
  bool _ribbonOpen = false, _slidesOpen = false, _notesOpen = false;

  /// Under this height the document is given the room the ribbon and the
  /// panels would take; under this width the panels lie over it.
  static const _low = 680.0, _narrow = 1100.0;
  String? _busy;
  Timer? _themePoll;
  Offset _menuAt = Offset.zero;
  late final AppLifecycleListener _focus;
  ServerSocket? _others;

  /// When a right click last asked for LibreOffice's menu.
  DateTime _menuAsked = DateTime(0);

  /// What was last copied here, with its formatting.
  Map<String, String> _clip = {};

  BuildContext get _ctx => _navigator.currentContext!;
  Tab? get _tab => _active >= 0 && _active < _tabs.length ? _tabs[_active] : null;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_watchAlt);
    _away; // made now, so that it listens
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointed);
    _window.setMethodCallHandler((call) async {
      if (call.method == 'close') await _quit();
    });
    _focus = AppLifecycleListener(onResume: () {
      for (final t in _tabs) {
        t.session.lookAgain();
      }
    });
    Windows.listen(_showAsked).then((s) => mounted ? _others = s : s?.close());
    _recent = Recent.list();
    _recovered = Recovery.left();
    _themePoll = Timer.periodic(const Duration(seconds: 3), (_) {
      final p = ForgePalette.current();
      if (p.theme.toJson().toString() != _p.theme.toJson().toString()) setState(() => _p = p);
    });
    final files = <String>[];
    notesShown.addListener(_notesAsked);
    var blank = false;
    for (final a in widget.args) {
      switch (a) {
        case '--text':
          _only = DocKind.text;
        case '--sheet':
          _only = DocKind.sheet;
        case '--slides':
          _only = DocKind.slides;
        case '--new':
          blank = true;
        default:
          if (!a.startsWith('--')) files.add(a);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      for (final f in files) {
        await _openPath(_argumentPath(f));
      }
      if (blank && files.isEmpty) await _new(templates.firstWhere((t) => t.kind == (_only ?? DocKind.text)));
    });
  }

  /// Alt pressed and let go with nothing else between: to the ribbon, as F10.
  /// Alt with another key, the pointer, or another window is not that.
  bool _watchAlt(KeyEvent e) {
    final alt = e.logicalKey == LogicalKeyboardKey.altLeft;
    if (e is KeyDownEvent) {
      _altAlone = alt && !e.synthesized && HardwareKeyboard.instance.logicalKeysPressed.length == 1;
    } else if (e is KeyUpEvent && alt && _altAlone) {
      _altAlone = false;
      if (!e.synthesized && !(_navigator.currentState?.canPop() ?? false)) _toRibbon();
    }
    return false;
  }

  void _pointed(PointerEvent e) {
    if (e is! PointerDownEvent) return;
    _altAlone = false;
    keyboardRings.value = false;
  }

  /// "Notes" chosen: in a small window that unfolds them too.
  void _notesAsked() => setState(() => _notesOpen = notesShown.value);

  /// The part of the window the keyboard is in.
  String get _part => _parts.entries.where((p) => p.value.hasFocus).firstOrNull?.key ?? 'page';

  /// To the tab that is open; from the ribbon, back to the document.
  void _toRibbon() {
    if (_tab == null) return;
    if (_part == 'ribbon') return _pageFocus.requestFocus();
    keyboardRings.value = true;
    final groups = toolbarFor(_tab!.session.kind);
    _tabFocus[groups.containsKey(_group) ? _group : 'Home']?.requestFocus();
  }

  /// F6: on to the next part that is there.
  void _round(int step) {
    final names = _parts.keys.toList(), from = names.indexOf(_part);
    keyboardRings.value = true;
    for (var i = 1; i <= names.length; i++) {
      final name = names[(from + i * step) % names.length];
      if (name == 'page') return _pageFocus.requestFocus();
      if (name == 'ribbon') return _toRibbon();
      if (name == 'notes') {
        if (notesShown.value && _notesFocus.context != null) return _notesFocus.requestFocus();
      } else if (enter(_parts[name]!)) {
        return;
      }
    }
  }

  Widget _framed(String part, Widget child) => FocusRing(palette: _p, node: _parts[part], radius: 8, child: child);

  @override
  void dispose() {
    notesShown.removeListener(_notesAsked);
    HardwareKeyboard.instance.removeHandler(_watchAlt);
    _away.dispose();
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointed);
    _themePoll?.cancel();
    _focus.dispose();
    _others?.close();
    Windows.gone();
    for (final t in _tabs) {
      t.session.close();
    }
    super.dispose();
  }

  void _changed() {
    final s = _tab?.session;
    if (s != null && s.crashed) _crashed(_tab!);
    setState(() {});
  }

  // ------------------------------------------------------------ opening

  void _add(DocSession s) {
    final tab = Tab(s);
    s.addListener(_changed);
    // A document that already tracks changes signs what is typed next.
    var asked = false;
    s.addListener(() {
      if (asked || savedAuthor() != null || s.state('.uno:TrackChanges') != 'true') return;
      asked = true;
      if (!(_navigator.currentState?.canPop() ?? false)) named(_ctx, _p).then((_) => _pageFocus.requestFocus());
    });
    s.onContextMenu = (menu) => _contextMenu(s, menu);
    s.onBox = (box) => entryBox(_ctx, _p, s, box).then((_) => _pageFocus.requestFocus());
    setState(() {
      _tabs.add(tab);
      _switch(_tabs.length - 1);
    });
    // Comments are shown beside the page where there is room for them.
    s.refreshComments().then((_) {
      if (!mounted || _tab != tab || s.comments.isEmpty) return;
      final size = MediaQuery.sizeOf(_ctx);
      if (size.width >= _narrow && size.height >= _low) setState(() => _review = true);
    });
  }

  void _switch(int i) {
    setState(() {
      _active = i;
      _group = 'Home';
      _find = _ribbonOpen = _slidesOpen = false;
      if (i < 0) {
        _recent = Recent.list();
      } else {
        _tabs[i].session.thumbnail();
      }
    });
    if (i >= 0) WidgetsBinding.instance.addPostFrameCallback((_) => _pageFocus.requestFocus());
  }

  Future<T?> _working<T>(String what, Future<T> Function() job) async {
    setState(() => _busy = what);
    try {
      return await job();
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _new(Template t) async {
    final file = t.file;
    final s = await _start('Starting ${appNames[t.kind]}…', () => DocSession.open(_engine, kind: t.kind, template: file == null ? null : templatePath(file)));
    if (s == null) return;
    _add(s);
    await t.fill?.call(s);
  }

  Future<DocSession?> _start(String what, Future<DocSession> Function() job) => _working<DocSession?>(what, () async {
        try {
          return await job();
        } on PasswordNeeded {
          rethrow;
        } catch (e) {
          await ask(_ctx, _p, 'It could not be opened', '$e'.replaceFirst('Bad state: ', ''), ['Close']);
          return null;
        }
      });

  /// Runs [job], asking for the password for as long as it wants one.
  Future<DocSession?> _unlocked(String name, Future<DocSession?> Function(String password) job) async {
    var password = '';
    while (true) {
      try {
        return await job(password);
      } on PasswordNeeded {
        final v = await prompt(_ctx, _p, 'Password', ['Password for $name'],
            ok: 'Open', obscure: true, note: password.isEmpty ? null : 'That password did not open it.');
        if (v == null || v[0].isEmpty) return null;
        password = v[0];
      }
    }
  }

  /// The tab holding [path], by whatever name it is reached.
  int _tabOf(String path) {
    final real = realPath(path);
    return _tabs.indexWhere((t) => t.session.path != null && realPath(t.session.path!) == real);
  }

  /// Another launch was asked to open a file held here.
  bool _showAsked(String path) {
    final i = mounted ? _tabOf(path) : -1;
    if (i < 0) return false;
    _switch(i);
    _tabs[i].session.tell('This file is already open here');
    _comeForward().catchError((Object _) {});
    return true;
  }

  /// Brings this window to the front. Hearth does not raise a window that asks
  /// with no click or key to show for it, so it is asked through hearthctl,
  /// which finds the window by a title of its own.
  Future<void> _comeForward() async {
    await _window.invokeMethod<void>('present');
    final mine = 'Foundry $pid';
    await _window.invokeMethod<void>('title', mine);
    try {
      for (var tries = 0; tries < 10; tries++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final state = await Process.run('hearthctl', ['state']);
        final id = RegExp('^\\s*\\[(\\d+)\\].* $mine\\b', multiLine: true).firstMatch('${state.stdout}')?.group(1);
        if (id == null) continue;
        await Process.run('hearthctl', ['focus', id]);
        return;
      }
    } on ProcessException {
      // Not in Hearth: present() was all there is.
    } finally {
      await _window.invokeMethod<void>('title', 'Foundry');
    }
  }

  /// Opens [path], here or by bringing forward the window that has it.
  Future<void> _openPath(String path) async {
    final there = _tabOf(path);
    if (there >= 0) {
      _switch(there);
      return;
    }
    if (!File(path).existsSync()) {
      await ask(_ctx, _p, 'No such file', path, ['Close']);
      return;
    }
    if (await _showHolder(path)) return;
    final s = await _unlocked(path.split('/').last,
        (password) => _start('Opening ${path.split('/').last}…', () => DocSession.open(_engine, source: path, password: password)));
    if (s == null) return;
    Recent.add(path);
    _add(s);
    if (s.readOnly != null) s.tell('Read only: ${s.readOnly} Use Save as to keep changes.');
  }

  Future<void> _browse() async {
    final all = [for (final e in openExtensions.entries) if (_only == null || _only == e.key) ...e.value];
    final path = await pickFile(_ctx, _p, title: 'Open', extensions: all);
    if (path != null) await _openPath(path);
  }

  Future<void> _recover(Recovery r) async {
    if (!r.adopt()) return _takenElsewhere(r);
    final s = await _unlocked(r.title, (password) => _start('Recovering ${r.title}…', () => DocSession.open(_engine, recover: r, password: password)));
    if (s == null) return;
    setState(() => _recovered.remove(r));
    _add(s);
  }

  Future<void> _takenElsewhere(Recovery r) async {
    setState(() => _recovered.remove(r));
    await ask(_ctx, _p, 'Not here any more', 'Another Foundry window has taken up the unsaved copy of ${r.title}.', ['Close']);
  }

  /// The engine of [tab] died: the others are untouched; this one opens again
  /// from its last recovery copy.
  Future<void> _crashed(Tab tab) async {
    final s = tab.session;
    if (s.closed) return;
    s.removeListener(_changed);
    final has = s.recovery.copyName != null;
    final i = _tabs.indexOf(tab);
    if (i < 0) return;
    setState(() {
      _tabs.removeAt(i);
      _active = -1;
    });
    final again = await ask(_ctx, _p, '${s.title} stopped', has
        ? 'The engine showing this document stopped. A copy from a moment ago was kept.'
        : 'The engine showing this document stopped.${s.path == null ? '' : ' The file on disk is as you last saved it.'}', ['Close', if (has || s.path != null) 'Open again']);
    await s.close(keep: has);
    if (again != 'Open again') {
      if (has) setState(() => _recovered = Recovery.left());
      return;
    }
    if (has) {
      await _recover(s.recovery);
    } else {
      await _openPath(s.path!);
    }
  }

  // ------------------------------------------------------------ saving

  Future<bool> _save(DocSession s, {bool as = false, String? name}) async {
    try {
      return await _saveNow(s, as: as, name: name);
    } finally {
      s.releaseInput(); // given up half way: what was typed goes on
    }
  }

  Future<bool> _saveNow(DocSession s, {bool as = false, String? name}) async {
    var target = s.path;
    final ext = target?.split('.').last.toLowerCase();
    // A format we can read but not write (templates, macro files) needs a name.
    var pick = as || target == null || !saveFormats(s.kind).containsKey(ext);
    if (!pick) {
      final why = s.blocked(target);
      if (why != null) {
        if (await ask(_ctx, _p, 'This file is read only', '$why\n\nYour changes can be saved under another name.', ['Cancel', 'Save as']) != 'Save as') return false;
        pick = true;
        name ??= copyName(target);
      }
    }
    if (pick) {
      final folder = s.path == null ? null : File(s.path!).parent.path;
      target = await pickFile(_ctx, _p,
          title: 'Save as',
          formats: saveFormats(s.kind),
          name: name ?? suggestedName(s, s.officeExtension),
          extensions: saveFormats(s.kind).keys.toList(),
          folder: folder == null || whyReadOnly('$folder/new') != null ? null : folder);
    }
    if (target == null) return false;
    // What is typed while this is checked waits.
    s.holdInput();
    final other = _tabOf(target);
    final why = other >= 0 && _tabs[other].session != s ? 'It is open in another tab.' : s.blocked(target);
    if (why != null) {
      if (await ask(_ctx, _p, 'It cannot be saved there', '$why\n\nChoose another name.', ['Cancel', 'Save as']) != 'Save as') return false;
      return _save(s, as: true, name: copyName(target));
    }
    var replace = false;
    if (await s.changedOutside(target)) {
      final answer = await ask(_ctx, _p, 'The file has changed',
          'Another program, or another person, has written to ${target.split('/').last} since you opened it. Replacing it loses what they changed.', ['Cancel', 'Replace', 'Save as a copy']);
      if (answer == 'Save as a copy') return _save(s, as: true, name: copyName(target));
      if (answer != 'Replace') return false;
      replace = true;
    }
    final to = target.split('.').last.toLowerCase();
    final warning = lossWarning(s.kind, s.format, to);
    if (warning != null && (to != s.format || to == 'txt' || to == 'csv')) {
      final go = await ask(_ctx, _p, 'Save as .$to?', warning, ['Cancel', 'Save']);
      if (go != 'Save') return false;
    }
    if (s.deck?.hasAny(s.parts) ?? false) {
      final why = !deckFormats.contains(to)
          ? 'Transitions are only kept in PowerPoint files (.pptx).'
          : s.password.isNotEmpty
              ? 'A locked presentation cannot be given its transitions: save it without the password to keep them.'
              : null;
      if (why != null && await ask(_ctx, _p, 'Save without the transitions?', why, ['Cancel', 'Save']) != 'Save') return false;
    }
    if (s.password.isNotEmpty && !lockable.contains(to)) {
      final go = await ask(_ctx, _p, 'Save without the password?', 'A .$to file cannot be locked: anyone could read it.', ['Cancel', 'Save']);
      if (go != 'Save') return false;
    }
    // What opening and saving would lose by itself, said before it happens.
    final overwrites = target == s.original;
    var told = false;
    if (ooxml.contains(to) && !(overwrites ? s.gaveUpOriginal : s.toldOfLosses)) {
      final lost = await _working('Still checking what saving would keep…', () => s.losses);
      if (lost == null || lost.isNotEmpty) {
        told = true;
        final what = lost == null
            ? 'Foundry could not look inside this file (a locked one cannot be checked), so it may hold things that will not be kept.'
            : 'Saving it here would not keep everything: ${lost.join('; ')}.';
        final answer = await ask(_ctx, _p, overwrites ? 'Keep the original whole?' : 'Save without these?',
            overwrites ? '$what\n\nA copy leaves the original as it is.' : what, ['Cancel', if (overwrites) 'Save over it', if (overwrites) 'Save a copy' else 'Save']);
        if (answer == null || answer == 'Cancel') return false;
        if (answer == 'Save a copy') {
          s.toldOfLosses = true; // Not said again for the copy itself.
          return _save(s, as: true, name: copyName(target));
        }
      }
    }
    final error = await _working('Saving…', () => s.save(target, replace));
    if (error != null) {
      await ask(_ctx, _p, 'It was not saved', '$error\n\nThe file is as it was before.', ['Close']);
      return false;
    }
    Recent.add(target);
    if (told) overwrites ? s.gaveUpOriginal = true : s.toldOfLosses = true;
    setState(() {});
    return true;
  }

  Future<void> _exportPdf(DocSession s) async {
    final target = await pickFile(_ctx, _p,
        title: 'Export as PDF',
        formats: const {'pdf': 'PDF'},
        name: suggestedName(s, 'pdf'),
        extensions: const ['pdf'],
        folder: s.path == null ? null : File(s.path!).parent.path);
    if (target == null) return;
    if (s.password.isNotEmpty) {
      final go = await ask(_ctx, _p, 'Export without the password?', 'The PDF will not be locked: anyone could read it.', ['Cancel', 'Export']);
      if (go != 'Export') return;
    }
    var fit = false;
    if (s.kind == DocKind.sheet && await tooWide(s.engine).catchError((Object _) => false)) {
      final answer = await ask(_ctx, _p, 'Fit to the width of a page?', 'A sheet is wider than one page and would be spread over several.', ['Cancel', 'As it is', 'Fit to width']);
      if (answer == null || answer == 'Cancel') return;
      fit = answer == 'Fit to width';
    }
    var comments = false;
    await s.refreshComments();
    if (s.comments.isNotEmpty) {
      final answer = await ask(_ctx, _p, 'Put the comments in the PDF?', 'They are left out unless you include them.', ['Cancel', 'Include them', 'Leave them out']);
      if (answer == null || answer == 'Cancel') return;
      comments = answer == 'Include them';
    }
    final error = await _working('Exporting…', () => s.exportPdf(target, fitWide: fit, comments: comments));
    if (error != null) await ask(_ctx, _p, 'The PDF was not written', error, ['Close']);
  }

  Future<bool> _closeTab(Tab tab) async {
    final s = tab.session;
    if (s.modified) {
      _switch(_tabs.indexOf(tab));
      final answer = await ask(_ctx, _p, 'Save ${s.title}?', 'It has changes that are not saved.', ['Cancel', "Don't save", 'Save']);
      if (answer == null || answer == 'Cancel') return false;
      if (answer == 'Save' && !await _save(s)) return false;
    }
    s.removeListener(_changed);
    final i = _tabs.indexOf(tab);
    setState(() {
      _tabs.removeAt(i);
      _active = _tabs.isEmpty ? -1 : (i < _tabs.length ? i : _tabs.length - 1);
    });
    await s.close();
    _switch(_active);
    return true;
  }

  Future<void> _quit() async {
    if (_busy != null) return;
    for (final t in [..._tabs]) {
      if (!await _closeTab(t)) return;
    }
    try {
      await _window.invokeMethod<void>('quit');
    } on MissingPluginException {
      // Tests.
    }
  }

  // ------------------------------------------------------------ clipboard

  Future<void> _copy(DocSession s, {bool cut = false}) async {
    final data = await s.engine.copy();
    if (data.isEmpty) return;
    _clip = data;
    s.held = data['text/plain;charset=utf-8'];
    await Clipboard.setData(ClipboardData(text: data['text/plain;charset=utf-8'] ?? ''));
    if (cut) s.run('.uno:Cut');
  }

  /// Typing, pasting or deleting on a locked cell does nothing: say why, once.
  Future<void> _warnLocked(DocSession s) async {
    if (s.kind != DocKind.sheet || s.toldProtected || s.protectedSheets[s.part] == false) return;
    final at = CellRange.parse(s.cellAddress), part = s.part;
    if (at == null) return;
    try {
      final on = s.protectedSheets[part] ??= await isProtected(s.engine);
      if (on && !s.toldProtected && await isLocked(s.engine, at)) {
        s.toldProtected = true;
        s.tell(lockedNote);
      }
    } on StepError {
      // Nothing to say.
    }
  }

  Future<void> _paste(DocSession s, {bool plain = false}) async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    _warnLocked(s);
    final ours = !plain && _clip.isNotEmpty && (text ?? '') == (_clip['text/plain;charset=utf-8'] ?? '');
    // In a sheet, a table from elsewhere goes into cells of its own, unless a
    // cell's words are being written.
    if (!ours && s.kind == DocKind.sheet && !s.cursorVisible) {
      final html = plain ? null : await _clipboardHtml();
      final rows = (html == null ? null : tableOfHtml(html)) ?? (text != null && (isTable(text) || text.startsWith('=')) ? tableOfText(text) : null);
      if (rows != null) {
        await pasteTable(s, rows);
        return;
      }
    }
    // Ours, with formatting, if the clipboard still holds what we put there.
    if (ours) {
      s.engine.paste(_clip);
    } else if (text != null && text.isNotEmpty) {
      s.engine.paste({'text/plain;charset=utf-8': text});
    } else if (!plain && await _pastePicture(s)) {
    } else {
      return;
    }
    s.touched();
  }

  /// The clipboard's HTML, which Flutter does not hand over.
  Future<String?> _clipboardHtml() async {
    try {
      final b = await _window.invokeMethod<Uint8List>('clipboardHtml');
      if (b == null || b.length < 2) return null;
      // Some programs write it as UTF-16, marked so.
      if (b[0] == 0xFF && b[1] == 0xFE || b[0] == 0xFE && b[1] == 0xFF) {
        final little = b[0] == 0xFF;
        return String.fromCharCodes([for (var i = 2; i + 1 < b.length; i += 2) little ? b[i] | b[i + 1] << 8 : b[i] << 8 | b[i + 1]]);
      }
      return utf8.decode(b, allowMalformed: true);
    } on MissingPluginException {
      return null;
    }
  }

  /// A picture another program put on the clipboard (a screenshot, say).
  Future<bool> _pastePicture(DocSession s) async {
    final Uint8List? png;
    try {
      png = await _window.invokeMethod<Uint8List>('clipboardImage');
    } on MissingPluginException {
      return false;
    }
    if (png == null) return false;
    // Left in the work folder, which goes with the document: LibreOffice reads
    // it when it gets to the command.
    final name = 'pasted-${DateTime.now().microsecondsSinceEpoch}.png';
    File('${s.recovery.directory.path}/$name').writeAsBytesSync(png);
    await s.insertPlaced(() => s.run('.uno:InsertGraphic', {'FileName': ('string', 'file:///work/$name')}));
    return true;
  }

  // ------------------------------------------------------------ menus

  Future<void> _contextMenu(DocSession s, List<Object?> menu) async {
    // Once for each asking.
    if (s.kind == DocKind.sheet && DateTime.now().difference(_menuAsked) > const Duration(seconds: 5)) return;
    _menuAsked = DateTime(0);
    Future<Map<String, Object?>?> show(List<Object?> items) {
      final entries = <PopupMenuEntry<Map<String, Object?>>>[];
      for (final raw in items) {
        final m = (raw as Map).cast<String, Object?>();
        if (m['type'] == 'separator') {
          if (entries.isNotEmpty && entries.last is! PopupMenuDivider) entries.add(const PopupMenuDivider(height: 6));
          continue;
        }
        final text = '${m['text'] ?? ''}'.replaceAll('~', '');
        if (text.isEmpty) continue;
        entries.add(PopupMenuItem(
          value: m,
          height: 32,
          enabled: m['enabled'] != 'false',
          child: Row(children: [
            Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: m['enabled'] == 'false' ? _p.dimText : _p.text))),
            if (m['type'] == 'menu') Icon(Icons.chevron_right_rounded, size: 16, color: _p.dimText),
          ]),
        ));
      }
      if (entries.isEmpty) return Future.value();
      return showMenu<Map<String, Object?>>(
          context: _ctx, color: _p.surface, position: RelativeRect.fromLTRB(_menuAt.dx, _menuAt.dy, _menuAt.dx, _menuAt.dy), items: entries);
    }

    var choice = await show(s.graphic != null ? objectMenu(menu) : menu);
    while (choice != null && choice['type'] == 'menu') {
      choice = await show(choice['menu'] as List<Object?>? ?? []);
    }
    final command = choice?['command'] as String?;
    if (command != null) {
      switch (command) {
        case '.uno:Cut':
          await _copy(s, cut: true);
        case '.uno:Copy':
          await _copy(s);
        case '.uno:Paste':
          await _paste(s);
        default:
          if (command == '.uno:InsertAnnotation') {
            await Doer(_ctx, _p, s).comment();
          } else {
            Doer(_ctx, _p, s).run(command);
          }
      }
    }
    _pageFocus.requestFocus();
  }

  Future<void> _fileMenu(Offset at) async {
    final s = _tab?.session;
    final choice = await showMenu<String>(
      context: _ctx,
      color: _p.surface,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, 0),
      items: [
        for (final (value, label, key, needs) in const [
          ('new', 'New', 'Ctrl+N', false),
          ('open', 'Open…', 'Ctrl+O', false),
          ('save', 'Save', 'Ctrl+S', true),
          ('saveas', 'Save as…', 'F12', true),
          ('pdf', 'Export as PDF…', '', true),
          ('print', 'Print…', 'Ctrl+P', true),
          ('close', 'Close', 'Ctrl+W', true),
          ('name', 'Your name…', '', false),
          ('about', 'About Foundry', '', false),
        ])
          if (!needs || s != null)
            PopupMenuItem(
              value: value,
              height: 34,
              child: SizedBox(
                width: 200,
                child: Row(children: [
                  Expanded(child: Text(label, style: TextStyle(fontSize: 13, color: _p.text))),
                  Text(key, style: TextStyle(fontSize: 11.5, color: _p.dimText)),
                ]),
              ),
            ),
      ],
    );
    switch (choice) {
      case 'new':
        _switch(-1);
      case 'open':
        await _browse();
      case 'save':
        await _save(s!);
      case 'saveas':
        await _save(s!, as: true);
      case 'pdf':
        await _exportPdf(s!);
      case 'print':
        await printDocument(_ctx, _p, s!);
      case 'close':
        await _closeTab(_tab!);
      case 'name':
        await askName(_ctx, _p);
      case 'about':
        await _about();
    }
  }

  Future<void> _about() => showForge<void>(_ctx, _p,
      title: 'About Foundry',
      body: Text(
          'Typecast, Lattice and Showpiece: documents, sheets and slides for Forge OS.\n\n'
          'The engine that reads, lays out, calculates and writes your files is LibreOffice '
          '(libreoffice.org, Mozilla Public License 2.0), used through LibreOfficeKit. The windows, '
          'toolbars and dialogs are Foundry\'s; where Foundry has no dialog of its own yet, '
          'LibreOffice\'s is shown inside the window.\n\n'
          'The slide templates are set in Plus Jakarta Sans, Space Grotesk, DM Serif Display, Anton, '
          'Fredoka and JetBrains Mono, each under the SIL Open Font License.\n\n'
          'Each document runs in its own sandbox with no network. Macros are off.',
          style: TextStyle(fontSize: 13.5, height: 1.45, color: _p.text)),
      actions: (c) => [PillButton(palette: _p, label: 'Close', filled: true, onTap: () => Navigator.pop(c))]);

  // ------------------------------------------------------------ keys

  /// Shortcuts that work wherever the keyboard is.
  KeyEventResult _appKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    final ctrl = hw.isControlPressed, shift = hw.isShiftPressed;
    final k = e.logicalKey;
    final tab = _tab, s = tab?.session;
    if (_navigator.currentState?.canPop() ?? false) return KeyEventResult.ignored;
    if (s != null && !ctrl && !hw.isAltPressed) {
      if (k == LogicalKeyboardKey.f6) {
        _round(shift ? -1 : 1);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.f10 && !shift) {
        _toRibbon();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.escape && _ribbonOpen) {
        setState(() => _ribbonOpen = false);
        _pageFocus.requestFocus();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.escape && !_pageFocus.hasFocus && !_notesFocus.hasFocus && _part != 'page') {
        _pageFocus.requestFocus();
        return KeyEventResult.handled;
      }
    }
    void Function()? run;
    if (ctrl && !hw.isAltPressed) {
      if (k == LogicalKeyboardKey.keyO) run = _browse;
      if (k == LogicalKeyboardKey.keyN) run = () => s == null ? _new(templates.firstWhere((t) => t.kind == (_only ?? DocKind.text))) : _new(templates.firstWhere((t) => t.kind == s.kind));
      if (s != null) {
        if (k == LogicalKeyboardKey.keyS) run = () => _save(s, as: shift);
        if (k == LogicalKeyboardKey.keyP) run = () => printDocument(_ctx, _p, s);
        if (k == LogicalKeyboardKey.keyW) run = () => _closeTab(tab!);
        // New slide from the notes or anywhere else; on the page it is among
        // the page's own keys, which wait their turn.
        if (k == LogicalKeyboardKey.keyM && !shift && s.kind == DocKind.slides && !_pageFocus.hasFocus) {
          run = () {
            s.flushNotes?.call();
            _pageFocus.requestFocus();
            Doer(_ctx, _p, s).run('.uno:InsertPage');
          };
        }
        if (k == LogicalKeyboardKey.keyF) run = () => setState(() {
          _find = true;
          _replace = false;
        });
        if (k == LogicalKeyboardKey.keyH) run = () => setState(() {
          _find = _replace = true;
        });
        if (k == LogicalKeyboardKey.equal || k == LogicalKeyboardKey.add) run = () => tab!.view.setZoom(tab.view.zoom * 1.2);
        if (k == LogicalKeyboardKey.minus) run = () => tab!.view.setZoom(tab.view.zoom / 1.2);
        if (k == LogicalKeyboardKey.digit0) run = () => tab!.view.setZoom(1);
        if (k == LogicalKeyboardKey.tab) run = () => _switch((_active + (shift ? _tabs.length - 1 : 1)) % _tabs.length);
      }
    } else if (s != null) {
      // PowerPoint's Alt+K: the transitions, with the keyboard in them.
      if (hw.isAltPressed && k == LogicalKeyboardKey.keyK && s.deck != null) {
        run = () {
          setState(() => _group = 'Transitions');
          WidgetsBinding.instance.addPostFrameCallback((_) => _panelFocus.requestFocus());
        };
      }
      // Alt+Down opens the list of a cell that has one, as in Excel.
      if (hw.isAltPressed && k == LogicalKeyboardKey.arrowDown && s.kind == DocKind.sheet && (s.openList?.call() ?? false)) return KeyEventResult.handled;
      if (k == LogicalKeyboardKey.f12) run = () => _save(s, as: true);
      if (k == LogicalKeyboardKey.f5 && s.kind == DocKind.slides) run = () => present(_ctx, s, from: shift || hw.isAltPressed ? s.part : 0, presenter: hw.isAltPressed, palette: _p);
      if (k == LogicalKeyboardKey.f7 && s.kind == DocKind.text) run = () => Doer(_ctx, _p, s).spellingPanel();
    }
    if (run == null) return KeyEventResult.ignored;
    run();
    return KeyEventResult.handled;
  }

  /// Keys for the page: a few are ours, the rest are LibreOffice's.
  KeyEventResult _pageKey(FocusNode node, KeyEvent e, [({bool ctrl, bool shift, bool alt})? held]) {
    final s = _tab?.session;
    if (s == null) return KeyEventResult.ignored;
    if (held == null && _appKey(node, e) == KeyEventResult.handled) return KeyEventResult.handled;
    final hw = HardwareKeyboard.instance;
    final ctrl = held?.ctrl ?? hw.isControlPressed, shift = held?.shift ?? hw.isShiftPressed, alt = held?.alt ?? hw.isAltPressed;
    // It waits its turn, with what was held down with it as it was.
    if (held == null && s.holding) {
      s.input(() => _pageKey(node, e, (ctrl: ctrl, shift: shift, alt: alt)));
      return KeyEventResult.handled;
    }
    final k = e.logicalKey;
    if (ctrl && e is! KeyUpEvent) {
      if (!alt) {
        if (k == LogicalKeyboardKey.keyC) {
          _copy(s);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.keyX) {
          _copy(s, cut: true);
          return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.keyV) {
          // In a sheet, Ctrl+Shift+V is Excel's paste of values.
          shift && s.kind == DocKind.sheet ? pasteValues(Doer(_ctx, _p, s)) : _paste(s, plain: shift);
          return KeyEventResult.handled;
        }
      }
      final command = _shortcut(s.kind, k, shift: shift, alt: alt);
      if (command != null) {
        if (command == 'comment') {
          Doer(_ctx, _p, s).comment();
        } else if (command == 'format') {
          numberFormatPanel(Doer(_ctx, _p, s));
        } else if (command == 'link') {
          Doer(_ctx, _p, s).link();
        } else if (command.startsWith('.uno:')) {
          Doer(_ctx, _p, s).run(command);
        } else {
          s.run('.uno:StyleApply', {'Style': ('string', command), 'FamilyName': ('string', 'ParagraphStyles')});
        }
        return KeyEventResult.handled;
      }
    }
    final key = loKey(e, shift: shift, ctrl: ctrl, alt: alt);
    if (key == null) return KeyEventResult.ignored;
    final code = key.$2 & 0x0FFF;
    // Typing with a picture picked does nothing, as in PowerPoint: LibreOffice
    // would write on the picture, and keep the keyboard until Esc. Into a
    // shape it goes on writing.
    if (s.kind == DocKind.slides && s.graphic != null && !s.typing && !ctrl && !alt && e is! KeyUpEvent && (key.$1 != 0 || code == 769 || code == 1280)) {
      s.hold(() async {
        if (await s.pictureSelected()) return;
        s.first(() {
          s.engine.key(0, key.$1, key.$2);
          s.touched();
        });
      });
      return KeyEventResult.handled;
    }
    if (key.$2 == 1281 && s.kind == DocKind.sheet) {
      if (e is! KeyUpEvent) s.cancelEntry();
    } else {
      s.engine.key(e is KeyUpEvent ? 1 : 0, key.$1, key.$2);
    }
    if (e is KeyUpEvent) s.askIfChanged();
    // Printable keys, Delete, Backspace and F2 are what would change a cell.
    if (e is! KeyUpEvent && !ctrl && (key.$1 != 0 || code == 1286 || code == 1283 || code == 769)) _warnLocked(s);
    if (e is! KeyUpEvent && (key.$1 != 0 || code == 1280 || code == 1283 || code == 1286 || code == 1282)) s.touched();
    return KeyEventResult.handled;
  }

  String? _shortcut(DocKind kind, LogicalKeyboardKey k, {required bool shift, required bool alt}) {
    if (alt) {
      if (k == LogicalKeyboardKey.keyM) return 'comment';
      // Word's: Heading 1 to 3, and back to body text.
      if (kind == DocKind.text) {
        final level = [LogicalKeyboardKey.digit0, LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3].indexOf(k);
        if (level >= 0) return level == 0 ? 'Text body' : 'Heading $level';
      }
      return null;
    }
    if (k == LogicalKeyboardKey.keyK) return 'link';
    if (k == LogicalKeyboardKey.keyY) return '.uno:Redo';
    if (k == LogicalKeyboardKey.keyZ) return shift ? '.uno:Redo' : '.uno:Undo';
    if (k == LogicalKeyboardKey.keyA) return '.uno:SelectAll';
    if (k == LogicalKeyboardKey.keyB) return '.uno:Bold';
    if (k == LogicalKeyboardKey.keyI) return '.uno:Italic';
    if (k == LogicalKeyboardKey.keyU) return '.uno:Underline';
    if (shift && k == LogicalKeyboardKey.keyE) return '.uno:TrackChanges';
    if (kind == DocKind.sheet) {
      if (k == LogicalKeyboardKey.digit1) return 'format';
      if (shift && k == LogicalKeyboardKey.keyL) return '.uno:DataFilterAutoFilter';
      if (k == LogicalKeyboardKey.digit9 || k == LogicalKeyboardKey.parenthesisLeft) return shift ? '.uno:ShowRow' : '.uno:HideRow';
      return null;
    }
    if (kind == DocKind.slides && k == LogicalKeyboardKey.keyM) return '.uno:InsertPage';
    if (kind == DocKind.slides && k == LogicalKeyboardKey.keyG) return shift ? '.uno:FormatUngroup' : '.uno:FormatGroup';
    if (k == LogicalKeyboardKey.keyL) return '.uno:LeftPara';
    if (k == LogicalKeyboardKey.keyE) return '.uno:CenterPara';
    if (k == LogicalKeyboardKey.keyR) return '.uno:RightPara';
    if (k == LogicalKeyboardKey.keyJ) return '.uno:JustifyPara';
    if (k == LogicalKeyboardKey.digit1) return '.uno:SpacePara1';
    if (k == LogicalKeyboardKey.digit5) return '.uno:SpacePara15';
    if (k == LogicalKeyboardKey.digit2) return '.uno:SpacePara2';
    if (shift && k == LogicalKeyboardKey.period) return '.uno:Grow';
    if (shift && k == LogicalKeyboardKey.comma) return '.uno:Shrink';
    return null;
  }

  // ------------------------------------------------------------ building

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Foundry',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigator,
      theme: _p.materialTheme(),
      // Shortcuts sit above the navigator, so they work from any field.
      builder: (context, child) => Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: _appKey, child: child!),
      home: Material(
        color: _p.window,
        child: Column(children: [
          _tabBar(),
          Expanded(
            child: Stack(children: [
              Positioned.fill(child: _tab == null ? _start_() : _document(_tab!)),
              if (_busy != null)
                Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black26,
                    child: Center(
                      child: GlassCard(
                        palette: _p,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: _p.accent)),
                          const SizedBox(width: 12),
                          Text(_busy!, style: TextStyle(color: _p.text)),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _start_() => StartScreen(
        palette: _p,
        only: _only,
        recent: _recent,
        recovered: _recovered,
        onNew: _new,
        onOpen: _openPath,
        onBrowse: _browse,
        onForget: (f) => setState(() {
          Recent.remove(f);
          _recent = Recent.list();
        }),
        onRecover: _recover,
        onDiscard: (r) async {
          if (await ask(_ctx, _p, 'Discard the unsaved copy of ${r.title}?', 'It cannot be brought back.', ['Cancel', 'Discard']) != 'Discard') return;
          if (!r.claim()) return _takenElsewhere(r);
          await r.remove();
          setState(() => _recovered.remove(r));
        },
        onAbout: _about,
      );

  Widget _tabBar() {
    return SizedBox(
      height: WindowBar.height,
      child: Stack(children: [
        const Positioned.fill(child: WindowDragArea()),
        Positioned(
          left: 28 - WindowDots.firstCentre.dx,
          top: (WindowBar.height - 28) / 2,
          child: WindowDots(palette: _p, onClose: _quit),
        ),
        Positioned(
          left: 92,
          right: 60,
          top: 4,
          bottom: 4,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            _tabChip(-1, 'Home', Icons.home_rounded, null),
            for (final (i, t) in _tabs.indexed)
              _tabChip(i, '${t.session.label}${t.session.modified ? ' •' : ''}', appIcons[t.session.kind]!, t),
          ]),
        ),
      ]),
    );
  }

  Widget _tabChip(int i, String label, IconData icon, Tab? t) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: i == _active ? _p.selected : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _switch(i),
            child: Padding(
              padding: EdgeInsets.only(left: 10, right: t == null ? 10 : 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 15, color: t == null ? _p.dimText : appColours[t.session.kind]),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 190),
                  child: Text(label, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _p.text)),
                ),
                if (t != null)
                  IconButton(
                      tooltip: 'Close $label',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                      icon: Icon(Icons.close_rounded, size: 13, color: _p.dimText),
                      onPressed: () => _closeTab(t)),
              ]),
            ),
          ),
        ),
      );

  /// The same, for the columns of a .csv that are words so as to lose nothing.
  Widget _csvNote(DocSession s) => Semantics(
        liveRegion: true,
        child: Container(
          margin: const EdgeInsets.fromLTRB(10, 4, 10, 0),
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          decoration: BoxDecoration(color: _p.surface, borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            Icon(Icons.text_fields_rounded, size: 16, color: _p.accent),
            const SizedBox(width: 8),
            Expanded(child: Text(s.csvNote!.text, style: TextStyle(fontSize: 12.5, color: _p.text))),
            const SizedBox(width: 8),
            PillButton(
                palette: _p,
                label: 'Use as numbers',
                onTap: () async {
                  var columns = s.csvNote!.columns;
                  if (columns.length > 1) {
                    final each = {for (final c in columns) 'Column ${columnName(c)}': [c], 'All of them': columns};
                    final pick = await pickOne(_ctx, _p, 'Use as numbers', each.keys.toList());
                    if (pick == null) return;
                    columns = each[pick]!;
                  }
                  await s.useAsNumbers(columns);
                  _pageFocus.requestFocus();
                }),
            const SizedBox(width: 6),
            PillButton(
                palette: _p,
                label: 'OK',
                onTap: () {
                  s.dismissCsvNote();
                  _pageFocus.requestFocus();
                }),
          ]),
        ),
      );

  /// Quietly, above the status line: no box to answer, nothing blocked.
  Widget _fontNote(DocSession s) => Semantics(
        liveRegion: true,
        child: Container(
          margin: const EdgeInsets.fromLTRB(10, 4, 10, 0),
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          decoration: BoxDecoration(color: _p.surface, borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            Icon(Icons.font_download_off_outlined, size: 16, color: _p.accent),
            const SizedBox(width: 8),
            Expanded(child: Text(s.fontNote!, style: TextStyle(fontSize: 12.5, color: _p.text))),
            const SizedBox(width: 8),
            PillButton(
                palette: _p,
                label: 'OK',
                onTap: () {
                  s.dismissFontNote();
                  _pageFocus.requestFocus();
                }),
          ]),
        ),
      );

  Widget _toolButton(Act a, Doer d) {
    if (isGap(a)) return Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 6), color: _p.dimText.withValues(alpha: 0.3));
    final on = a.toggle != null && d.session.isOn(a.toggle!);
    // The font box says when another font is drawing the name it shows.
    final shown = a.label == 'Font' ? d.session.state(a.value!) : '';
    return FocusRing(
      palette: _p,
      child: Tooltip(
      message: a.key != null ? '${a.label} (${a.key})' : (d.session.fontUse.standIn(shown) == null ? a.label : d.session.fontUse.label(shown)),
      waitDuration: const Duration(milliseconds: 400),
      child: Semantics(
        button: true,
        label: a.label,
        child: Material(
          color: on ? _p.selected : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            key: ValueKey('act-${a.label}'),
            borderRadius: BorderRadius.circular(8),
            onTap: () async {
              a.run(d);
              if (_ribbonOpen) setState(() => _ribbonOpen = false);
              // The keyboard goes back to the page unless a dialog took it.
              if (!(_navigator.currentState?.canPop() ?? false)) _pageFocus.requestFocus();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(a.icon, size: 18, color: on ? _p.accent : _p.text),
                if (a.text) ...[
                  const SizedBox(width: 5),
                  // A width of its own for a value, so that the buttons after
                  // it do not move as the cursor does.
                  SizedBox(
                    width: a.value == null ? null : (a.label == 'Font size' ? 30 : 96),
                    child: Text(_shown(a, d.session), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: _p.text)),
                  ),
                ],
              ]),
            ),
          ),
        ),
      ),
      ),
    );
  }

  String _shown(Act a, DocSession s) {
    final v = a.value == null ? '' : s.state(a.value!);
    return v.isEmpty || v == '0' ? a.label : v;
  }

  Widget _page(Tab tab) {
    final s = tab.session;
    final view = DocView(key: ValueKey(s), session: s, view: tab.view, palette: _p, focus: _pageFocus, onContextMenu: (at) {
      _menuAt = at;
      _menuAsked = DateTime.now();
    });
    return s.kind == DocKind.sheet ? SheetFrame(key: ValueKey('frame ${s.engine.pid}'), session: s, view: tab.view, palette: _p, child: view) : view;
  }

  Widget _document(Tab tab) {
    final s = tab.session;
    return Builder(builder: (context) {
      final d = Doer(context, _p, s);
      final groups = toolbarFor(s.kind);
      final group = groups.containsKey(_group) ? _group : 'Home';
      // A small window keeps the ribbon to its tabs and unfolds the rest over
      // the document, which keeps most of the height.
      final size = MediaQuery.sizeOf(context);
      final low = size.height < _low, narrow = low || size.width < _narrow;
      Widget sheet(Widget child, {double radius = 0}) =>
          Material(color: _p.surface.withValues(alpha: 1), elevation: 6, borderRadius: BorderRadius.circular(radius), child: child);
      final tools = Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
        child: Focus(
          focusNode: _toolsFocus,
          canRequestFocus: false,
          skipTraversal: true,
          child: group == 'Transitions' && s.deck != null
              ? TransitionBar(palette: _p, session: s, page: _pageFocus)
              : Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 1, runSpacing: 2, children: [for (final a in groups[group]!) _toolButton(a, d)]),
        ),
      );
      void unfold(String g) => setState(() {
            _ribbonOpen = g != group || !_ribbonOpen;
            _group = g;
          });
      final find = !_find
          ? null
          : FindBar(
              palette: _p,
              session: s,
              replace: _replace,
              onClose: () {
                setState(() => _find = false);
                _pageFocus.requestFocus();
              });
      final headings = s.kind != DocKind.text
          ? null
          : ValueListenableBuilder(
              valueListenable: headingsShown,
              builder: (context, shown, _) => shown
                  ? _framed('headings', HeadingsPanel(key: ValueKey(s), palette: _p, session: s, page: _pageFocus, onClose: () => headingsShown.value = false))
                  : const SizedBox.shrink(),
            );
      final slides = s.kind == DocKind.slides && (!low || _slidesOpen) ? _framed('slides', SlideList(palette: _p, session: s)) : null;
      final notes = s.kind == DocKind.slides && (!low || _notesOpen) ? NotesPane(key: ValueKey(s), palette: _p, session: s, focus: _notesFocus, page: _pageFocus) : null;
      final panels = [
        if (group == 'Transitions' && s.deck != null)
          _framed('panel', TransitionPanel(
              key: ValueKey('transitions ${s.engine.pid}'),
              palette: _p,
              session: s,
              page: _pageFocus,
              focus: _panelFocus,
              onClose: () {
                setState(() => _group = 'Home');
                _pageFocus.requestFocus();
              })),
        if (_review)
          _framed('panel', ReviewPanel(palette: _p, session: s, page: _pageFocus, onClose: () {
            setState(() => _review = false);
            _pageFocus.requestFocus();
          })),
      ];
      final status = _framed('status', StatusBar(
          palette: _p,
          session: s,
          view: tab.view,
          onLanguage: () async {
            final names = {for (final d in dictionaries()) languageName(d): d};
            if (names.isEmpty) {
              await ask(_ctx, _p, 'Spelling language', 'No spelling dictionary is installed.', ['Close']);
            } else {
              final pick = await pickOne(_ctx, _p, 'Spelling language', names.keys.toList(), current: languageName(s.language));
              if (pick != null) await s.setLanguage(names[pick]!);
            }
            _pageFocus.requestFocus();
          }));
      Widget fold(String label, bool open, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(left: 8),
          child: PillButton(palette: _p, label: label, filled: open, onTap: onTap));
      final doc = Stack(children: [
        Positioned.fill(
          child: Listener(
            // A click on the document folds the ribbon away again.
            onPointerDown: (_) {
              if (_ribbonOpen) setState(() => _ribbonOpen = false);
            },
            child: Focus(
              focusNode: _pageFocus,
              autofocus: true,
              onKeyEvent: _pageKey,
              child: _page(tab),
            ),
          ),
        ),
        if (s.graphic != null)
          Positioned(
              top: 6,
              left: 8,
              right: 8,
              child: Center(child: ObjectTools(palette: _p, session: s, page: _pageFocus))),
      ]);
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        child: Stack(children: [
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _framed('ribbon', Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(children: [
                Builder(
                  builder: (context) => PillButton(
                      palette: _p,
                      label: 'File',
                      filled: true,
                      onTap: () {
                        final box = context.findRenderObject()! as RenderBox;
                        _fileMenu(box.localToGlobal(Offset(0, box.size.height)));
                      }),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: RibbonTabs(
                  palette: _p,
                  tabs: groups.keys.toList(),
                  value: group,
                  nodes: (g) => _tabFocus[g] ??= FocusNode(debugLabel: 'tab $g'),
                  onChanged: (g) => low ? unfold(g) : setState(() => _group = g),
                  onEntered: (g) {
                    setState(() {
                      _group = g;
                      _ribbonOpen = true;
                    });
                    // On to its buttons, once they are there.
                    WidgetsBinding.instance.addPostFrameCallback((_) => enter(_toolsFocus));
                  },
                ),
                  ),
                ),
                const SizedBox(width: 6),
                if (s.kind == DocKind.slides) PillButton(palette: _p, label: 'Present', icon: Icons.play_arrow_rounded, onTap: () => present(_ctx, s)),
                const SizedBox(width: 6),
                IconButton(tooltip: 'Find and replace (Ctrl+H)', icon: const Icon(Icons.search_rounded, size: 18), onPressed: () => setState(() {
                      _find = !_find;
                      _replace = true;
                    })),
                IconButton(
                    tooltip: 'Comments and changes',
                    icon: Badge(isLabelVisible: s.comments.isNotEmpty, label: Text('${s.comments.length}'), child: const Icon(Icons.forum_outlined, size: 18)),
                    onPressed: () {
                      setState(() => _review = !_review);
                      s.refreshComments();
                      s.refreshChanges();
                    }),
              ]),
            ),
            if (!low) tools,
            ])),
            if (!low && find != null) find,
            if (s.kind == DocKind.sheet) FormulaBar(key: ValueKey(s), palette: _p, session: s, page: _pageFocus, dense: low),
            Expanded(
              child: Stack(children: [
                Positioned.fill(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (!low && slides != null) slides,
                    if (!low && headings != null) headings,
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Expanded(child: doc),
                        if (!low && notes != null) notes,
                      ]),
                    ),
                    if (!narrow) ...panels,
                  ]),
                ),
                // Folded away: these lie over the document and take none of it.
                if (low && (slides ?? headings) != null) Positioned(top: 0, bottom: 0, left: 0, child: Row(children: [if (slides != null) sheet(slides), if (headings != null) sheet(headings)])),
                if (low && notes != null) Positioned(left: 0, right: 0, bottom: 0, child: sheet(notes)),
                if (narrow && panels.isNotEmpty) Positioned(top: 0, bottom: 0, right: 0, child: sheet(Row(children: panels))),
                if (low && _ribbonOpen) Positioned(top: 0, left: 8, right: 8, child: sheet(tools, radius: 12)),
                if (low && find != null) Positioned(top: 0, left: 0, right: 0, child: sheet(find)),
                if (low && (s.fontNote != null || s.csvNote != null))
                  Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: sheet(Column(mainAxisSize: MainAxisSize.min, children: [if (s.fontNote != null) _fontNote(s), if (s.csvNote != null) _csvNote(s)]))),
              ]),
            ),
            if (!low && s.kind == DocKind.sheet) SheetTabs(doer: d),
            if (!low && s.fontNote != null) _fontNote(s),
            if (!low && s.csvNote != null) _csvNote(s),
            // One row for both in a small window.
            if (low && s.kind == DocKind.sheet)
              Row(children: [Expanded(flex: 2, child: SheetTabs(doer: d)), Expanded(flex: 3, child: status)])
            else if (low && s.kind == DocKind.slides)
              Row(children: [
                fold('Slides', _slidesOpen, () => setState(() => _slidesOpen = !_slidesOpen)),
                fold('Notes', _notesOpen, () {
                  if (!notesShown.value) {
                    toggleNotes();
                  } else {
                    setState(() => _notesOpen = !_notesOpen);
                  }
                }),
                Expanded(child: status),
              ])
            else
              status,
          ]),
          Positioned.fill(child: LoWindows(palette: _p, session: s)),
        ]),
      );
    });
  }
}

/// "report.docx" offered as "report (copy).docx".
String copyName(String path) {
  final name = path.split('/').last, dot = name.lastIndexOf('.');
  return dot < 0 ? '$name (copy)' : '${name.substring(0, dot)} (copy)${name.substring(dot)}';
}
