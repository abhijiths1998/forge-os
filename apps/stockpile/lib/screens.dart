// The screens. What they do is in model.dart; these only show it.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'backend.dart';
import 'dialogs.dart';
import 'model.dart';
import 'ui.dart';
import 'words.dart';

/// A screen's parts: its words, its content and its footer.
class Page {
  Page({required this.head, required this.lead, required this.body, this.note = '', this.back, this.actions = const []});

  final String head, lead, note;
  final Widget body;
  final VoidCallback? back;
  final List<Widget> actions;
}

Widget _list(List<Widget> children, {double gap = 8}) => ListView.separated(
  padding: const EdgeInsets.only(right: 4, bottom: 4),
  itemCount: children.length,
  separatorBuilder: (_, _) => SizedBox(height: gap),
  itemBuilder: (_, i) => children[i],
);

// ---------------------------------------------------------------- Choose

Page choose(Model m) {
  final dests = [
    for (final d in m.drives) (d['path'] as String, d['name'] as String, d['free'] as int?),
    if (m.settings.dest.isNotEmpty && !m.drives.any((d) => d['path'] == m.settings.dest))
      (m.settings.dest, leaf(m.settings.dest), m.free),
  ];
  final all = [...m.offered, ...m.settings.sources.where((s) => !m.offered.contains(s))];
  return Page(
    head: 'Back up this computer',
    lead: 'Choose what to look through and where the backup goes. Looking changes nothing.',
    note: m.working
        ? '${m.busy}… ${m.progress['seen'] ?? ''} ${m.progress['current'] == null ? '' : short(m.progress['current'] as String, m.home)}'
        : (m.settings.dest.isEmpty && m.chosen.isNotEmpty ? 'Without a place for the backup, only clean-up is possible.' : ''),
    actions: [
      if (m.working) Button('Stop', m.stop) else Button('Look through these', m.sources.isEmpty ? null : m.look, main: true),
    ],
    body: Builder(
      builder: (context) {
        final l = Style.of(context);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ListView(
                children: [
                  // Nothing has been backed up from here: offer what was found.
                  if (m.settings.ids.isEmpty && m.found.isNotEmpty) ...[
                    Tile(
                      selected: true,
                      child: Row(
                        children: [
                          Expanded(child: Two('Found a backup from ${_from(m.found.first)}', _about(m.found.first))),
                          Button('Bring it back', () => m.openRestore(m.found.first['path'] as String)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                  ],
                  const Heading('Look through'),
                  for (final s in all)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Tile(
                        selected: m.chosen.contains(s),
                        onTap: () => m.toggleSource(s),
                        padding: const EdgeInsets.fromLTRB(8, 8, 18, 8),
                        child: Row(
                          children: [
                            ExcludeFocus(child: Tick(m.chosen.contains(s), () => m.toggleSource(s), label: leaf(s))),
                            const SizedBox(width: 6),
                            Expanded(child: Two(leaf(s), short(s, m.home))),
                          ],
                        ),
                      ),
                    ),
                  Align(alignment: Alignment.centerLeft, child: Link('Add a folder', m.addSource)),
                ],
              ),
            ),
            const SizedBox(width: 28),
            Expanded(
              child: ListView(
                children: [
                  const Heading('Keep the backup on'),
                  for (final (path, name, free) in dests)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Tile(
                        dot: true,
                        selected: m.settings.dest == path,
                        onTap: () => m.setDest(path),
                        child: Row(
                          children: [
                            Expanded(child: Two(name, short(path, m.home))),
                            if (free != null) Text('${size(free)} free', style: l.s.small),
                          ],
                        ),
                      ),
                    ),
                  Tile(onTap: () => m.setDest(null), child: const Two('Another folder', 'A drive, or a folder on your network')),
                  const SizedBox(height: 24),
                  const Heading('Compression'),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (faster, name, note) in const [
                          (false, 'Smallest', 'Takes the least space'),
                          (true, 'Faster', 'Done sooner, a bit larger'),
                        ]) ...[
                          if (faster) const SizedBox(width: 8),
                          Expanded(
                            child: Tile(
                              dot: true,
                              selected: m.settings.faster == faster,
                              onTap: () {
                                m.settings.faster = faster;
                                m.save();
                              },
                              child: Two(name, note),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const Note(
                    'Nothing is lost either way. Every file comes back exactly as it was, and identical files are stored once.',
                  ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}

String _from(Json set) {
  final computer = set['computer'] as String? ?? '';
  return computer.isEmpty ? set['name'] as String : computer;
}

/// Name, last run, size and drive of a backup.
String _about(Json set) {
  final versions = (set['versions'] as List).cast<Json>();
  return [
    set['name'] as String,
    if (versions.isNotEmpty) when(versions.first['time'] as int),
    size(set['on_drive'] as int),
    'on ${leaf(set['dest'] as String? ?? set['path'] as String)}',
  ].join(', ');
}

// ---------------------------------------------------------------- Review

Page review(Model m) {
  final junkSize = m.junk.where((j) => m.junkOn.contains(j['path'])).fold<int>(0, (a, j) => a + (j['size'] as int));
  final repoSize = m.repos.fold<int>(0, (a, r) => a + (r['size'] as int));
  final totals = (m.scan['totals'] as Map?)?.cast<String, dynamic>() ?? const {};
  final tabs = [
    (Tabs.git, 'Git projects', m.repos.isEmpty ? 'None found' : '${m.repos.length} found, ${size(repoSize)}'),
    (
      Tabs.junk,
      'Junk',
      m.junk.isEmpty ? 'None found' : (junkSize == 0 ? '${m.junk.length} found, none ticked' : '${size(junkSize)} to free'),
    ),
    (Tabs.steam, 'Steam', m.steam.isEmpty ? 'None found' : const ['Saves only', 'Everything', 'Left out'][m.steamPlan.index]),
    (Tabs.folders, 'Other folders', size((totals['other'] as int?) ?? 0)),
  ];
  final removing = m.going.length;
  return Page(
    head: 'Here is what was found',
    lead: 'Decide for each group. Nothing changes until the last check.',
    note: m.working
        ? '${m.busy}…'
        : (removing == 0 ? 'Nothing is set to be removed' : '${many(removing, 'folder')} set to be removed'),
    back: () {
      m.screen = Screen.choose;
      m.touch();
    },
    actions: [Button('Check', m.working ? null : m.check, main: true)],
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (tab, name, note) in tabs) ...[
                if (tab != Tabs.git) const SizedBox(width: 8),
                Expanded(
                  child: Tile(
                    dot: true,
                    selected: m.tab == tab,
                    onTap: () {
                      m.tab = tab;
                      m.touch();
                    },
                    padding: const EdgeInsets.fromLTRB(18, 11, 12, 11),
                    child: Two(name, note),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        Expanded(
          child: switch (m.tab) {
            Tabs.git => _git(m),
            Tabs.junk => _junk(m),
            Tabs.steam => _steam(m),
            Tabs.folders => _folders(m),
          },
        ),
      ],
    ),
  );
}

/// One line of what a repository holds that may be nowhere else.
String repoState(Json r) {
  if (r['error'] != null) return r['error'] as String;
  if (r['remote'] == null) {
    final changes = r['changes'] as int;
    return 'No remote: this is the only copy${changes > 0 ? ', ${many(changes, 'file')} not committed' : ''}';
  }
  final out = <String>[
    if ((r['changes'] as int) > 0) '${many(r['changes'] as int, 'file')} not committed',
    if ((r['unpushed'] as int) > 0) '${many(r['unpushed'] as int, 'commit')} not pushed',
    if ((r['untracked_branches'] as List).isNotEmpty)
      '${many((r['untracked_branches'] as List).length, 'branch', 'branches')} only here',
    if ((r['stashes'] as int) > 0) many(r['stashes'] as int, 'stash', 'stashes'),
  ];
  return out.isEmpty ? 'Nothing waiting to be pushed' : out.join(', ');
}

Widget _git(Model m) {
  if (m.repos.isEmpty) return const Note('There is no git project in the folders you chose.');
  final toPush = [
    for (final r in m.repos)
      if (r['remote'] != null && r['error'] == null && (r['unpushed'] as int) > 0) r['path'] as String,
  ];
  return Builder(
    builder: (context) {
      final l = Style.of(context);
      Widget columns(List<Widget> c) => Row(
        children: [
          Expanded(flex: 25, child: c[0]),
          const SizedBox(width: 12),
          Expanded(flex: 33, child: c[1]),
          SizedBox(width: 76, child: c[2]),
          SizedBox(width: 236, child: c[3]),
        ],
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: columns([
              for (final t in ['Project', 'On the remote?', 'Size', 'What to do']) Text(t, style: l.s.small),
            ]),
          ),
          Expanded(
            child: _list(gap: 5, [
              for (final r in m.repos)
                Tile(
                  padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                  child: columns([
                    Tooltip(
                      message: short(r['path'] as String, m.home),
                      child: Two(r['name'] as String, r['branch'] as String? ?? ''),
                    ),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Model.looksSafe(r) ? Icons.check_rounded : Icons.priority_high_rounded, size: 18, color: l.p.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(repoState(r), style: l.s.body),
                              Wrap(
                                children: [
                                  if (r['error'] == null && (r['changes'] as int) > 0)
                                    Link('Commit', () => commitDialog(context, m, r)),
                                  if (toPush.contains(r['path']) ||
                                      (r['remote'] != null && (r['untracked_branches'] as List).isNotEmpty))
                                    Link('Push', () => m.push([r['path'] as String])),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    Text(size(r['size'] as int), style: l.s.body),
                    Choice<RepoPlan>(
                      label: 'What to do with ${r['name']}',
                      width: 236,
                      value: m.planFor(r['path'] as String),
                      options: repoPlanWords,
                      onChanged: (p) => m.setPlan(r['path'] as String, p),
                    ),
                  ]),
                ),
            ]),
          ),
          if (toPush.length > 1)
            Align(alignment: Alignment.centerLeft, child: Link('Push all ${toPush.length} that need it', () => m.push(toPush))),
          const Note(
            'Removing is only possible once every branch, tag and stash is on the remote. Stockpile asks the remote again right before.',
            top: 8,
          ),
        ],
      );
    },
  );
}

Widget _junk(Model m) {
  return Builder(
    builder: (context) {
      final l = Style.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: m.junk.isEmpty
                ? const Note('Nothing here is provably remade by its project.')
                : _list(gap: 5, [
                    for (final j in m.junk)
                      Builder(
                        builder: (context) {
                          final path = j['path'] as String;
                          final used = (j['used_by'] as List).isNotEmpty;
                          final parts = path.split('/');
                          void flip() {
                            m.junkOn.contains(path) ? m.junkOn.remove(path) : m.junkOn.add(path);
                            m.touch();
                          }

                          return Tile(
                            selected: m.junkOn.contains(path),
                            padding: const EdgeInsets.fromLTRB(8, 8, 14, 8),
                            child: Row(
                              children: [
                                Tick(m.junkOn.contains(path), used ? null : flip, label: 'Remove ${short(path, m.home)}'),
                                const SizedBox(width: 6),
                                Expanded(
                                  flex: 30,
                                  child: Tooltip(
                                    message: short(path, m.home),
                                    child: Two(leaf(path), parts.length > 2 ? parts[parts.length - 2] : ''),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                SizedBox(width: 92, child: Text(daysAgo(j['idle_days'] as int), style: l.s.body)),
                                Expanded(flex: 45, child: Text(j['reason'] as String, style: l.s.small)),
                                SizedBox(
                                  width: 74,
                                  child: Text(size(j['size'] as int), textAlign: TextAlign.right, style: l.s.body),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                  ]),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const SizedBox(width: 10),
              Text('Suggest folders not used for', style: l.s.body),
              const SizedBox(width: 10),
              Choice<int>(
                label: 'Suggest folders not used for',
                width: 130,
                value: m.settings.days,
                options: {
                  for (final d in {14, 30, 90, m.settings.days}) d: d > 9999 ? 'Never' : '$d days',
                },
                onChanged: (d) async {
                  m.settings.days = d;
                  await m.save();
                  await m.rescan();
                },
              ),
              const SizedBox(width: 12),
              Expanded(child: Text('Removed folders go to the trash.', style: l.s.small)),
            ],
          ),
        ],
      );
    },
  );
}

Widget _steam(Model m) {
  if (m.steam.isEmpty) return const Note('There is no Steam library in the folders you chose.');
  return Builder(
    builder: (context) {
      final l = Style.of(context);
      final options = [
        (SteamPlan.saves, 'Only the saves', 'Games can be downloaded again', size(m.saveSize)),
        (SteamPlan.all, 'Games and saves', 'Nothing to download later', size(m.steamSize)),
        (SteamPlan.none, 'Leave Steam out', 'Saves that are only here are not backed up', size(0)),
      ];
      return ListView(
        children: [
          for (final (plan, name, note, big) in options)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Tile(
                dot: true,
                selected: m.steamPlan == plan,
                onTap: () {
                  m.steamPlan = plan;
                  m.touch();
                },
                child: Row(
                  children: [
                    Expanded(child: Two(name, note)),
                    Text(big, style: l.s.strong),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 14),
          const Heading('Saves found on this computer'),
          if (m.gamesWithSaves.isEmpty)
            const Note('No save folder was recognised. A game may still keep one somewhere else.', top: 0),
          for (final g in m.gamesWithSaves)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Tile(
                child: Row(
                  children: [
                    Expanded(flex: 4, child: Text(g['name'] as String, style: l.s.strong)),
                    Expanded(
                      flex: 4,
                      child: Text(
                        g['cloud'] == true ? 'Steam\'s files mention cloud saves' : 'No sign of cloud saves',
                        style: l.s.small,
                      ),
                    ),
                    SizedBox(
                      width: 80,
                      child: Text(size(g['save_size'] as int), textAlign: TextAlign.right, style: l.s.body),
                    ),
                  ],
                ),
              ),
            ),
          const Note(
            'Whether the newest save has reached the Steam cloud can\'t be told from these files. A save kept in an unusual place may not be listed.',
          ),
        ],
      );
    },
  );
}

Widget _folders(Model m) {
  final roots = (m.scan['sources'] as List? ?? const []).cast<String>();
  final rows = <(String, String, bool, int?, int?, String, int)>[];
  void add(String path, String name, bool dir, int? bytes, int? files, String group, int depth) {
    rows.add((path, name, dir, bytes, files, group, depth));
    if (!m.open.contains(path)) return;
    for (final n in m.tree[path] ?? const <Json>[]) {
      add(
        n['path'] as String,
        n['name'] as String,
        n['dir'] as bool,
        n['size'] as int,
        n['files'] as int,
        n['group'] as String,
        depth + 1,
      );
    }
  }

  for (final r in roots) {
    add(r, short(r, m.home), true, null, null, 'other', 0);
  }
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: Builder(
          builder: (context) {
            final l = Style.of(context);
            return _list(gap: 4, [
              for (final (path, name, dir, bytes, files, group, depth) in rows)
                Builder(
                  builder: (context) {
                    final decided = const {'git': 'Git projects', 'junk': 'Junk', 'steam': 'Steam'}[group.toLowerCase()];
                    final on = decided == null && m.takes(path);
                    return Padding(
                      padding: EdgeInsets.only(left: depth * 22.0),
                      child: Tile(
                        selected: on,
                        padding: const EdgeInsets.fromLTRB(4, 2, 14, 2),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 36,
                              child: dir
                                  ? IconButton(
                                      tooltip: m.open.contains(path) ? 'Close $name' : 'Open $name',
                                      icon: Icon(
                                        m.open.contains(path) ? Icons.expand_more_rounded : Icons.chevron_right_rounded,
                                        size: 18,
                                        color: l.s.dim,
                                      ),
                                      onPressed: () => m.expand(path),
                                    )
                                  : null,
                            ),
                            Tick(on, decided == null ? () => m.toggle(path) : null, label: 'Back up $name'),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(name, style: depth == 0 ? l.s.strong : l.s.body, overflow: TextOverflow.ellipsis),
                            ),
                            if (decided != null) Text('Decided under $decided', style: l.s.small),
                            if (files != null && dir) Text('  ${many(files, 'file')}', style: l.s.small),
                            SizedBox(
                              width: 82,
                              child: Text(bytes == null ? '' : size(bytes), textAlign: TextAlign.right, style: l.s.body),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
            ]);
          },
        ),
      ),
      const Note('Unticked folders stay on this computer and are not backed up.', top: 8),
    ],
  );
}

// ---------------------------------------------------------------- Check

Page check(Model m) {
  final total = m.plan['bytes'] as int? ?? 0, fresh = m.plan['new_bytes'] as int? ?? 0, free = m.plan['free'] as int? ?? 0;
  final gone = m.removals;
  final junk = [
    for (final j in m.junk)
      if (m.junkOn.contains(j['path'])) j,
  ];
  final junkSize = junk.fold<int>(0, (a, j) => a + (j['size'] as int));
  final skipped = [
    for (final r in m.repos)
      if (m.planFor(r['path'] as String) == RepoPlan.skip) r['name'] as String,
  ];
  void to(Tabs t) {
    m.screen = Screen.review;
    m.tab = t;
    m.touch();
  }

  final left = <String>[
    if (m.steam.isNotEmpty && m.steamPlan == SteamPlan.saves) 'Steam games (their saves are backed up)',
    if (m.steam.isNotEmpty && m.steamPlan == SteamPlan.none) 'all of Steam, saves too',
    if (m.junk.isNotEmpty) 'junk folders',
    if (skipped.isNotEmpty) skipped.join(', '),
    if (m.excluded.isNotEmpty) many(m.excluded.length, 'unticked folder'),
  ];
  return Page(
    head: 'Check before it starts',
    lead: 'This is everything that will happen, in this order.',
    note: m.working ? '${m.busy}…' : (m.blocked ? 'A project can no longer be removed. Change what happens to it.' : (m.problem)),
    back: () {
      m.screen = Screen.review;
      m.touch();
    },
    actions: [
      Button(
        m.backsUp ? 'Start the backup' : 'Start the clean-up',
        m.blocked || m.nothingToDo || m.working ? null : m.run,
        main: true,
      ),
    ],
    body: Builder(
      builder: (context) {
        final l = Style.of(context);
        final big = weighted(300, size: 36, color: l.s.ink, letterSpacing: -1);
        Widget row(String what, String title, String note, Tabs tab, [List<Widget> more = const []]) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Tile(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 108, child: Text(what, style: l.s.small)),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Two(title, note), ...more]),
                ),
                Link('Change', () => to(tab)),
              ],
            ),
          ),
        );
        return ListView(
          children: [
            if (m.backsUp)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Tile(
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        children: [
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: size(total), style: big),
                                TextSpan(text: ' of files', style: l.s.body),
                              ],
                            ),
                          ),
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: size(free), style: big),
                                TextSpan(text: ' free on ${leaf(m.settings.dest)}', style: l.s.body),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Bar(free == 0 ? 1 : fresh / free, height: 14, label: 'Share of the free space'),
                      const SizedBox(height: 10),
                      Text(
                        '${size(fresh)} of it is new or changed. It takes that much at most: compressing and storing identical parts once usually takes less.'
                        '${m.plan['enough'] == false ? ' The drive may be too small.' : ''}',
                        style: l.s.small,
                      ),
                    ],
                  ),
                ),
              ),
            row(
              'Back up',
              m.backsUp
                  ? '${many(m.plan['files'] as int? ?? 0, 'file')} to ${leaf(m.settings.dest)}'
                  : 'Nothing: no place was chosen',
              m.backsUp
                  ? '${m.settings.faster ? 'Faster' : 'Smallest'} compression, then read back and compared'
                  : 'Removed things will only be in the trash and on the remotes',
              Tabs.folders,
            ),
            row(
              'Remove here',
              gone.isEmpty ? 'No git projects' : gone.map((r) => r['name']).join(', '),
              gone.isEmpty
                  ? 'All of them stay on this computer'
                  : (m.settings.permanent
                        ? 'Deleted for good, and only if the remote has everything'
                        : 'Goes to the trash, only if the remote has everything'),
              Tabs.git,
              [for (final r in gone) _goesWith(m, r, name: gone.length > 1)],
            ),
            row(
              'Clean up',
              junk.isEmpty ? 'No junk folders' : '${many(junk.length, 'junk folder')}, ${size(junkSize)}',
              junk.isEmpty ? '' : 'Go to the trash and can be put back',
              Tabs.junk,
              [for (final j in junk) Text(short(j['path'] as String, m.home), style: l.s.small)],
            ),
            row(
              'Left out',
              left.isEmpty ? 'Nothing' : _cap(left.join(', ')),
              'Stays on this computer as it is',
              m.steam.isNotEmpty ? Tabs.steam : Tabs.folders,
            ),
          ],
        );
      },
    ),
  );
}

String _cap(String s) => s[0].toUpperCase() + s.substring(1);

/// What a removed repository takes with it that no remote has.
Widget _goesWith(Model m, Json r, {required bool name}) {
  final c = m.checks[r['path']];
  if (c == null) return const SizedBox.shrink();
  final blockers = (c['blockers'] as List).cast<String>();
  final warnings = (c['warnings'] as List).cast<String>();
  final ignored = (c['ignored'] as List).cast<Json>();
  return Builder(
    builder: (context) {
      final l = Style.of(context);
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (name) Text(r['name'] as String, style: l.s.strong),
            for (final b in blockers) Text('Cannot be removed: $b', style: l.s.body),
            for (final w in warnings) Text(w, style: l.s.small),
            if (ignored.isNotEmpty) Text('Files git ignores, on no remote, that go with it:', style: l.s.small),
            for (final i in ignored.take(12)) Text('${i['path']}  ${size(i['size'] as int)}', style: l.s.body),
            if (ignored.length > 12) Text('and ${ignored.length - 12} more', style: l.s.small),
          ],
        ),
      );
    },
  );
}

