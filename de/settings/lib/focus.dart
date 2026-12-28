// The Focus page: what is on now, the profiles (`[[focus_profiles]]` in
// forge.toml) and the record of time spent in Focus.

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';

import 'main.dart';
import 'pages.dart';

const _days = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

String _minutes(int m) => m < 60 ? '$m min' : (m % 60 == 0 ? '${m ~/ 60} h' : '${m ~/ 60} h ${m % 60} min');

/// "9:00" or "17:30"; anything else can't start a schedule.
bool validTime(String s) => RegExp(r'^([01]?\d|2[0-3]):[0-5]\d$').hasMatch(s.trim());

FocusProfile newProfile(String name) => FocusProfile(
      name: name,
      minutes: 60,
      allowUrgent: true,
      allowApps: [],
      allowPeople: [],
      distracting: [],
      workMinutes: 0,
      breakMinutes: 5,
      days: [],
      start: '09:00',
      end: '17:00',
    );

class FocusPage extends StatefulWidget {
  const FocusPage({super.key, required this.m});
  final SettingsModel m;

  /// The installed apps, for the two lists (tests give their own).
  static Future<List<DesktopApp>> Function(String iconTheme) installed = (theme) => desktopApps(iconTheme: theme);

  @override
  State<FocusPage> createState() => _FocusPageState();
}

class _FocusPageState extends State<FocusPage> {
  List<DesktopApp> _apps = const [];
  FocusTotals? _totals;
  bool _wasOn = false;
  String? _error;

  SettingsModel get m => widget.m;

  @override
  void initState() {
    super.initState();
    FocusPage.installed(m.config.appearance.iconTheme).then((a) {
      if (mounted) setState(() => _apps = a);
    }).catchError((_) {});
    _wasOn = m.system?.focus != null;
    _readRecord();
  }

  @override
  void didUpdateWidget(FocusPage old) {
    super.didUpdateWidget(old);
    // A session that just ended is in the record now.
    final on = m.system?.focus != null;
    if (_wasOn && !on) _readRecord();
    _wasOn = on;
  }

  Future<void> _readRecord() async {
    try {
      final r = await daemonRequest(req: const Request.focusRecord());
      if (r case Reply_FocusRecord(field0: final t)) {
        if (mounted) setState(() => _totals = t);
      }
    } catch (_) {
      // No daemon (not in a Forge session): nothing to show.
    }
  }

  Future<void> _ask(Request r) async {
    final error = await m.daemonResult(r);
    if (mounted) setState(() => _error = error);
    await _readRecord();
  }

  void _set(VoidCallback change) {
    change();
    m.changed();
  }

  String _appName(String id) => _apps.where((a) => a.id == id).firstOrNull?.name ?? id;

