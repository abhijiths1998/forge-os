// Everything the window knows and does, apart from how it looks.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'words.dart';

enum Screen { choose, review, check, running, done, restore, settings }

enum Tabs { git, junk, steam, folders }

/// What happens to a repository.
enum RepoPlan { keep, both, gone, skip }

const repoPlanWords = {
  RepoPlan.keep: 'Back it up',
  RepoPlan.both: 'Back up, then remove here',
  RepoPlan.gone: 'Only remove here',
  RepoPlan.skip: 'Leave it alone',
};

/// What of a Steam library goes into the backup.
enum SteamPlan { saves, all, none }

/// A box in a question: what one tick would publish. [on] is the choice.
class Item {
  Item(this.repo, this.name, this.label, {required this.on, this.tag = false});
  final String repo, name, label;
  final bool tag;
  bool on;
}

/// A heading in such a question, with the boxes under it.
class Group {
  Group(this.title, this.note, this.items);
  final String title, note;
  final List<Item> items;
}

/// A question for the user; the window shows it and answers with a choice.
class Ask {
  Ask(this.title, this.text, {this.points = const [], this.groups = const [], required this.choices, this.kind = ''});
  final List<Group> groups;
  final String title, text, kind;

  /// Lines under the text; false marks one that needs care.
  final List<(String, bool)> points;

  /// (label, is the suggested one, value).
  final List<(String, bool, String)> choices;
  final Completer<String?> answer = Completer();
}

class Settings {
  bool faster = false;
  int days = 30;
  int keepDays = 90;
  int keepCount = 5;
  String steam = 'ask';
  bool permanent = false;
  String name = '';
  String dest = '';
  List<String> sources = [];

  /// The id each backup had, so that another drive is noticed.
  Map<String, String> ids = {};

  void read(Json j) {
    faster = j['faster'] == true;
    days = j['days'] as int? ?? days;
    keepDays = j['keep_days'] as int? ?? keepDays;
    keepCount = j['keep_count'] as int? ?? keepCount;
    steam = j['steam'] as String? ?? steam;
    permanent = j['permanent'] == true;
    name = j['name'] as String? ?? name;
    dest = j['dest'] as String? ?? dest;
    sources = (j['sources'] as List?)?.cast<String>() ?? sources;
    ids = (j['ids'] as Map?)?.cast<String, String>() ?? ids;
  }

  Json write() => {
    'faster': faster,
    'days': days,
    'keep_days': keepDays,
    'keep_count': keepCount,
    'steam': steam,
    'permanent': permanent,
    'name': name,
    'dest': dest,
    'sources': sources,
    'ids': ids,
  };
}

class Model extends ChangeNotifier {
  Model(this.backend, {String? hostName}) : _host = hostName ?? Platform.localHostname;

  final Backend backend;
  final String _host;
  final settings = Settings();

  Screen screen = Screen.choose;
  Tabs tab = Tabs.git;
  String home = '';
  List<String> offered = [];
  List<Json> drives = [];
  Set<String> chosen = {};
  int? free;

  /// Something going on that the footer names; the window waits for it.
  String busy = '';
  String problem = '';
  Ask? ask;

  Json scan = {};
  List<Json> repos = [];
  List<Json> junk = [];
  List<Json> steam = [];
  final repoPlan = <String, RepoPlan>{};
  final junkOn = <String>{};
  SteamPlan steamPlan = SteamPlan.saves;

  /// The folder tree's choices; the nearest one above a path decides.
  final excluded = <String>{};
  final included = <String>{};
  final tree = <String, List<Json>>{};
  final open = <String>{};

  // The last check before it starts.
  Json plan = {};
  final checks = <String, Json>{};

  // The job.
  Json progress = {};
  bool paused = false;
  bool stopping = false;
  bool restoring = false;
  final steps = <String>[];
  int step = 0;

  // The result.
  Json report = {};
  final undo = <(String, int)>[];
  final failures = <String>[];
  int freed = 0;
  int removedRepos = 0;
  int removedJunk = 0;
  int finished = 0;

  String get name => settings.name.isEmpty ? _host : settings.name;
  List<String> get sources => [
    for (final s in [...offered, ...settings.sources.where((s) => !offered.contains(s))])
      if (chosen.contains(s)) s,
  ];
  bool get working => busy.isNotEmpty;

  void touch() => notifyListeners();

  Future<String?> question(Ask q) async {
    ask = q;
    notifyListeners();
    final a = await q.answer.future;
    return a;
  }

  void answer(String? value) {
    final q = ask;
    ask = null;
    notifyListeners();
    q?.answer.complete(value);
  }

