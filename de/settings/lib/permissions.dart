// Permissions: what Touchstone lets each app do. The broker decides and keeps
// the truth; this page asks it, changes it, and says when a change holds.
// Nothing polls: the broker pushes "changed".

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

/// The folders the broker can give, as it names them.
const folderNames = <String, String>{
  'desktop': 'Desktop',
  'documents': 'Documents',
  'downloads': 'Downloads',
  'music': 'Music',
  'pictures': 'Pictures',
  'videos': 'Videos',
  'home': 'Home folder',
};

String permissionLabel(String permission) {
  if (permission.startsWith('files:')) {
    final f = permission.substring(6);
    return f == 'home' ? 'Home folder' : '${folderNames[f] ?? f} folder';
  }
  return switch (permission) {
    'camera' => 'Camera',
    'microphone' => 'Microphone',
    'screen' => 'See the screen',
    'clipboard' => 'Read what you copy',
    'network' => 'Internet',
    'input' => 'Keys and mouse',
    'location' => 'Location',
    'notifications' => 'Notifications',
    _ => permission,
  };
}

/// When a change is true, in words.
String effectLine(AccessEffect effect, String name) => switch (effect) {
      AccessEffect.now => 'Changed. It is true now.',
      AccessEffect.openFilesStay => 'Changed. Files $name already has open stay open until you close it.',
      AccessEffect.needsRestart => 'Not finished yet. Close and reopen $name to finish.',
    };

String lengthWords(int secs) => secs < 60
    ? '$secs s'
    : secs < 3600
        ? '${secs ~/ 60} min'
        : '${secs ~/ 3600} h ${(secs % 3600) ~/ 60} min';

String clock(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

String dayWords(DateTime day, DateTime now) {
  final ago = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(day.year, day.month, day.day)).inDays;
  return switch (ago) { 0 => 'Today', 1 => 'Yesterday', _ => '${day.day} ${_months[day.month - 1]}' };
}

DateTime _date(AdminEntry e) => DateTime.fromMillisecondsSinceEpoch(e.at.toInt() * 1000);

/// What turning X11 on gives an app.
const _x11Risk = 'X11 has no walls between apps. This app could see your other X11 apps, read what you type there, type and click in them, and read the clipboard while you use one. With an X11 terminal open, it could run commands as you. It can also come to the front and look like another app.';

String _plain(Object e) => '$e'.replaceFirst(RegExp(r'^\w*Exception\((.*)\)$'), r'$1');

enum PermissionsTab { apps, activity }

/// What the broker last said. One per window; it listens once.
class PermissionsModel extends ChangeNotifier {
  /// Null until the first answer.
  bool? running;
  List<AdminApp> apps = const [];
  List<AdminEntry> activity = const [];
  String? storeBroken;
  /// The last thing that went wrong, for the person.
  String? error;
  PermissionsTab tab = PermissionsTab.apps;
  String? selected;
  /// In a narrow window: the chosen app instead of the list.
  bool showDetail = false;
  String query = '';
  /// Changes to an app that don't fully hold yet, or did just now.
  final notes = <String, AccessEffect>{};
  /// Apps whose waiting note was made while they ran: closing them ends it.
  final _ran = <String>{};
  /// The app a change is being made to: the broker may wait to hear that a
  /// stream is over before it answers.
  String? busy;

  StreamSubscription<AdminNews>? _events;
  bool _visible = false;
  bool _loading = false;
  bool _again = false;
  bool _closed = false;

  AdminApp? get app => apps.where((a) => a.id == selected).firstOrNull;

  /// The page came on screen.
  Future<void> show() async {
    _visible = true;
    _events ??= adminEvents().listen((news) {
      if (news == AdminNews.gone) {
        running = false;
        apps = const [];
        activity = const [];
        notes.clear();
        _notify();
      } else {
        if (_visible) reload();
      }
    });
    await reload();
  }

  /// Off screen nothing is read: it is all read anew when it comes back.
  void hide() => _visible = false;