  @override
  Widget build(BuildContext context) {
    final p = m.palette;
    final dim = TextStyle(color: p.dimText, fontSize: 12);
    final on = m.system?.focus;
    final profiles = m.config.focusProfiles;
    final t = _totals;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Section(m: m, title: 'Now', children: [
        ListTile(
          leading: Icon(Icons.center_focus_strong_rounded, color: on == null ? p.dimText : p.accent),
          title: Text(on == null ? 'Focus is off' : '${on.profile} is on'),
          subtitle: Text(
            _error ??
                (on == null
                    ? 'Start a profile below, use quick settings, or run: hearthctl focus on'
                    : [
                        if (on.onBreak) 'On a break' else if (on.minutesLeft != null) '${_minutes(on.minutesLeft!)} left' else 'Until you turn it off',
                        '${on.held} held for later',
                      ].join(' · ')),
            style: dim,
          ),
          trailing: on == null ? null : FilledButton.tonal(onPressed: () => _ask(const Request.setFocus(enabled: false, profile: '')), child: const Text('Turn off')),
        ),
      ]),
      for (final (i, profile) in profiles.indexed)
        _Profile(
          key: ObjectKey(profile),
          page: this,
          profile: profile,
          on: on?.profile == profile.name,
          taken: [for (final (j, o) in profiles.indexed) if (j != i) o.name.toLowerCase()],
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: OutlinedButton.icon(
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add profile'),
            onPressed: () {
              var name = 'New profile';
              for (var i = 2; profiles.any((x) => x.name == name); i++) {
                name = 'New profile $i';
              }
              _set(() => m.config.focusProfiles = [...profiles, newProfile(name)]);
            },
          ),
        ),
      ),
      Section(m: m, title: 'Record', children: [
        toggle(m, 'Keep a record of time in Focus', 'Stays on this computer.', m.config.focus.record, (v) => m.config.focus.record = v),
        ListTile(
          title: Text(t == null ? 'Nothing to show yet' : 'Today ${_minutes(t.todayMinutes)} · last 7 days ${_minutes(t.weekMinutes)}'),
          subtitle: t == null ? null : Text(t.weekSessions == 1 ? '1 session this week' : '${t.weekSessions} sessions this week', style: dim),
          trailing: TextButton(onPressed: (t?.weekSessions ?? 0) == 0 ? null : () => _ask(const Request.focusClearRecord()), child: const Text('Clear')),
        ),
      ]),
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text('Alarms, calls, low battery, permission questions and the lock screen are never held back. Sandboxed apps must be allowed above for theirs.', style: dim),
      ),
    ]);
  }
}

/// Small enough to sit on a section label's line.
final _inHeader = TextButton.styleFrom(minimumSize: const Size(0, 24), padding: const EdgeInsets.symmetric(horizontal: 8), tapTargetSize: MaterialTapTargetSize.shrinkWrap);

class _Profile extends StatelessWidget {
  const _Profile({super.key, required this.page, required this.profile, required this.on, required this.taken});
  final _FocusPageState page;
  final FocusProfile profile;
  final bool on;

  /// The other profiles' names (lower case): each must be its own.
  final List<String> taken;

  @override
  Widget build(BuildContext context) {
    final m = page.m;
    final f = profile;
    final dim = TextStyle(color: m.palette.dimText, fontSize: 12);
    final breaks = f.workMinutes > 0;
    Map<int, String> lengths(List<int> common, int current) => {
          for (final v in {...common, current}.toList()..sort()) v: v == 0 ? 'Until turned off' : _minutes(v),
        };
    return Section(
      m: m,
      title: f.name,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        TextButton(style: _inHeader, onPressed: on ? null : () => page._ask(Request.setFocus(enabled: true, profile: f.name)), child: Text(on ? 'On now' : 'Start')),
        TextButton(
          style: _inHeader,
          onPressed: () => page._set(() => m.config.focusProfiles = [for (final o in m.config.focusProfiles) if (!identical(o, f)) o]),
          child: const Text('Remove'),
        ),
      ]),
      children: [
        _Field(
          title: 'Name',
          value: f.name,
          check: (v) => v.trim().isEmpty
              ? 'A name is needed'
              : taken.contains(v.trim().toLowerCase())
                  ? 'Another profile has this name'
                  : null,
          set: (v) => page._set(() => f.name = v.trim()),
        ),
        choice(m, 'Lasts', f.minutes, lengths(const [0, 25, 45, 60, 90, 120, 180], f.minutes), (v) => f.minutes = v),
        toggle(m, 'Urgent notifications come through', null, f.allowUrgent, (v) => f.allowUrgent = v),
        _Apps(page: page, title: 'Apps that may notify', subtitle: 'A sandboxed app\'s calls and alarms get through only if it is here.', list: f.allowApps, set: (v) => page._set(() => f.allowApps = v)),
        _Field(
          title: 'People who may notify',
          value: f.allowPeople.join(', '),
          hint: 'Names, with commas between',
          set: (v) => page._set(() => f.allowPeople = [for (final x in v.split(',')) if (x.trim().isNotEmpty) x.trim()]),
        ),
        _Apps(page: page, title: 'Distracting apps', subtitle: 'Asks before one opens. Never blocks or closes it.', list: f.distracting, set: (v) => page._set(() => f.distracting = v)),
        toggle(m, 'Take breaks', breaks ? 'During a break nothing is held or asked' : null, breaks, (v) => f.workMinutes = v ? 25 : 0),
        if (breaks) choice(m, 'Work for', f.workMinutes, lengths(const [15, 20, 25, 30, 45, 50, 60, 90], f.workMinutes), (v) => f.workMinutes = v),
        if (breaks) choice(m, 'Then rest for', f.breakMinutes, lengths(const [3, 5, 10, 15, 20], f.breakMinutes), (v) => f.breakMinutes = v),
        ListTile(
          title: Text(f.days.isEmpty ? 'Starts by itself on (pick days to schedule it)' : 'Starts by itself on'),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final d in _days)
                FilterChip(
                  label: Text(d[0].toUpperCase() + d.substring(1)),
                  selected: f.days.contains(d),
                  showCheckmark: false,
                  onSelected: (v) => page._set(() => f.days = [for (final x in _days) if (x == d ? v : f.days.contains(x)) x]),
                ),
            ]),
          ),
        ),
        if (f.days.isNotEmpty) ...[
          _Field(title: 'From', value: f.start, hint: '09:00', check: (v) => validTime(v) ? null : 'A time, like 09:00', set: (v) => page._set(() => f.start = v.trim())),
          _Field(title: 'To', value: f.end, hint: '17:00', check: (v) => validTime(v) ? null : 'A time, like 17:00', set: (v) => page._set(() => f.end = v.trim())),
          if (f.start == f.end) ListTile(subtitle: Text('The two times are the same: it won\'t start.', style: dim)),
        ],
      ],
    );
  }
}