// ---------------------------------------------------------------- Running

Page running(Model m) {
  final p = m.progress;
  final bytes = p['bytes'] as int? ?? 0, all = p['total_bytes'] as int? ?? 0;
  final part = all > 0 ? bytes / all : null;
  final current = p['current'] as String? ?? '';
  return Page(
    head: m.restoring ? 'Bringing files back' : 'Backing up',
    lead: m.restoring
        ? 'Nothing is overwritten unless you asked for it.'
        : 'You can keep working. The computer stays quick while this runs.',
    note: m.stopping ? 'Stopping after this file…' : '',
    actions: [Button(m.paused ? 'Continue' : 'Pause', m.stopping ? null : m.pause), Button('Stop', m.stopping ? null : m.stop)],
    body: Builder(
      builder: (context) {
        final l = Style.of(context);
        return ListView(
          children: [
            Text(
              part == null ? '…' : '${(part * 100).clamp(0, 100).floor()}%',
              style: weighted(300, size: 96, color: l.s.ink, letterSpacing: -4, height: 1.05),
            ),
            const SizedBox(height: 8),
            Text(
              m.paused
                  ? 'Paused'
                  : (current.isEmpty
                        ? (p['phase'] == 'checking' ? 'Checking what was stored' : 'Working')
                        : short(current, m.home)),
              style: weighted(500, size: 18, color: l.s.ink),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 18),
            Bar(part, label: m.restoring ? 'Restoring' : 'Backing up'),
            const SizedBox(height: 20),
            if (all > 0)
              Text(
                p['phase'] == 'checking'
                    ? '${p['files']} of ${p['total_files']} stored parts read back'
                    : '${size(bytes)} of ${size(all)}, ${p['files']} of ${many(p['total_files'] as int, 'file')}',
                style: l.s.body,
              ),
            const SizedBox(height: 20),
            for (final (i, name) in m.steps.indexed)
              Container(
                margin: const EdgeInsets.only(bottom: 2),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(color: i == m.step ? l.s.fill : Colors.transparent, borderRadius: l.corners),
                child: Row(
                  children: [
                    Icon(
                      i < m.step
                          ? Icons.check_circle_rounded
                          : (i == m.step ? Icons.radio_button_checked_rounded : Icons.circle_outlined),
                      size: 16,
                      color: l.p.accent,
                    ),
                    const SizedBox(width: 14),
                    Expanded(child: Text(name, style: l.s.strong)),
                    Text(i < m.step ? 'Done' : (i == m.step ? 'Now' : ''), style: l.s.small),
                  ],
                ),
              ),
          ],
        );
      },
    ),
  );
}