  Future<void> reload() async {
    if (_loading) {
      _again = true;
      return;
    }
    _loading = true;
    do {
      _again = false;
      try {
        final snapshot = await adminSnapshot();
        final log = await adminActivity();
        running = true;
        apps = snapshot.apps;
        storeBroken = snapshot.storeBroken;
        activity = log;
        // Closed apps have nothing left to finish.
        notes.removeWhere((id, effect) => effect != AccessEffect.now && _ran.contains(id) && !apps.any((a) => a.id == id && a.running));
        if (app == null) {
          selected = (apps.where((a) => !a.full).firstOrNull ?? apps.firstOrNull)?.id;
          showDetail = false;
        }
      } catch (_) {
        running = false;
        apps = const [];
        activity = const [];
      }
      _notify();
    } while (_again && !_closed);
    _loading = false;
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  void set(void Function() change) {
    change();
    _notify();
  }

  /// Make a change, keep what the broker says about when it holds, and read
  /// back what is now true.
  Future<String?> change(String id, Future<AccessEffect> Function() make) async {
    String? failed;
    error = null;
    busy = id;
    if (apps.any((a) => a.id == id && a.running)) _ran.add(id);
    _notify();
    try {
      var effect = await make();
      // Something still waiting for a restart stays waiting.
      final before = notes[id];
      if (before != null && before.index > effect.index) effect = before;
      notes[id] = effect;
    } catch (e) {
      failed = _plain(e);
      error = 'Couldn\'t change that: $failed';
    }
    busy = null;
    await reload();
    return failed;
  }

  Future<void> startOver() async {
    try {
      await adminReset();
      error = null;
    } catch (e) {
      error = 'Couldn\'t start over: ${_plain(e)}';
    }
    await reload();
  }

  @override
  void dispose() {
    _closed = true;
    _events?.cancel();
    super.dispose();
  }
}

class PermissionsPage extends StatefulWidget {
  const PermissionsPage({super.key, required this.model, required this.palette});
  final PermissionsModel model;
  final ForgePalette palette;

  @override
  State<PermissionsPage> createState() => _PermissionsPageState();
}

class _PermissionsPageState extends State<PermissionsPage> {
  late final AppLifecycleListener _life;

  PermissionsModel get model => widget.model;
  ForgePalette get p => widget.palette;

  @override
  void initState() {
    super.initState();
    // Coming back to the window: apps may have been installed meanwhile.
    _life = AppLifecycleListener(onResume: model.reload);
    model.show();
  }

  @override
  void dispose() {
    _life.dispose();
    model.hide();
    super.dispose();
  }

