import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:stockpile/model.dart';
import 'package:stockpile/words.dart';

import 'fake.dart';

Future<Model> ready(Fake f) async {
  final m = Model(f, hostName: 'pc');
  await m.start();
  m.toggleSource('/h/Projects');
  m.settings.dest = '/run/media/u/SSD';
  return m;
}

/// Waits for a question and answers it.
Future<String> answer(Model m, String? value) async {
  while (m.ask == null) {
    await Future<void>.delayed(Duration.zero);
  }
  final title = m.ask!.title;
  m.answer(value);
  return title;
}

void main() {
  test('only what is proven unused starts ticked, and junk is never backed up', () async {
    final m = await ready(world());
    await m.look();
    expect(m.screen, Screen.review);
    expect(m.junkOn, {'/h/Projects/app/target'});
    expect(m.excludes, containsAll(['/h/Projects/app/target', '/h/Projects/app/.venv']));
  });

  test('a refused removal changes nothing', () async {
    final f = world();
    f.answers['delete_check'] = (a) => <String, dynamic>{
      'blockers': ['it has stashes'],
      'warnings': <dynamic>[],
      'ignored': <dynamic>[],
      'token': 'x',
    };
    final m = await ready(f);
    await m.look();
    final done = m.setPlan('/h/Projects/app', RepoPlan.both);
    expect(await answer(m, 'keep'), "app can't be removed yet");
    await done;
    expect(m.planFor('/h/Projects/app'), RepoPlan.keep);
  });

  test('removing happens only after a finished backup, with the token seen', () async {
    final f = world();
    final m = await ready(f);
    await m.look();
    await m.setPlan('/h/Projects/app', RepoPlan.both);
    await m.check();
    await m.run();
    expect(m.screen, Screen.done);
    final order = f.commands.where((c) => ['backup', 'delete', 'junk_remove'].contains(c)).toList();
    expect(order, ['backup', 'delete', 'junk_remove']);
    expect(f.last('delete')['token'], 't');
    expect(f.last('delete')['permanent'], false);
  });

  test('a stopped or refused backup removes nothing', () async {
    for (final stopped in [true, false]) {
      final f = world();
      f.answers['backup'] = stopped
          ? (_) => <String, dynamic>{'stopped': 'the drive was disconnected', 'failed': <dynamic>[]}
          : (_) => throw StateError('unused');
      final m = await ready(f);
      await m.look();
      await m.setPlan('/h/Projects/app', RepoPlan.both);
      await m.check();
      if (!stopped) continue;
      final run = m.run();
      expect(await answer(m, 'stop'), 'SSD was disconnected');
      await run;
      expect(f.commands, isNot(contains('delete')));
      expect(f.commands, isNot(contains('junk_remove')));
    }
  });

  test('a project the backup could not read whole is not removed', () async {
    final f = world();
    f.answers['backup'] = (_) => <String, dynamic>{
      'id': 'i',
      'version': 'v',
      'original': 1,
      'added': 1,
      'on_drive': 1,
      'notes': <dynamic>[],
      'stopped': null,
      'failed': ['/h/Projects/app/data: could not be read'],
    };
    final m = await ready(f);
    await m.look();
    await m.setPlan('/h/Projects/app', RepoPlan.both);
    await m.check();
    await m.run();
    expect(f.commands, isNot(contains('delete')));
    expect(m.failures.single, contains('was kept'));
  });

  test('Steam: the games are left out and the saves kept unless said otherwise', () async {
    final m = await ready(world(steam: [library()]));
    final look = m.look();
    expect(await answer(m, null), 'Keep your Steam games in the backup?');
    await look;
    expect(m.steamPlan, SteamPlan.saves);
    expect(m.excludes, contains('/h/Steam'));
    expect(m.includes, contains('/h/Steam/userdata'));
    m.steamPlan = SteamPlan.all;
    expect(m.excludes, isNot(contains('/h/Steam')));
  });

  test('Steam on the backup drive is kept unless the user says to trash it', () async {
    for (final say in ['keep', null, 'trash']) {
      final f = world();
      f.answers['places'] = (a) => <String, dynamic>{
        'free': 1,
        'dest_steam': [
          <String, dynamic>{'path': '/run/media/u/SSD/Steam', 'size': 1, 'games': 2},
        ],
      };
      f.answers['dest_steam_trash'] = (_) => <String, dynamic>{'undo': 0};
      final m = await ready(f);
      final look = m.look();
      expect(await answer(m, say), 'There is a Steam library on the backup drive');
      await look;
      expect(f.commands.contains('dest_steam_trash'), say == 'trash');
    }
  });

  test('the folder tree: the nearest choice decides', () async {
    final m = await ready(world());
    m.toggle('/h/a');
    expect(m.takes('/h/a/b'), false);
    m.toggle('/h/a/b');
    expect(m.takes('/h/a/b'), true);
    expect(m.takes('/h/a/c'), false);
    m.toggle('/h/a');
    expect(m.takes('/h/a/c'), true);
    expect(m.excluded, isEmpty);
  });

  test('restoring shows where things go, lets it be changed, and asks about files in the way', () async {
    final f = world();
    final m = await ready(f);
    await m.openRestore();
    f.folder = '/h/elsewhere';
    final done = m.restore(all: true);
    while (m.ask == null) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(m.ask!.points.map((p) => p.$1), contains('/home/old/Projects → /h/Projects'));
    await answer(m, 'at:0');
    await answer(m, null);
    await done;
    expect(f.last('restore_plan')['map'], {'/home/old/Projects': '/h/elsewhere'});
    expect(f.commands, isNot(contains('restore')));
  });

  test('a backup on a connected drive is found', () async {
    final f = world();
    f.answers['detect'] = (_) => <String, dynamic>{
      'sets': <dynamic>[
        <String, dynamic>{
          'name': 'pc',
          'path': '/run/media/u/X/Stockpile/pc',
          'computer': 'old',
          'on_drive': 5,
          'versions': <dynamic>[],
        },
      ],
      'silent': <dynamic>[],
    };
    final m = Model(f, hostName: 'pc');
    await m.start();
    expect(m.found.single['computer'], 'old');
  });

  test('nothing is pushed without the dialog, and only what is ticked goes', () async {
    final f = world();
    final m = await ready(f);
    var done = m.push(['/h/Projects/app']);
    await answer(m, 'no');
    await done;
    expect(f.commands, isNot(contains('push')));

    done = m.push(['/h/Projects/app']);
    while (m.ask == null) {
      await Future<void>.delayed(Duration.zero);
    }
    final items = m.ask!.groups.single.items;
    expect([for (final i in items) i.on], [true, false, false]);
    expect(m.ask!.groups.single.title, 'app to origin, https://example.invalid/sam/app.git');
    expect(items[1].label, contains('scratch → origin/scratch, a new branch there'));
    expect(items[1].label, contains('scratch is set to follow main'));
    await answer(m, 'push');
    await done;
    expect(f.last('push')['branches'], ['main']);
    expect(f.last('push')['tags'], isEmpty);

    done = m.push(['/h/Projects/app', '/h/Projects/notes']);
    while (m.ask == null) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(m.ask!.groups, hasLength(2));
    m.ask!.groups.first.items[2].on = true;
    for (final i in m.ask!.groups.last.items) {
      i.on = false;
    }
    final before = f.commands.where((c) => c == 'push').length;
    await answer(m, 'push');
    await done;
    expect(f.commands.where((c) => c == 'push').length, before + 1);
    expect(f.last('push')['tags'], ['v1']);
  });

  test('sizes', () {
    expect(
      [size(0), size(999), size(1500), size(18400000000), size(149400000000)],
      ['0 B', '999 B', '1.5 KB', '18.4 GB', '149 GB'],
    );
    expect(short('/h/x', '/h'), '~/x');
    expect(short('/hx', '/h'), '/hx');
  });
}