// ---------------------------------------------------------------- Finished

Page done(Model m) {
  final failed = (m.report['failed'] as List? ?? const []).cast<String>();
  final notes = (m.report['notes'] as List? ?? const []).cast<String>();
  final backed = m.report['version'] != null;
  return Page(
    head: backed ? 'Your backup is finished' : 'The clean-up is finished',
    lead: 'Finished ${when(m.finished).replaceFirst('Today, ', 'today at ')}.',
    note: m.working ? '${m.busy}…' : m.problem,
    actions: [
      Button('Finish', () {
        m.screen = Screen.choose;
        m.undo.clear();
        m.problem = '';
        m.touch();
      }, main: true),
    ],
    body: Builder(
      builder: (context) {
        final l = Style.of(context);
        Widget row(String title, String note, [Widget? action]) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Tile(
            child: Row(
              children: [
                Expanded(child: Two(title, note)),
                ?action,
              ],
            ),
          ),
        );
        return ListView(
          children: [
            if (backed)
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
                decoration: BoxDecoration(color: l.p.accent, borderRadius: l.corners),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      failed.isEmpty
                          ? 'Everything stored was read back and matches'
                          : 'The backup is stored, but not every file is in it',
                      style: weighted(700, size: 20, color: l.s.onAccent),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${size(m.report['original'] as int)} of files. The whole backup, all versions, takes ${size(m.report['on_drive'] as int)} on ${leaf(m.settings.dest)}; this run added ${size(m.report['added'] as int)}.',
                      style: weighted(500, size: 14, color: l.s.onAccent),
                    ),
                  ],
                ),
              ),
            if (m.removedRepos + m.removedJunk > 0)
              row(
                '${[if (m.removedJunk > 0) many(m.removedJunk, 'junk folder'), if (m.removedRepos > 0) many(m.removedRepos, 'git project')].join(' and ')} ${m.settings.permanent && m.removedJunk == 0 ? 'deleted' : 'in the trash'}',
                m.settings.permanent && m.removedRepos > 0
                    ? 'Projects were deleted for good'
                    : '${size(m.freed)} is freed when you empty the trash',
                m.undo.isEmpty ? null : Button('Put back', m.working ? null : m.putBack),
              ),
            for (final f in [...failed, ...m.failures].take(30)) row(f, ''),
            for (final n in notes) row(n, ''),
            if (backed) row('Look inside the backup', 'Browse it or bring back single files', Button('Open', m.openRestore)),
          ],
        );
      },
    ),
  );
}