  TextStyle get _dim => TextStyle(color: p.dimText, fontSize: 12.5, height: 1.4);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: model,
        builder: (context, _) {
          if (model.running == null) return const SizedBox();
          if (model.running == false) return _down();
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (model.storeBroken != null) _brokenStore(),
            if (model.error != null) _banner(Icons.error_outline_rounded, model.error!, null),
            Expanded(child: LayoutBuilder(builder: (context, box) => _panes(box.maxWidth >= 640))),
          ]);
        },
      );

  Widget _down() => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.shield_outlined, size: 40, color: p.dimText),
            const SizedBox(height: 14),
            Text('Touchstone isn\'t running', textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: p.text)),
            const SizedBox(height: 6),
            Text('Permissions can\'t be shown or changed until it is. It is the service that decides what contained apps may do.',
                textAlign: TextAlign.center, style: _dim),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: model.reload, child: const Text('Try again')),
          ]),
        ),
      );

  Widget _banner(IconData icon, String text, Widget? action) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 11, 10, 11),
          decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(16)),
          child: Row(children: [
            Icon(icon, size: 20, color: p.onAccent),
            const SizedBox(width: 12),
            Expanded(child: Text(text, style: TextStyle(color: p.onAccent, fontSize: 13, fontWeight: FontWeight.w600))),
            if (action != null) Theme(data: Theme.of(context).copyWith(colorScheme: Theme.of(context).colorScheme.copyWith(primary: p.onAccent)), child: action),
          ]),
        ),
      );

  Widget _brokenStore() => _banner(
        Icons.warning_amber_rounded,
        'The permission list can\'t be read, so contained apps are refused everything.',
        TextButton(
          onPressed: () async {
            if (await _confirm('Start over?', 'Every choice made so far is forgotten, and apps will ask again.', 'Start over')) {
              await model.startOver();
            }
          },
          child: const Text('Start over'),
        ),
      );

  Future<bool> _confirm(String title, String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SizedBox(width: 380, child: Text(text)),
          actions: [
            TextButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(yes)),
          ],
        ),
      ) ??
      false;

  Widget _panes(bool wide) {
    if (wide) {
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(width: 250, child: _list(wide)),
        const SizedBox(width: 18),
        Expanded(child: model.tab == PermissionsTab.activity ? _activity() : _detail(wide)),
      ]);
    }
    if (model.tab == PermissionsTab.apps && model.showDetail && model.app != null) return _detail(wide);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (model.tab == PermissionsTab.activity) ...[
        _tabs(),
        const SizedBox(height: 10),
        Expanded(child: _activity()),
      ] else
        Expanded(child: _list(wide)),
    ]);
  }

  Widget _tabs() => Material(
        color: p.hover,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Row(children: [
            for (final (t, label) in const [(PermissionsTab.apps, 'Apps'), (PermissionsTab.activity, 'Activity')])
              Expanded(
                child: Semantics(
                  selected: model.tab == t,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: model.tab == t ? p.text : p.dimText,
                      backgroundColor: model.tab == t ? p.selected : Colors.transparent,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                      minimumSize: const Size(0, 36),
                    ),
                    onPressed: () {
                      model.set(() => model.tab = t);
                      // Attempts are noted without a word to us.
                      if (t == PermissionsTab.activity) model.reload();
                    },
                    child: Text(label, style: TextStyle(fontWeight: model.tab == t ? FontWeight.w800 : FontWeight.w500)),
                  ),
                ),
              ),
          ]),
        ),
      );

  // ---- the list of apps ---------------------------------------------------------

  Widget _list(bool wide) {
    final q = model.query.trim().toLowerCase();
    final found = [for (final a in model.apps) if (q.isEmpty || a.name.toLowerCase().contains(q)) a];
    final boxed = [for (final a in found) if (!a.full) a];
    final full = [for (final a in found) if (a.full) a];
    final items = <Object>[
      if (boxed.isNotEmpty) 'Contained',
      ...boxed,
      if (full.isNotEmpty) 'Full access',
      ...full,
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _tabs(),
      const SizedBox(height: 8),
      if (model.apps.length > 8)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: TextFormField(
            initialValue: model.query,
            style: const TextStyle(fontSize: 13.5),
            decoration: const InputDecoration(hintText: 'Search apps', prefixIcon: Icon(Icons.search_rounded, size: 18)),
            onChanged: (v) => model.set(() => model.query = v),
          ),
        ),
      Expanded(
        child: items.isEmpty
            ? Align(alignment: Alignment.topLeft, child: Padding(padding: const EdgeInsets.all(12), child: Text(q.isEmpty ? 'No apps yet.' : 'No app by that name.', style: _dim)))
            // Its own Material, clipped: the rows' fill stays inside the list.
            : Material(
                type: MaterialType.transparency,
                clipBehavior: Clip.hardEdge,
                child: ListView.builder(
                  key: const PageStorageKey('permission-apps'),
                  padding: const EdgeInsets.only(bottom: 18),
                  itemCount: items.length,
                  itemBuilder: (context, i) {
                    final item = items[i];
                    if (item is String) return Padding(padding: const EdgeInsets.fromLTRB(12, 12, 12, 6), child: Text(item, style: _dim));
                    final a = item as AdminApp;
                    final on = wide && model.tab == PermissionsTab.apps && a.id == model.selected;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: ListTile(
                        dense: true,
                        selected: on,
                        selectedTileColor: p.selected,
                        hoverColor: p.hover,
                        focusColor: p.selected,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 11),
                        horizontalTitleGap: 12,
                        leading: _Tile(id: a.id, name: a.name, size: 34),
                        title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                        subtitle: Text(_summary(a), maxLines: 1, overflow: TextOverflow.ellipsis, style: _dim),
                        onTap: () => model.set(() {
                          model.selected = a.id;
                          model.tab = PermissionsTab.apps;
                          model.showDetail = true;
                          model.error = null;
                          // "True now" was news; what still waits stays.
                          model.notes.removeWhere((_, e) => e == AccessEffect.now);
                        }),
                      ),
                    );
                  },
                ),
              ),
      ),
    ]);
  }

  String _summary(AdminApp a) {
    if (a.full) return 'Everything';
    final has = [
      if (a.camera == AdminSetting.always) 'camera',
      if (a.microphone == AdminSetting.always) 'microphone',
      if (a.flatpak && a.location == AdminSetting.always) 'location',
      for (final f in a.folders) folderNames[f] ?? f,
      if (a.network && !a.flatpak) 'internet',
    ];
    if (has.isEmpty) return a.flatpak ? 'Flatpak' : 'Nothing allowed';
    final text = has.join(', ');
    return '${text[0].toUpperCase()}${text.substring(1)}';
  }

  // ---- one app -------------------------------------------------------------------

  String _from(AdminApp a) => switch (a.source) {
        AdminSource.package => 'Installed as a package',
        AdminSource.downloaded => 'Installed from a downloaded file',
        AdminSource.downloadedFile => 'A downloaded program',
        AdminSource.website => 'A website app',
        AdminSource.flatpak => 'A Flatpak',
        AdminSource.program => 'A program seen using something',
        AdminSource.unknown => 'Where it came from isn\'t known',
      };

  String _lastUse(AdminApp a, String permission) {
    final e = model.activity
        .where((e) => e.app == a.id && e.permission == permission && (e.outcome == AdminOutcome.used || e.outcome == AdminOutcome.allowed || e.outcome == AdminOutcome.blocked))
        .firstOrNull;
    if (e == null) return 'Not used in the last 30 days';
    final at = _date(e);
    final day = dayWords(at, DateTime.now());
    final when = '${day == 'Today' || day == 'Yesterday' ? day.toLowerCase() : 'on $day'} at ${clock(at)}';
    return e.outcome == AdminOutcome.blocked ? 'Blocked $when' : 'Used $when';
  }

  Widget _detail(bool wide) {
    final a = model.app;
    if (a == null) return Text('Choose an app.', style: _dim);
    final note = model.notes[a.id];
    final working = model.busy == a.id;
    final off = model.storeBroken != null;
    final boxedByUs = !a.full && !a.flatpak;
    final scroll = SingleChildScrollView(
      // Another app starts at the top.
      key: ValueKey('detail-${a.id}'),
      padding: const EdgeInsets.only(bottom: 20, right: 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!wide)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextButton.icon(
                autofocus: true,
                style: TextButton.styleFrom(foregroundColor: p.text),
                onPressed: () => model.set(() => model.showDetail = false),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('All apps'),
              ),
            ),
          ),
        LayoutBuilder(builder: (context, box) {
          final head = Row(children: [
            _Tile(id: a.id, name: a.name, size: 52),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 22, height: 1.2, fontWeight: FontWeight.w600, color: p.text)),
                Text(_from(a), style: _dim),
              ]),
            ),
          ]);
          if (a.full) return head;
          final all = FilledButton.tonal(
            onPressed: off ? null : () => _takeAll(a),
            child: const Text('Take everything back'),
          );
          return box.maxWidth >= 430
              ? Row(children: [Expanded(child: head), const SizedBox(width: 10), all])
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [head, const SizedBox(height: 10), all]);
        }),
        const SizedBox(height: 16),
        _note(a),
        const SizedBox(height: 10),
        if (a.full) ..._fullRows() else ..._rows(a, off),
        if (boxedByUs) _advanced(a, off),
        if (a.movable) ...[
          const SizedBox(height: 14),
          if (a.full)
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonal(onPressed: off ? null : () => _contain(a), child: const Text('Contain this app')),
            )
          else
            _row(
              'Full access',
              'Runs outside the box, as you.${a.needsPassword ? ' Needs your password.' : ''}',
              FilledButton.tonal(onPressed: off ? null : () => _giveFull(a), child: const Text('Give full access…')),
            ),
        ],
        const SizedBox(height: 14),
        _row(
          'Forget this app\'s permissions',
          a.running ? 'Close ${a.name} first' : 'It will ask again next time, and its files stay.',
          FilledButton.tonal(onPressed: off || a.running ? null : () => _forget(a), child: const Text('Forget')),
        ),
      ]),
    );
    // What became of the last change stays on screen, wherever one is in the
    // list.
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: scroll),
      if (working || note != null)
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 14),
          child: Semantics(
            liveRegion: true,
            child: _card(Row(children: [
              Icon(working ? Icons.hourglass_top_rounded : note == AccessEffect.now ? Icons.check_rounded : Icons.restart_alt_rounded, size: 19, color: p.accent),
              const SizedBox(width: 11),
              Expanded(child: Text(working ? 'Changing it…' : effectLine(note!, a.name), style: TextStyle(color: p.text, fontSize: 13, fontWeight: FontWeight.w600))),
            ])),
          ),
        ),
    ]);
  }

  Widget _note(AdminApp a) {
    final (String title, String text) = a.full
        ? (
            'Touchstone can\'t limit this app',
            'It runs with your full account, like any classic Linux program. It can read your files and see what you copy.'
                '${a.movable ? '' : a.source == AdminSource.program ? ' It has no menu entry to start it in a box.' : ' Its menu entry starts it directly, so it can\'t be put in a box here.'}',
          )
        : a.flatpak
            ? ('Contained by Flatpak', 'What it asks for through the desktop is set here. Its files and internet are set by Flatpak itself.')
            : ('Contained', 'It runs in its own box and gets only what is listed here.');
    final fg = a.full ? p.onAccent : p.text;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 13, 18, 13),
      decoration: BoxDecoration(color: a.full ? p.accent : p.card, borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 13.5)),
        const SizedBox(height: 2),
        Text(text, style: TextStyle(color: fg, fontSize: 13, height: 1.4)),
      ]),
    );
  }

  Widget _card(Widget child) => Container(
        constraints: const BoxConstraints(minHeight: 54),
        padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
        decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(15)),
        child: child,
      );

  /// A title with what it means, and its control beside it or, in little room,
  /// under it.
  Widget _row(String title, String text, Widget control) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: _card(LayoutBuilder(builder: (context, box) {
          final words = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontSize: 13.5)),
            Text(text, style: _dim),
          ]);
          return box.maxWidth >= 360
              ? Row(children: [Expanded(child: words), const SizedBox(width: 12), control])
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [words, const SizedBox(height: 7), control]);
        })),
      );

  Widget _fixed(String title, String text, String value) => _row(
        title,
        text,
        Padding(padding: const EdgeInsets.only(right: 8), child: Text(value, style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontSize: 13))),
      );

  Widget _pick<T>(String label, T value, Map<T, String> options, void Function(T)? changed) => Semantics(
        label: label,
        child: Container(
          width: 156,
          height: 38,
          padding: const EdgeInsets.only(left: 13, right: 6),
          decoration: BoxDecoration(color: p.hover, borderRadius: BorderRadius.circular(12)),
          child: DropdownButton<T>(
            key: ValueKey('pick-$label'),
            isExpanded: true,
            value: value,
            underline: const SizedBox(),
            borderRadius: BorderRadius.circular(14),
            dropdownColor: p.surface,
            focusColor: p.selected,
            style: weighted(600, size: 13, color: p.text),
            iconEnabledColor: p.dimText,
            items: [for (final e in options.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
            onChanged: changed == null
                ? null
                : (v) {
                    if (v != null && v != value) changed(v);
                  },
          ),
        ),
      );

  void _set(AdminApp a, String permission, AdminSetting setting) =>
      model.change(a.id, () => adminSet(app: a.id, permission: permission, setting: setting));

  /// Ask each time, always, or never. What is never given for good has no
  /// "Always".
  Widget _asked(AdminApp a, String permission, String text, AdminSetting value, bool off, {bool always = true}) => _row(
        permissionLabel(permission),
        text,
        _pick<AdminSetting>(
          permissionLabel(permission),
          value,
          {AdminSetting.ask: 'Ask', if (always) AdminSetting.always: 'Always', AdminSetting.never: 'Never'},
          off ? null : (v) => _set(a, permission, v),
        ),
      );

  Widget _allowed(AdminApp a, String permission, String text, bool value, bool off) => _row(
        permissionLabel(permission),
        text,
        _pick<bool>(
          permissionLabel(permission),
          value,
          const {true: 'Allowed', false: 'Blocked'},
          off ? null : (v) => _set(a, permission, v ? AdminSetting.always : AdminSetting.never),
        ),
      );

  List<Widget> _rows(AdminApp a, bool off) => [
        _asked(a, 'camera', _lastUse(a, 'camera'), a.camera, off),
        _asked(a, 'microphone', _lastUse(a, 'microphone'), a.microphone, off),
        _asked(a, 'screen', 'Never given for good: you are asked again', a.screen, off, always: false),
        if (!a.flatpak) ...[
          _files(a, off),
          _allowed(a, 'network', 'Includes your home network, and opening links and files in other apps', a.network, off),
        ],
        _allowed(a, 'notifications', a.flatpak ? 'Messages on your screen' : 'Messages on your screen, from its next start', a.notifications, off),
        // A box can't reach the location portal (touchstone's portal_rules).
        if (a.flatpak)
          _asked(a, 'location', _lastUse(a, 'location'), a.location, off)
        else ...[
          _fixed('Location', 'It can\'t ask this computer where it is', 'Not possible'),
          _fixed('Read what you copy', 'Once you have clicked or typed in its window', 'While you use it'),
          _fixed('Keys and mouse', 'It can\'t listen to or type into other apps', 'Not possible'),
        ],
      ];

  Widget _files(AdminApp a, bool off) {
    final more = [for (final f in folderNames.keys) if (!a.folders.contains(f)) f];
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: _card(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Files', style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontSize: 13.5)),
              Text(a.folders.isEmpty ? 'None of your folders' : 'Only the folders below', style: _dim),
            ]),
          ),
          const SizedBox(width: 10),
          MenuAnchor(
            menuChildren: [
              for (final f in more)
                MenuItemButton(
                  leadingIcon: Icon(f == 'home' ? Icons.home_rounded : Icons.folder_rounded, size: 18),
                  onPressed: () => _set(a, 'files:$f', AdminSetting.always),
                  child: Text(f == 'home' ? 'Home folder (everything not hidden)' : folderNames[f]!),
                ),
            ],
            builder: (context, menu, _) => FilledButton.tonalIcon(
              onPressed: off || more.isEmpty ? null : () => menu.isOpen ? menu.close() : menu.open(),
              icon: const Icon(Icons.add_rounded, size: 17),
              label: const Text('Add folder'),
            ),
          ),
        ]),
        for (final f in a.folders)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(children: [
              Icon(f == 'home' ? Icons.home_rounded : Icons.folder_rounded, size: 18, color: p.dimText),
              const SizedBox(width: 10),
              Expanded(child: Text(f == 'home' ? 'Home folder (everything not hidden)' : folderNames[f] ?? f, style: TextStyle(color: p.text, fontSize: 13))),
              IconButton(
                tooltip: 'Remove ${folderNames[f] ?? f}',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                onPressed: off ? null : () => _set(a, 'files:$f', AdminSetting.ask),
                icon: const Icon(Icons.close_rounded),
              ),
            ]),
          ),
      ])),
    );
  }

  List<Widget> _fullRows() => [
        _fixed('Files', 'Everything your account can read and change', 'Yes'),
        _fixed('Camera and microphone', 'Whenever it likes', 'Yes'),
        _fixed('The screen, what you copy, your keys', 'As any program of yours can', 'Yes'),
        _fixed('Internet', 'Any address', 'Yes'),
      ];

  Widget _advanced(AdminApp a, bool off) {
    void flags({bool? x11, bool? userns, bool? gpu}) {
      final wanted = (x11: x11 ?? a.x11, userns: userns ?? a.userns, gpu: gpu ?? a.gpu);
      // Weakening the box takes the password where full access would.
      final weakens = wanted.x11 && !a.x11 || wanted.userns && !a.userns;
      Future<AccessEffect> send(Uint8List? password) =>
          adminSetRisks(app: a.id, x11: wanted.x11, userns: wanted.userns, gpu: wanted.gpu, password: password);
      if (weakens && a.needsPassword) {
        showDialog<void>(
          context: context,
          builder: (_) => _PasswordDialog(
            model: model,
            app: a,
            title: x11 == true ? 'Let ${a.name} use X11?' : 'Let ${a.name} make its own sandboxes?',
            body: x11 == true
                ? _x11Risk
                : 'This exposes far more of the system\'s core to the app.',
            action: 'Turn on',
            apply: send,
          ),
        );
      } else {
        model.change(a.id, () => send(null));
      }
    }

    Widget flag(String title, String risk, bool value, void Function(bool) set) => SwitchListTile(
          dense: true,
          title: Text(title, style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
          subtitle: Text(risk, style: _dim),
          value: value,
          onChanged: off ? null : set,
        );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: p.card,
        borderRadius: BorderRadius.circular(15),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: PageStorageKey('advanced-${a.id}'),
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text('Advanced', style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
          children: [
            flag('Graphics card', 'Lets it reach the graphics driver, a large piece of the system that can have holes.', a.gpu, (v) => flags(gpu: v)),
            flag('X11 windows', _x11Risk, a.x11, (v) => flags(x11: v)),
            flag('Its own sandboxes (user namespaces)', 'Browsers need this; it exposes far more of the system\'s core to the app.', a.userns, (v) => flags(userns: v)),
          ],
        ),
      ),
    );
  }

  Future<void> _takeAll(AdminApp a) async {
    final sure = await _confirm('Take everything back from ${a.name}?', 'Camera, microphone, folders, internet and the rest are all blocked until you allow them again.', 'Take back');
    if (!sure) return;
    await model.change(a.id, () async {
      var effect = await adminTakeEverything(app: a.id);
      // The named risks are things it was given too.
      if (a.x11 || a.userns) {
        final other = await adminSetRisks(app: a.id, x11: false, userns: false, gpu: a.gpu);
        if (other.index > effect.index) effect = other;
      }
      return effect;
    });
  }

  Future<void> _contain(AdminApp a) => model.change(a.id, () => adminSetFull(app: a.id, full: false));

  Future<void> _giveFull(AdminApp a) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _PasswordDialog(
        model: model,
        app: a,
        title: '${a.name} could do anything you can',
        body: 'Read and delete your files, use your camera, microphone and screen, see passwords you copy, and use the internet. '
            'You can put it back in its box later, but that can\'t undo what it did.'
            // Unpacked from a .deb or .rpm: it runs where nothing can gain rights.
            '${a.id.startsWith('unpacked.') ? ' Anything in it that asks for the administrator password will not work.' : ''}',
        action: 'Give full access',
        apply: (password) => adminSetFull(app: a.id, full: true, password: password),
      ),
    );
  }

  Future<void> _forget(AdminApp a) async {
    final sure = await _confirm('Forget ${a.name}\'s permissions?', 'It will ask again next time, and its files stay.', 'Forget');
    if (!sure) return;
    final failed = await model.change(a.id, () async {
      await adminForget(app: a.id);
      return AccessEffect.now;
    });
    // It was started since the page was drawn.
    if (failed != null && failed.contains('close the app first')) model.set(() => model.error = 'Close ${a.name} first');
  }

  // ---- activity --------------------------------------------------------------------

  Widget _activity() {
    final now = DateTime.now();
    final names = {for (final a in model.apps) a.id: a.name};
    final items = <Object>[];
    String? day;
    for (final e in model.activity) {
      final d = dayWords(_date(e), now);
      if (d != day) items.add(day = d);
      items.add(e);
    }
    return ListView.builder(
      key: const PageStorageKey('permission-activity'),
      padding: const EdgeInsets.only(bottom: 26, right: 2),
      itemCount: items.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Who used what', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: p.text)),
            const SizedBox(height: 2),
            Text('Kept on this computer for 30 days, then deleted. Contained apps can\'t read or change it.', style: _dim),
            if (items.isEmpty) Padding(padding: const EdgeInsets.only(top: 18), child: Text('Nothing yet.', style: _dim)),
          ]);
        }
        final item = items[i - 1];
        if (item is String) return Padding(padding: const EdgeInsets.fromLTRB(2, 16, 2, 7), child: Text(item, style: _dim.copyWith(fontWeight: FontWeight.w600)));
        return _entry(item as AdminEntry, names[item.app] ?? item.app);
      },
    );
  }

  Widget _entry(AdminEntry e, String name) {
    final blocked = e.outcome == AdminOutcome.blocked;
    final result = switch (e.outcome) {
      AdminOutcome.allowed => 'Allowed',
      AdminOutcome.blocked => 'Blocked',
      AdminOutcome.used => 'Used for ${lengthWords(e.seconds.toInt())}',
      AdminOutcome.takenBack => 'Taken back',
      AdminOutcome.fullAccess => 'Full access',
    };
    final time = Text(clock(_date(e)), style: TextStyle(color: p.text, fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()]));
    final who = Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.text, fontSize: 13, fontWeight: FontWeight.w600));
    final what = Text(permissionLabel(e.permission), style: TextStyle(color: p.text, fontSize: 13));
    final how = Row(mainAxisSize: MainAxisSize.min, children: [
      if (blocked) Padding(padding: const EdgeInsets.only(right: 5), child: Icon(Icons.block_rounded, size: 15, color: p.text)),
      Text(result, style: blocked ? TextStyle(color: p.text, fontSize: 12.5, fontWeight: FontWeight.w700) : _dim),
    ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
        decoration: BoxDecoration(color: blocked ? p.accent.withValues(alpha: 0.28) : p.card, borderRadius: BorderRadius.circular(14)),
        child: LayoutBuilder(
          builder: (context, box) => box.maxWidth >= 430
              ? Row(children: [SizedBox(width: 52, child: time), SizedBox(width: 130, child: who), const SizedBox(width: 8), Expanded(child: what), how])
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [SizedBox(width: 52, child: time), Expanded(child: who)]),
                  const SizedBox(height: 2),
                  Row(children: [Expanded(child: what), how]),
                ]),
        ),
      ),
    );
  }
}