  /// Runs [work] with [label] in the footer, showing what went wrong.
  Future<bool> doing(String label, Future<void> Function() work) async {
    busy = label;
    problem = '';
    notifyListeners();
    try {
      await work();
      return true;
    } on CoreError catch (e) {
      problem = e.message;
      return false;
    } finally {
      busy = '';
      notifyListeners();
    }
  }

  Future<void> start() async {
    await doing('Starting', () async {
      final h = await backend.ask('hello') as Json;
      home = h['home'] as String;
      offered = (h['folders'] as List? ?? const []).cast<String>();
      if (h['settings'] is Map) settings.read((h['settings'] as Map).cast<String, dynamic>());
      chosen = settings.sources.toSet();
      await refreshDrives();
      problem = h['settings_note'] as String? ?? '';
    });
    await detect();
  }

  Future<void> save() async {
    try {
      await backend.ask('save_settings', {'settings': settings.write()});
    } on CoreError catch (e) {
      problem = e.message;
    }
    notifyListeners();
  }

  Future<void> refreshDrives() async {
    drives = (await backend.ask('drives') as List).cast<Json>();
    await refreshFree();
  }

  Future<void> refreshFree() async {
    free = null;
    if (settings.dest.isEmpty) return;
    for (final d in drives) {
      if (d['path'] == settings.dest) free = d['free'] as int?;
    }
    try {
      final p = await backend.ask('places', {'sources': const <String>[], 'dest': settings.dest, 'name': name}) as Json;
      free = p['free'] as int?;
    } on CoreError {
      // Not there just now; the footer says so when it matters.
    }
  }

  void toggleSource(String s) {
    chosen.contains(s) ? chosen.remove(s) : chosen.add(s);
    settings.sources = sources;
    save();
  }

  Future<void> addSource() async {
    final p = await backend.pickFolder('Look through this folder');
    if (p == null) return;
    chosen.add(p);
    if (!offered.contains(p) && !settings.sources.contains(p)) settings.sources = [...settings.sources, p];
    settings.sources = sources;
    await save();
  }

  Future<void> setDest(String? path) async {
    path ??= await backend.pickFolder('Keep the backup in this folder or drive');
    if (path == null) return;
    settings.dest = path;
    await refreshFree();
    await save();
  }

  // ------------------------------------------------------------ looking

  /// From Choose to Review: check the places, look, ask about Steam.
  Future<void> look() async {
    Json places = {};
    final ok = await doing('Checking the folders', () async {
      places = await backend.ask('places', {'sources': sources, 'dest': settings.dest, 'name': name}) as Json;
    });
    if (!ok) return;
    free = places['free'] as int?;
    for (final lib in (places['dest_steam'] as List? ?? const []).cast<Json>()) {
      await _askDestSteam(lib);
    }
    if (!await rescan()) return;
    if (steam.isNotEmpty) await _askSteam();
    tab = repos.isNotEmpty ? Tabs.git : (junk.isNotEmpty ? Tabs.junk : Tabs.folders);
    screen = Screen.review;
    notifyListeners();
  }

  Future<bool> rescan() async {
    progress = {};
    stopping = false;
    return doing('Looking', () async {
      scan = await backend.ask('scan', {'sources': sources, 'dest': settings.dest, 'days': settings.days}, (p) {
        progress = p;
        notifyListeners();
      }) as Json;
      if (stopping) throw CoreError('Stopped looking.');
      repos = (scan['repos'] as List).cast<Json>();
      junk = (scan['junk'] as List).cast<Json>();
      steam = (scan['steam'] as List).cast<Json>();
      repoPlan.removeWhere((k, _) => !repos.any((r) => r['path'] == k));
      // Ticked only where the core could show it is both remade and unused.
      junkOn
        ..clear()
        ..addAll([
          for (final j in junk)
            if (j['suggested'] == true) j['path'] as String,
        ]);
      tree.clear();
      checks.clear();
    });
  }

  Future<void> _askDestSteam(Json lib) async {
    final a = await question(
      Ask(
        'There is a Steam library on the backup drive',
        '${short(lib['path'] as String, home)} holds ${many(lib['games'] as int, 'game')}, ${size(lib['size'] as int)}. Keep it, or make room?',
        points: const [
          ('Games can be downloaded again; saves are left where they are', true),
          ('Stockpile can\'t tell whether a save has reached the Steam cloud', false),
        ],
        choices: const [('Move its games to the trash', false, 'trash'), ('Keep it', true, 'keep')],
      ),
    );
    if (a != 'trash') return;
    await doing('Moving the games to the trash', () async {
      final r = await backend.ask('dest_steam_trash', {'dest': settings.dest, 'path': lib['path'], 'sources': sources}) as Json;
      undo.add(('the Steam games on the drive', r['undo'] as int));
    });
    await refreshFree();
  }