/// A line of text that is only kept when it makes sense.
class _Field extends StatefulWidget {
  const _Field({required this.title, required this.value, required this.set, this.hint, this.check});
  final String title, value;
  final String? hint;
  final String? Function(String)? check;
  final void Function(String) set;

  @override
  State<_Field> createState() => _FieldState();
}

class _FieldState extends State<_Field> {
  late final _c = TextEditingController(text: widget.value);
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListTile(
        title: Text(widget.title),
        trailing: SizedBox(
          width: 250,
          child: TextField(
            controller: _c,
            style: const TextStyle(fontSize: 13.5),
            decoration: InputDecoration(hintText: widget.hint, errorText: _error),
            onChanged: (v) {
              setState(() => _error = widget.check?.call(v));
              if (_error == null) widget.set(v);
            },
          ),
        ),
      );
}

/// A list of apps: chips to take out, a menu to add.
class _Apps extends StatelessWidget {
  const _Apps({required this.page, required this.title, required this.list, required this.set, this.subtitle});
  final _FocusPageState page;
  final String title;
  final String? subtitle;
  final List<String> list;
  final void Function(List<String>) set;

  @override
  Widget build(BuildContext context) {
    final p = page.m.palette;
    final rest = [for (final a in page._apps) if (!list.contains(a.id)) a]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    // Ids of apps that aren't installed stay in the file but take no room
    // here: the defaults name several.
    final shown = [for (final id in list) if (page._apps.isEmpty || page._apps.any((a) => a.id == id)) id];
    return ListTile(
      title: Text(title),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (subtitle != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(subtitle!, style: TextStyle(color: p.dimText, fontSize: 12))),
          Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            for (final id in shown) InputChip(label: Text(page._appName(id)), onDeleted: () => set([for (final x in list) if (x != id) x])),
            MenuAnchor(
              style: const MenuStyle(maximumSize: WidgetStatePropertyAll(Size(360, 320))),
              menuChildren: [for (final a in rest) MenuItemButton(onPressed: () => set([...list, a.id]), child: Text(a.name))],
              builder: (context, menu, _) => ActionChip(
                avatar: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Add app'),
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