// ---------------------------------------------------------------- Restore

Page restore(Model m) {
  final versions = (m.set?['versions'] as List? ?? const []).cast<Json>();
  return Page(
    head: 'Bring files back',
    lead: 'Pick a day, then the files you want.',
    note: m.working
        ? '${m.busy}…'
        : (m.problem.isNotEmpty ? m.problem : (m.picked.isEmpty ? '' : '${many(m.picked.length, 'item')} chosen')),
    actions: [
      Button('Bring back all of it', m.set == null || m.version.isEmpty || m.working ? null : () => m.restore(all: true)),
      Button('Bring back', m.picked.isEmpty || m.working ? null : m.restore, main: true),
    ],
    body: m.set == null || versions.isEmpty
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Note(
                m.settings.dest.isEmpty
                    ? 'No backup was found on the connected drives. Plug one in, or choose a folder.'
                    : (m.set?['error'] as String? ?? 'There is no backup in ${short(m.settings.dest, m.home)} yet.'),
                top: 0,
              ),
              const SizedBox(height: 12),
              Button('Choose a drive or folder', () async {
                await m.setDest(null);
                await m.openRestore();
              }),
            ],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 244,
                child: ListView(
                  children: [
                    if (m.sets.length > 1)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Choice<String>(
                          label: 'Which backup',
                          width: 244,
                          value: m.set!['path'] as String,
                          options: {for (final s in m.sets) s['path'] as String: '${s['name']}, ${_from(s)}'},
                          onChanged: (p) => m.chooseSet(m.sets.firstWhere((s) => s['path'] == p)),
                        ),
                      ),
                    for (final v in versions)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Tile(
                          dot: true,
                          selected: v['id'] == m.version,
                          onTap: () => m.chooseVersion(v['id'] as String),
                          child: Two(when(v['time'] as int), '${many(v['files'] as int, 'file')}, ${size(v['original'] as int)}'),
                        ),
                      ),
                    Note('${size(m.set!['on_drive'] as int)} on the drive for all of them.', top: 4),
                    if (m.gone.any((g) => g['there'] != true))
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Link('Clone back removed projects', m.working ? null : m.cloneBack),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Link('Check the whole backup', m.working ? null : m.checkBackup),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 22),
              Expanded(child: _Browser(m)),
            ],
          ),
  );
}