  Iterable<Json> get games => steam.expand((l) => (l['games'] as List).cast<Json>());
  List<Json> get gamesWithSaves => [
    for (final g in games)
      if ((g['saves'] as List).isNotEmpty) g,
  ];
  int get steamSize => steam.fold(0, (a, l) => a + (l['size'] as int));
  int get saveSize => steam.fold(0, (a, l) => a + (l['save_size'] as int));

  Future<void> _askSteam() async {
    if (settings.steam != 'ask') {
      steamPlan = settings.steam == 'none' ? SteamPlan.none : SteamPlan.saves;
      return;
    }
    final noCloud = gamesWithSaves.where((g) => g['cloud'] != true).length;
    final a = await question(
      Ask(
        'Keep your Steam games in the backup?',
        'You can download games again, but some saves may exist only here.',
        points: [
          ('The whole library: ${size(steamSize)}', true),
          ('Saves found here: ${size(saveSize)}, for ${many(gamesWithSaves.length, 'game')}', true),
          if (noCloud > 0) ('$noCloud of them ${noCloud == 1 ? 'shows' : 'show'} no sign of cloud saves', false),
          ('Cloud saves can\'t be verified from the files on this computer', false),
        ],
        choices: const [
          ('Leave out everything', false, 'none'),
          ('Keep it all', false, 'all'),
          ('Only the saves', true, 'saves'),
        ],
      ),
    );
    steamPlan = SteamPlan.values.asNameMap()[a] ?? SteamPlan.saves;
  }

  // ------------------------------------------------------------ git

  RepoPlan planFor(String path) => repoPlan[path] ?? RepoPlan.keep;

  /// Nothing seen here that a remote lacks. Only asking the remote proves it.
  static bool looksSafe(Json r) =>
      r['error'] == null &&
      r['remote'] != null &&
      r['changes'] == 0 &&
      r['unpushed'] == 0 &&
      r['stashes'] == 0 &&
      (r['untracked_branches'] as List).isEmpty;

  List<String> get going => [
    for (final r in repos)
      if (planFor(r['path'] as String) == RepoPlan.both || planFor(r['path'] as String) == RepoPlan.gone) r['path'] as String,
    ...junkOn,
  ];

  List<Json> get removals => [
    for (final r in repos)
      if (planFor(r['path'] as String) == RepoPlan.both || planFor(r['path'] as String) == RepoPlan.gone) r,
  ];

  /// Choosing a removal asks the remote first; a refusal changes nothing.
  Future<void> setPlan(String path, RepoPlan p) async {
    if (p == RepoPlan.both || p == RepoPlan.gone) {
      Json? c;
      final ok = await doing('Asking the remote', () async {
        c = await backend.ask('delete_check', {
          'repo': path,
          'going': [...going, path],
        }) as Json;
      });
      if (!ok) return;
      final blockers = (c!['blockers'] as List).cast<String>();
      if (blockers.isNotEmpty) {
        await question(
          Ask(
            '${leaf(path)} can\'t be removed yet',
            'Some of it may exist only on this computer. Removing it now could lose that work.',
            points: [for (final b in blockers) (_sentence(b), false)],
            choices: const [('Back it up instead', true, 'keep')],
          ),
        );
        repoPlan[path] = RepoPlan.keep;
        notifyListeners();
        return;
      }
    }
    repoPlan[path] = p;
    notifyListeners();
  }

  static String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  void _replace(Json? info) {
    if (info == null) return;
    final i = repos.indexWhere((r) => r['path'] == info['path']);
    if (i >= 0) repos[i] = info;
    repoPlan.remove(info['path']);
  }

  Future<Json?> preview(String repo) async {
    Json? p;
    await doing('Reading the changes', () async => p = await backend.ask('commit_preview', {'repo': repo}) as Json);
    return p;
  }

  Future<bool> commit(String repo, List<String> files, String message, bool trusted) => doing('Committing', () async {
    final r = await backend.ask('commit', {'repo': repo, 'files': files, 'message': message, 'trusted': trusted}) as Json;
    _replace((r['info'] as Map?)?.cast<String, dynamic>());
  });