/// A letter on the app's own colour.
class _Tile extends StatelessWidget {
  const _Tile({required this.id, required this.name, required this.size});
  final String id;
  final String name;
  final double size;

  static const _colours = [
    (Color(0xFF8FA3E6), Color(0xFF5A6BB8)),
    (Color(0xFFE59BB0), Color(0xFFA85F86)),
    (Color(0xFFE5B872), Color(0xFFAF7436)),
    (Color(0xFFAAB0C6), Color(0xFF727A96)),
    (Color(0xFF7FC2B4), Color(0xFF3F8578)),
    (Color(0xFFA89BE0), Color(0xFF6C60AC)),
  ];

  @override
  Widget build(BuildContext context) {
    final (top, bottom) = _colours[id.codeUnits.fold(0, (a, b) => a + b) % _colours.length];
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * 0.3),
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, bottom]),
        ),
        child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase(), style: TextStyle(color: Colors.white, fontSize: size * 0.42, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

/// Full access, X11 or user namespaces: says what it means and, where the
/// broker wants it, takes the password. It is in the field only until it has
/// been sent.
class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog(
      {required this.model, required this.app, required this.title, required this.body, required this.action, required this.apply});
  final PermissionsModel model;
  final AdminApp app;
  final String title, body, action;
  final Future<AccessEffect> Function(Uint8List? password) apply;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _password = TextEditingController();
  final _focus = FocusNode();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _password.clear();
    _password.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _give() async {
    if (_busy) return;
    final a = widget.app;
    Uint8List? bytes;
    if (a.needsPassword) {
      if (_password.text.isEmpty) return;
      bytes = utf8.encode(_password.text);
      _password.clear();
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final failed = await widget.model.change(a.id, () => widget.apply(bytes));
    bytes?.fillRange(0, bytes.length, 0);
    if (!mounted) return;
    if (failed == null) {
      Navigator.pop(context);
      return;
    }
    // Said here, not behind the dialog.
    widget.model.set(() => widget.model.error = null);
    setState(() {
      _busy = false;
      _error = failed.contains('needs the user\'s password')
          ? 'That password isn\'t right.'
          : failed.contains('too many')
              ? 'Too many wrong passwords. Wait a minute.'
              : failed;
    });
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.app;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.body),
          if (a.needsPassword) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _password,
              focusNode: _focus,
              autofocus: true,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Your password'),
              onSubmitted: (_) => _give(),
            ),
          ],
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Semantics(liveRegion: true, child: Text(_error!, style: const TextStyle(fontWeight: FontWeight.w700)))),
        ]),
      ),
      actions: [
        TextButton(autofocus: !a.needsPassword, onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _give, child: Text(widget.action)),
      ],
    );
  }
}