class _Browser extends StatefulWidget {
  const _Browser(this.m);
  final Model m;

  @override
  State<_Browser> createState() => _BrowserState();
}

class _BrowserState extends State<_Browser> {
  late final _search = TextEditingController(text: widget.m.search);

  @override
  void didUpdateWidget(_Browser old) {
    super.didUpdateWidget(old);
    if (widget.m.search.isEmpty && !widget.m.working) _search.clear();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final l = Style.of(context);
    final parts = m.under.split('/').where((p) => p.isNotEmpty).toList();
    final roots = (m.set?['sources'] as List? ?? const []).cast<String>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _search,
          style: l.s.body,
          onSubmitted: m.find,
          decoration: const InputDecoration(hintText: 'Search this backup by name, then press Enter'),
        ),
        const SizedBox(height: 6),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Link('Everything', () => m.goTo('')),
            if (m.search.isNotEmpty) Text('  Found by name', style: l.s.small),
            if (m.search.isEmpty)
              for (var i = 0; i < parts.length; i++)
                // Only from a backed-up folder downwards is there something to see.
                if (roots.any((r) => within('/${parts.take(i + 1).join('/')}', r)))
                  Link(parts[i], () => m.goTo('/${parts.take(i + 1).join('/')}')),
          ],
        ),
        const SizedBox(height: 4),
        Expanded(
          child: m.entries.isEmpty
              ? Note(m.working ? 'Reading…' : 'Nothing here.', top: 0)
              : _list(gap: 4, [
                  for (final e in m.entries)
                    Builder(
                      builder: (context) {
                        final path = e['path'] as String;
                        final dir = e['dir'] as bool;
                        final name = m.under.isEmpty && m.search.isEmpty ? short(path, m.home) : e['name'] as String;
                        return Tile(
                          selected: m.picked.contains(path),
                          padding: const EdgeInsets.fromLTRB(6, 2, 14, 2),
                          child: Row(
                            children: [
                              Tick(m.picked.contains(path), () => m.pick(path), label: 'Choose $name'),
                              const SizedBox(width: 4),
                              Icon(
                                dir ? Icons.folder_rounded : (e['link'] != null ? Icons.link_rounded : Icons.description_rounded),
                                size: 18,
                                color: l.s.dim,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: dir
                                    ? Align(
                                        alignment: Alignment.centerLeft,
                                        child: TextButton(
                                          onPressed: () => m.goTo(path),
                                          child: Text(name, style: l.s.strong),
                                        ),
                                      )
                                    : Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        child: m.search.isEmpty
                                            ? Text(e['name'] as String, style: l.s.body)
                                            : Two(e['name'] as String, short(path, m.home)),
                                      ),
                              ),
                              SizedBox(
                                width: 150,
                                child: Text((e['changed'] as int) > 0 ? when(e['changed'] as int) : '', style: l.s.small),
                              ),
                              SizedBox(
                                width: 72,
                                child: Text(dir ? '' : size(e['size'] as int), textAlign: TextAlign.right, style: l.s.body),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                ]),
        ),
        const SizedBox(height: 8),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            Text('Put them', style: l.s.small),
            Choice<String>(
              label: 'Where to put them',
              width: 250,
              value: m.putWhere,
              options: const {'back': 'Where they were', 'other': 'In another folder'},
              onChanged: (v) {
                m.putWhere = v;
                m.touch();
              },
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- Settings

Page settings(Model m) {
  final s = m.settings;
  void set(void Function() change) {
    change();
    m.save();
  }

  String rule() => s.keepCount >= 100000 ? 'all' : (s.keepCount == 3 ? 'three' : (s.keepCount == 20 ? 'long' : 'usual'));
  return Page(
    head: 'Settings',
    lead: 'These apply from the next backup.',
    note: m.working ? '${m.busy}…' : m.problem,
    body: Builder(
      builder: (context) {
        final l = Style.of(context);
        Widget row(String name, String note, Widget control) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Tile(
            child: Row(
              children: [
                Expanded(child: Two(name, note)),
                const SizedBox(width: 20),
                control,
              ],
            ),
          ),
        );
        return ListView(
          children: [
            row(
              'Older backups',
              'A file you delete is gone once every backup that held it is forgotten',
              Choice<String>(
                label: 'Older backups',
                width: 270,
                value: rule(),
                options: const {
                  'usual': 'Newest 5, and all of 90 days',
                  'three': 'The newest 3 only',
                  'long': 'Newest 20, and all of a year',
                  'all': 'Keep every backup',
                },
                onChanged: (v) => set(() {
                  final (count, days) = switch (v) {
                    'three' => (3, 0),
                    'long' => (20, 365),
                    'all' => (100000, 36500),
                    _ => (5, 90),
                  };
                  s.keepCount = count;
                  s.keepDays = days;
                }),
              ),
            ),
            row(
              'Compression',
              'Never changes your files',
              Choice<bool>(
                label: 'Compression',
                value: s.faster,
                options: const {false: 'Smallest', true: 'Faster'},
                onChanged: (v) => set(() => s.faster = v),
              ),
            ),
            row(
              'Password',
              'There is none, so none can be lost. Anyone who holds the drive can read the backup.',
              Text('None', style: l.s.body),
            ),
            row(
              'Junk',
              'When a folder is suggested for removal',
              Choice<int>(
                label: 'Junk',
                value: s.days,
                options: {
                  for (final d in {14, 30, 90, 1000000, s.days}) d: d > 9999 ? 'Never suggest' : 'Not used for $d days',
                },
                onChanged: (v) => set(() => s.days = v),
              ),
            ),
            row(
              'Removed projects',
              'How they leave this computer. Junk always goes to the trash.',
              Choice<bool>(
                label: 'Removed projects',
                value: s.permanent,
                options: const {false: 'Move to the trash', true: 'Delete for good'},
                onChanged: (v) => set(() => s.permanent = v),
              ),
            ),
            row(
              'Steam',
              'When a Steam library is found',
              Choice<String>(
                label: 'Steam',
                value: s.steam,
                options: const {'ask': 'Ask every time', 'saves': 'Always only the saves', 'none': 'Always leave it out'},
                onChanged: (v) => set(() => s.steam = v),
              ),
            ),
            row(
              'Check the whole backup',
              m.lastCheck.isEmpty
                  ? 'Reads everything on the drive and compares it'
                  : 'Reads everything on the drive and compares it. ${m.lastCheck}',
              Button('Check now', m.working ? null : m.checkBackup),
            ),
          ],
        );
      },
    ),
  );
}