  /// Nothing is sent before the dialog that shows where to and what.
  Future<void> push(Iterable<String> paths) async {
    final said = <String>[];
    final groups = <Group>[];
    final asked = await doing('Asking the remote', () async {
      for (final path in paths) {
        busy = 'Asking the remote of ${leaf(path)}';
        notifyListeners();
        try {
          final p = await backend.ask('push_preview', {'repo': path}) as Json;
          List<Json> list(String k) => (p[k] as List).cast<Json>();
          final remote = p['remote'] as String;
          String line(Json b) {
            final n = b['ahead'] as int;
            return [
              '${b['name']} → $remote/${b['to']}',
              if (b['new'] == true) 'a new branch there',
              if (n > 0) many(n, 'new commit'),
            ].join(', ');
          }

          groups.add(
            Group('${leaf(path)} to $remote, ${p['url']}', '', [
              for (final b in list('shared')) Item(path, b['name'] as String, line(b), on: true),
              for (final b in list('unshared'))
                Item(
                  path,
                  b['name'] as String,
                  '${line(b)}. ${b['note'] == null ? '' : '${b['note']}. '}Ticking publishes it to this address.',
                  on: false,
                ),
              for (final t in (p['tags'] as List).cast<String>())
                Item(path, t, 'Tag $t, not on the remote. Ticking publishes it to this address.', on: false, tag: true),
            ]),
          );
        } on CoreError catch (e) {
          groups.add(Group(leaf(path), e.message, const []));
        }
      }
    });
    if (!asked || groups.isEmpty) return;
    final something = groups.any((g) => g.items.isNotEmpty);
    final a = await question(
      Ask(
        something ? 'Push these?' : 'Nothing to push',
        something
            ? 'Only what is ticked is sent. Nothing is forced.'
            : 'No branch or tag here is missing from its remote, or the remote could not be asked.',
        groups: groups,
        choices: [('Cancel', false, 'no'), if (something) ('Push', true, 'push')],
      ),
    );
    if (a != 'push') return;
    await doing('Pushing', () async {
      for (final path in paths) {
        final ticked = [
          for (final g in groups)
            for (final i in g.items)
              if (i.on && i.repo == path) i,
        ];
        if (ticked.isEmpty) continue;
        busy = 'Pushing ${leaf(path)}';
        notifyListeners();
        try {
          final r = await backend.ask('push', {
            'repo': path,
            'branches': [
              for (final i in ticked)
                if (!i.tag) i.name,
            ],
            'tags': [
              for (final i in ticked)
                if (i.tag) i.name,
            ],
          }) as Json;
          for (final f in ((r['pushed'] as Json)['failed'] as List).cast<String>()) {
            said.add('${leaf(path)}, $f');
          }
          _replace((r['info'] as Map?)?.cast<String, dynamic>());
        } on CoreError catch (e) {
          said.add('${leaf(path)}: ${e.message}');
        }
      }
    });
    if (said.isNotEmpty) {
      await question(
        Ask(
          'Not everything was pushed',
          'Nothing was forced or changed on the remote beyond what went through.',
          points: [for (final s in said) (s, false)],
          choices: const [('Close', true, 'ok')],
        ),
      );
    }
  }

  // ------------------------------------------------------------ the folder tree

  /// The same rule the core applies.
  bool takes(String path) {
    int depth(Set<String> rules) => rules.where((r) => within(path, r)).fold(-1, (a, r) => r.length > a ? r.length : a);
    final x = depth(excluded), i = depth(included);
    return x < 0 || i >= x;
  }

  void toggle(String path) {
    final was = takes(path);
    excluded.removeWhere((p) => within(p, path));
    included.removeWhere((p) => within(p, path));
    if (was == takes(path)) (was ? excluded : included).add(path);
    notifyListeners();
  }

  Future<void> expand(String path) async {
    if (open.remove(path)) {
      notifyListeners();
      return;
    }
    await doing('Reading', () async {
      tree[path] ??= (await backend.ask('children', {'path': path}) as List).cast<Json>();
      open.add(path);
    });
  }

  // ------------------------------------------------------------ the last check

  List<String> get excludes => {
    ...excluded,
    for (final j in junk) j['path'] as String,
    for (final r in repos)
      if (planFor(r['path'] as String) == RepoPlan.gone || planFor(r['path'] as String) == RepoPlan.skip) r['path'] as String,
    if (steamPlan != SteamPlan.all)
      for (final l in steam) ...(l['excludes'] as List).cast<String>(),
  }.toList();

  List<String> get includes => {
    ...included,
    if (steamPlan == SteamPlan.saves)
      for (final l in steam) ...(l['keeps'] as List).cast<String>(),
  }.toList();

  Json get _job => {
    'sources': sources,
    'dest': settings.dest,
    'name': name,
    'excludes': excludes,
    'includes': includes,
    'keep': {'days': settings.keepDays, 'count': settings.keepCount},
    'faster': settings.faster,
    // Not in the backup: remembered so that restore can offer to clone them.
    'removing': [
      for (final r in removals)
        if (planFor(r['path'] as String) == RepoPlan.gone) r['path'] as String,
    ],
  };

  String get setPath => '${settings.dest}/Stockpile/$name';

  bool get backsUp => settings.dest.isNotEmpty;

  Future<void> check() async {
    final ok = await doing('Checking', () async {
      plan = backsUp ? await backend.ask('plan', _job) as Json : {};
      checks.clear();
      for (final r in removals) {
        final path = r['path'] as String;
        busy = 'Asking the remote of ${leaf(path)}';
        notifyListeners();
        checks[path] = await backend.ask('delete_check', {'repo': path, 'going': going}) as Json;
      }
    });
    if (!ok) return;
    screen = Screen.check;
    notifyListeners();
  }

  bool get blocked => checks.values.any((c) => (c['blockers'] as List).isNotEmpty);
  bool get nothingToDo => !backsUp && removals.isEmpty && junkOn.isEmpty;

  // ------------------------------------------------------------ doing it

  Future<void> run({bool anyway = false, bool otherDrive = false}) async {
    if (settings.permanent && removals.isNotEmpty) {
      final a = await question(
        Ask(
          'Delete ${many(removals.length, 'project')} for good?',
          'Your setting skips the trash. This cannot be undone.',
          choices: const [('Cancel', true, 'no'), ('Delete for good', false, 'yes')],
        ),
      );
      if (a != 'yes') return;
    }
    screen = Screen.running;
    restoring = false;
    paused = false;
    stopping = false;
    progress = {};
    report = {};
    failures.clear();
    steps
      ..clear()
      ..addAll([
        if (backsUp) 'Reading and compressing',
        if (backsUp) 'Reading it back to check',
        if (removals.isNotEmpty) 'Removing projects',
        if (junkOn.isNotEmpty) 'Clearing out junk',
      ]);
    step = 0;
    notifyListeners();

    if (backsUp) {
      try {
        report = await backend.ask(
          'backup',
          {..._job, 'try_anyway': anyway, if (!otherDrive) 'expect_id': ?settings.ids[setPath]},
          (p) {
            progress = p;
            if (p['phase'] == 'checking') step = 1;
            notifyListeners();
          },
        ) as Json;
      } on CoreError catch (e) {
        return _refused(e.message, anyway: anyway, otherDrive: otherDrive);
      }
      final stopped = report['stopped'] as String?;
      if (stopped != null) return _stopped(stopped);
      settings.ids[setPath] = report['id'] as String;
      await save();
      step = 2;
    }
    await _remove();
  }

  Future<void> _refused(String why, {required bool anyway, required bool otherDrive}) async {
    screen = Screen.check;
    notifyListeners();
    final room = why.startsWith('there may not be room'), other = why.startsWith('this is not the backup');
    final a = await question(
      Ask(
        room ? 'The drive may be too small' : (other ? 'This looks like another drive' : 'The backup could not start'),
        '${_sentence(why)}.',
        choices: [
          ('Close', !room && !other, 'no'),
          if (room) ('Try anyway', false, 'anyway'),
          if (other) ('Use this drive', false, 'other'),
        ],
      ),
    );
    if (a == 'anyway') return run(anyway: true, otherDrive: otherDrive);
    if (a == 'other') return run(anyway: anyway, otherDrive: true);
  }

  Future<void> _stopped(String why) async {
    if (stopping) {
      problem = 'Stopped. Earlier backups are whole, and nothing was removed.';
      screen = Screen.check;
      notifyListeners();
      return;
    }
    final gone = why.contains('disconnected');
    final a = await question(
      Ask(
        gone ? '${leaf(settings.dest)} was disconnected' : 'The backup stopped',
        gone ? 'What is already stored is safe, and your files here were not touched.' : '${_sentence(why)}.',
        points: const [('Earlier backups on the drive are complete', true), ('Nothing was removed from this computer', true)],
        choices: const [('Stop the backup', false, 'stop'), ('Try again', true, 'again')],
        kind: gone ? 'unplugged' : '',
      ),
    );
    if (a == 'again') return run(otherDrive: false);
    screen = Screen.check;
    notifyListeners();
  }

  /// Only ever after the backup, where there is one, was proven.
  Future<void> _remove() async {
    freed = 0;
    removedRepos = 0;
    removedJunk = 0;
    final all = going;
    final bad = (report['failed'] as List? ?? const []).cast<String>();
    for (final r in removals) {
      final path = r['path'] as String;
      if (stopping) break;
      // What the backup could not read must not be removed on its word.
      if (planFor(path) == RepoPlan.both && bad.any((f) => f.contains('$path/') || f.contains('$path:'))) {
        failures.add('${leaf(path)} was kept: not all of it could be backed up.');
        continue;
      }
      progress = {'current': path};
      notifyListeners();
      try {
        final d = await backend.ask('delete', {
          'repo': path,
          'going': all,
          'token': checks[path]?['token'],
          'permanent': settings.permanent,
        }) as Json;
        if (d['undo'] != null) undo.add((leaf(path), d['undo'] as int));
        removedRepos++;
        freed += r['size'] as int;
        repos.removeWhere((x) => x['path'] == path);
      } on CoreError catch (e) {
        failures.add('${leaf(path)} was kept: ${e.message}');
      }
    }
    if (removals.isNotEmpty || junkOn.isNotEmpty) step = steps.length - 1;
    if (junkOn.isNotEmpty && !stopping) {
      notifyListeners();
      try {
        final r = await backend.ask('junk_remove', {'paths': junkOn.toList()}) as Json;
        final gone = (r['removed'] as List).cast<String>().toSet();
        removedJunk = gone.length;
        for (final j in junk) {
          if (gone.contains(j['path'])) freed += j['size'] as int;
        }
        junk.removeWhere((j) => gone.contains(j['path']));
        junkOn.removeAll(gone);
        if (gone.isNotEmpty) undo.add((many(gone.length, 'junk folder'), r['undo'] as int));
        failures.addAll((r['failed'] as List).cast<String>());
      } on CoreError catch (e) {
        failures.add(e.message);
      }
    }
    finished = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    screen = Screen.done;
    await refreshFree();
    notifyListeners();
  }

  Future<void> pause() async {
    paused = !paused;
    notifyListeners();
    await backend.ask(paused ? 'pause' : 'resume');
  }

  Future<void> stop() async {
    stopping = true;
    paused = false;
    notifyListeners();
    await backend.ask('cancel');
  }

  Future<void> putBack() => doing('Putting them back', () async {
    final left = <(String, int)>[];
    final said = <String>[];
    for (final u in undo.reversed) {
      final r = await backend.ask('undo', {'undo': u.$2}) as Json;
      final failed = (r['failed'] as List).cast<String>();
      if (failed.isNotEmpty) left.add(u);
      said.addAll(failed);
    }
    undo
      ..clear()
      ..addAll(left);
    failures.addAll(said);
    removedRepos = 0;
    removedJunk = 0;
    freed = 0;
  });

  // ------------------------------------------------------------ restore

  List<Json> sets = [];
  Json? set;
  String version = '';
  String under = '';
  List<Json> entries = [];
  String search = '';
  final picked = <String>{};

  /// 'back' (where they were) or 'other'.
  String putWhere = 'back';

  /// The backups seen on connected drives.
  List<Json> found = [];
  bool _detecting = false;

  /// Where the user says a backed-up folder goes now.
  final places = <String, String>{};

  /// Projects removed after being pushed, as the open version remembers them.
  List<Json> gone = [];

  /// Looks over the drives again; only reads, so it runs beside anything.
  Future<void> detect() async {
    if (_detecting) return;
    _detecting = true;
    try {
      final r = await backend.ask('detect', {'dest': settings.dest});
      if (r is! Map) return;
      final seen = (r['sets'] as List).cast<Json>();
      String key(List<Json> l) => [for (final s in l) '${s['path']} ${(s['versions'] as List).length}'].join('\n');
      if (key(seen) == key(found)) return;
      found = seen;
      notifyListeners();
      if (screen == Screen.restore && set == null && found.isNotEmpty && !working) await openRestore();
    } on CoreError {
      // Looked again in a moment.
    } finally {
      _detecting = false;
    }
  }

  Future<void> openRestore([String? first]) async {
    screen = Screen.restore;
    set = null;
    sets = [];
    entries = [];
    gone = [];
    picked.clear();
    notifyListeners();
    await detect();
    if (set != null) return;
    await doing('Reading the backup', () async {
      final here = settings.dest.isEmpty
          ? const <Json>[]
          : (await backend.ask('sets', {'dest': settings.dest}) as List).cast<Json>();
      sets = [...here, ...found.where((f) => !here.any((h) => h['path'] == f['path']))];
      if (sets.isEmpty) return;
      await _openSet(
        sets.firstWhere(
          (s) => s['path'] == first,
          orElse: () => sets.firstWhere((s) => s['path'] == setPath, orElse: () => sets.first),
        ),
      );
    });
  }

  Future<void> _openSet(Json s) async {
    set = s;
    places.clear();
    gone = [];
    final v = (s['versions'] as List).cast<Json>();
    if (v.isEmpty) return;
    await _openVersion(v.first['id'] as String);
  }

  Future<void> chooseSet(Json s) => doing('Reading the backup', () => _openSet(s));

  Future<void> _openVersion(String id) async {
    version = id;
    under = '';
    search = '';
    picked.clear();
    await _list();
    gone = ((await backend.ask('removed', {'set': set!['path'], 'version': version})) as List? ?? const []).cast<Json>();
  }

  Future<void> chooseVersion(String id) => doing('Reading the backup', () => _openVersion(id));

  Future<void> _list() async {
    final args = {'set': set!['path'], 'version': version};
    entries = (await backend.ask(search.isEmpty ? 'browse' : 'find', {
      ...args,
      if (search.isEmpty) 'under': under else 'text': search,
    }) as List).cast<Json>();
  }

  Future<void> goTo(String path) => doing('Reading', () async {
    under = path;
    search = '';
    await _list();
  });

  Future<void> find(String text) => doing('Searching', () async {
    search = text.trim();
    await _list();
  });

  void pick(String path) {
    picked.contains(path) ? picked.remove(path) : picked.add(path);
    notifyListeners();
  }

  /// Says what would happen, lets the places be changed, and asks how to
  /// treat files in the way. Null when the user backs out.
  Future<(String?, bool)?> _confirm(List<String> paths) async {
    String? target;
    if (putWhere == 'other') {
      target = await backend.pickFolder('Put the files in this folder');
      if (target == null) return null;
    }
    while (true) {
      Json? p;
      final ok = await doing('Comparing with what is here', () async {
        p = await backend.ask('restore_plan', {
          'set': set!['path'],
          'version': version,
          'paths': paths,
          'target': ?target,
          'map': places,
        }) as Json;
      });
      if (!ok) return null;
      final at = (p!['places'] as List).cast<Json>();
      final drives = (p!['drives'] as List).cast<Json>();
      final enough = p!['enough'] as bool;
      final inWay = p!['in_way'] as int;
      final fresh = p!['new'] as int;
      final away = [
        for (final x in at)
          if (x['state'] == 'away') x,
      ];
      final a = await question(
        Ask(
          enough ? 'Bring these back?' : 'There is not enough room',
          '${many(fresh, 'file')} not here now, ${p!['same']} already here and unchanged, $inWay in the way.',
          points: [
            if (target != null) ('Into ${short(target, home)}', true),
            for (final x in at)
              if (x['state'] == 'away')
                ('${x['from']} is left out: ${x['why']}', false)
              else if (x['state'] == 'mapped')
                ('${x['from']} → ${x['to']}', true)
              else
                ('${short(x['to'] as String, home)}, where it was', true),
            for (final d in drives)
              (
                '${size(d['need'] as int)} to write on ${short(d['at'] as String, home)}, ${size(d['free'] as int)} free',
                (d['free'] as int) >= (d['need'] as int),
              ),
            if (inWay > 0) ('Keep both gives the restored file another name. Replace moves the one here to the trash.', true),
            for (final f in (p!['failed'] as List).cast<String>().take(4))
              if (away.isEmpty) (f, false),
          ],
          choices: [
            const ('Cancel', false, 'no'),
            for (var i = 0; i < at.length; i++)
              (
                at[i]['state'] == 'away'
                    ? 'Choose where for ${leaf(at[i]['from'] as String)}'
                    : 'Move ${leaf(at[i]['from'] as String)}',
                false,
                'at:$i',
              ),
            if (enough && inWay > 0) const ('Replace', false, 'replace'),
            if (enough) (inWay > 0 ? 'Keep both' : 'Bring them back', true, 'keep'),
          ],
        ),
      );
      if (a != null && a.startsWith('at:')) {
        final x = at[int.parse(a.substring(3))];
        final to = await backend.pickFolder('Put ${leaf(x['from'] as String)} here');
        if (to != null) places[x['from'] as String] = to;
        continue;
      }
      return a == 'keep' || a == 'replace' ? (target, a == 'replace') : null;
    }
  }

  /// Clones the removed projects back to where they were.
  Future<void> cloneBack() async {
    final missing = [
      for (final g in gone)
        if (g['there'] != true) g,
    ];
    final a = await question(
      Ask(
        'Bring back removed projects?',
        'They were removed after being pushed, so they come from their remotes and not from the backup.',
        points: [for (final g in missing) ('${short(g['to'] as String, home)} from ${g['remote']}', true)],
        choices: const [('Cancel', false, 'no'), ('Clone them', true, 'yes')],
      ),
    );
    if (a != 'yes') return;
    final failed = <String>[];
    var done = 0;
    stopping = false;
    await doing('Cloning', () async {
      for (final g in missing) {
        if (stopping) break;
        busy = 'Cloning ${leaf(g['to'] as String)}';
        notifyListeners();
        try {
          await backend.ask('clone', {'set': set!['path'], 'version': version, 'path': g['path'], 'map': places});
          g['there'] = true;
          done++;
        } on CoreError catch (e) {
          failed.add('${leaf(g['to'] as String)}: ${e.message}');
        }
      }
    });
    await question(
      Ask(
        failed.isEmpty ? 'The projects are back' : 'Not every project could be cloned',
        '${many(done, 'project')} cloned.',
        points: [for (final f in failed) (f, false)],
        choices: const [('Close', true, 'ok')],
      ),
    );
  }

  /// [all] brings back the whole version.
  Future<void> restore({bool all = false}) async {
    final paths = all ? const <String>[] : picked.toList();
    final how = await _confirm(paths);
    if (how == null) return;
    final (target, replace) = how;
    screen = Screen.running;
    restoring = true;
    paused = false;
    stopping = false;
    progress = {};
    steps
      ..clear()
      ..add('Bringing files back');
    step = 0;
    notifyListeners();
    Json? r;
    String? error;
    try {
      r = await backend.ask(
        'restore',
        {'set': set!['path'], 'version': version, 'paths': paths, 'target': ?target, 'replace': replace, 'map': places},
        (p) {
          progress = p;
          notifyListeners();
        },
      ) as Json;
    } on CoreError catch (e) {
      error = e.message;
    }
    screen = Screen.restore;
    restoring = false;
    notifyListeners();
    if (r == null) {
      problem = error ?? '';
      notifyListeners();
      return;
    }
    final failed = (r['failed'] as List).cast<String>();
    await question(
      Ask(
        r['stopped'] != null
            ? 'Restoring stopped'
            : (failed.isEmpty ? 'Your files are back' : 'Some files could not be brought back'),
        '${many(r['restored'] as int, 'file')} restored, ${r['already_there']} already there unchanged, ${r['renamed']} put beside an existing file, ${r['trashed']} old moved to the trash.',
        points: [
          if (r['stopped'] != null) (r['stopped'] as String, false),
          for (final f in failed.take(8)) (f, false),
          if (failed.length > 8) ('and ${failed.length - 8} more', false),
          for (final n in (r['notes'] as List).cast<String>().take(4)) (n, false),
        ],
        choices: const [('Close', true, 'ok')],
      ),
    );
  }

  // ------------------------------------------------------------ checking the backup

  String lastCheck = '';

  Future<void> checkBackup({bool repair = false}) async {
    if (settings.dest.isEmpty) {
      problem = 'Choose where the backup is first.';
      notifyListeners();
      return;
    }
    Json? r;
    progress = {};
    stopping = false;
    final ok = await doing(repair ? 'Repairing' : 'Reading the whole backup', () async {
      r = await backend.ask('check', {'set': setPath, 'repair': repair}, (p) {
        progress = p;
        notifyListeners();
      }) as Json;
    });
    if (!ok) return;
    final damaged = (r!['damaged'] as List).cast<String>();
    final good = r!['ok'] == true;
    lastCheck = good ? 'Last checked just now: no damage.' : 'Last checked just now: damage found.';
    final a = await question(
      Ask(
        good ? 'No damage found' : 'Part of the backup is damaged',
        good ? '${many(r!['packs'] as int, 'piece')} of the backup read and compared.' : 'Only the files below use the damaged part. Repair sets it aside so that the next backup stores them again; older versions lose what else was in it.',
        points: [
          for (final d in damaged.take(10)) (d, false),
          if (damaged.length > 10) ('and ${damaged.length - 10} more', false),
          for (final n in (r!['notes'] as List).cast<String>().take(4)) (n, false),
        ],
        choices: [('Close', good || repair, 'ok'), if (!good && !repair) ('Repair', true, 'repair')],
      ),
    );
    if (a == 'repair') await checkBackup(repair: true);
  }
}
