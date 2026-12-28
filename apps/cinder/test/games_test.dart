import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:cinder/games.dart';
import 'package:cinder/gamepad.dart';
import 'package:cinder/scores.dart';

const _json = '''
[
  {"id": "a", "name": "Alpha", "description": "First.",
   "controls": [["Space", "Jump"], ["Esc", "Pause"]],
   "needsGpu": true, "exec": "/usr/bin/a", "cover": "/c/a.png",
   "highScoreFile": "~/.local/share/doomedl/a/best", "highScoreFormat": "int"},
  {"id": "b", "name": "Beta", "controls": [], "needsGpu": false,
   "exec": "/usr/bin/b", "cover": "/c/b.png", "highScoreFile": null},
  {"name": "Broken: no id or exec"}
]
''';

void main() {
  test('parses games and skips a broken entry', () {
    final games = parseGames(_json);
    expect(games.map((g) => g.id), ['a', 'b']);
    expect(games[0].needsGpu, isTrue);
    expect(games[0].controls, [('Space', 'Jump'), ('Esc', 'Pause')]);
    expect(games[1].highScoreFile, isNull);
    expect(games[1].description, '');
  });

  test('anything but a list gives no games', () {
    expect(parseGames('{"a": 1}'), isEmpty);
  });

  test('FORGE_GAMES_JSON overrides the path', () {
    expect(gamesJsonPath({}), defaultGamesJson);
    expect(gamesJsonPath({'FORGE_GAMES_JSON': '/x.json'}), '/x.json');
  });

  test('loads from a file; a missing or bad file gives none', () async {
    final dir = Directory.systemTemp.createTempSync('arcade');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/games.json')..writeAsStringSync(_json);
    expect((await loadGames(f.path)).length, 2);
    expect(await loadGames('${dir.path}/none.json'), isEmpty);
    f.writeAsStringSync('not json');
    expect(await loadGames(f.path), isEmpty);
  });

  test('the shipped games.json lists every game, each with what Cinder needs', () async {
    final games = await loadGames('../../packages/forge-games/games.json');
    expect(games.length, 24);
    expect(games.map((g) => g.id).toSet().length, games.length);
    expect(games.where((g) => g.needsGpu).map((g) => g.id), ['port-calder', 'hardlight', 'supertuxkart']);
    expect(games.firstWhere((g) => g.id == 'port-calder').highScoreFile, isNull);
    final arch = games.where((g) => g.package != null).toList();
    expect(arch.map((g) => g.id), ['supertux', 'rocksndiamonds', 'supertuxkart']);
    // SuperTuxKart is not installed here and was never played: no pad mark.
    expect(arch.where((g) => g.padTested).map((g) => g.id), ['supertux', 'rocksndiamonds']);
    expect(games.where((g) => g.package == null).every((g) => g.padTested), isTrue);
    // The budgets: SuperTuxKart came out of the first 1 GB, the others share
    // 350 MB with the games built here.
    expect(arch.where((g) => g.id != 'supertuxkart').fold(0, (n, g) => n + g.sizeMb!), lessThan(350));
  });

  test('a package name is only a package name', () {
    final g = parseGames('[{"id":"a","name":"A","exec":"/a","package":"x; rm -rf ~"}]').single;
    expect(g.package, isNull);
  });

  group('scores', () {
    test('int format reads the first number', () {
      expect(parseScores('1200 0.0022 1.2 0\n', 'int').single.score, 1200);
      expect(parseScores('0\n', 'int'), isEmpty);
    });

    test('table format reads NAME score level and drops zeros', () {
      final s = parseScores('AAA 5000 3\nBBB 0 0\nCCC 900 1\n', 'table');
      expect(s.map((e) => (e.name, e.score, e.level)), [('AAA', 5000, 3), ('CCC', 900, 1)]);
    });

    test('paths follow XDG_DATA_HOME', () {
      expect(expandScorePath('~/.local/share/x/best', {'HOME': '/h'}), '/h/.local/share/x/best');
      expect(expandScorePath('~/.local/share/x/best', {'HOME': '/h', 'XDG_DATA_HOME': '/d'}),
          '/d/x/best');
    });
  });

  group('pad layouts', () {
    List<int> ev(int value, int type, int number) =>
        [0, 0, 0, 0, value & 0xff, (value >> 8) & 0xff, type, number];
    // Capability lines as /sys gives them for these drivers.
    // xpad and hid-playstation: X Y Z RX RY RZ HAT0X HAT0Y.
    final xbox = PadLayout.fromCapabilities('3003f', '7cdb000000000000 0 0 0 0');
    // hid-nintendo: X Y RX RY HAT0X HAT0Y, with two more shoulder buttons.
    final pro = PadLayout.fromCapabilities('3001b', '7fdb000000000000 0 0 0 0');

    test('the d-pad is found wherever the driver numbers it', () {
      expect(parsePadEvent(ev(-32767, 2, 6), xbox), PadAction.left);
      expect(parsePadEvent(ev(32767, 2, 5), pro), PadAction.down);
      // Axis 5 is a trigger on an Xbox pad, not the d-pad.
      expect(parsePadEvent(ev(32767, 2, 5), xbox), isNull);
    });

    test('the bottom button plays, the right one goes back, Start plays', () {
      expect(parsePadEvent(ev(1, 1, 0), xbox), PadAction.select);
      expect(parsePadEvent(ev(1, 1, 1), xbox), PadAction.back);
      expect(xbox.select.length, 2);
    });

    test('a generic joystick uses its first two buttons', () {
      // X Y, buttons from BTN_TRIGGER.
      final stick = PadLayout.fromCapabilities('3', 'fff00000000 0 0 0 0');
      expect(parsePadEvent(ev(1, 1, 0), stick), PadAction.select);
      expect(parsePadEvent(ev(1, 1, 1), stick), PadAction.back);
    });

    test('one push of a stick moves once', () {
      final r = PadReader(xbox);
      expect(r.read(ev(30000, 2, 0)), PadAction.right);
      expect(r.read(ev(32000, 2, 0)), isNull);
      expect(r.read(ev(100, 2, 0)), isNull);
      expect(r.read(ev(30000, 2, 0)), PadAction.right);
    });

    test('button names follow the pad', () {
      expect(PadInfo(padKind('054c\n')).selectLabel, 'Cross');
      expect(PadInfo(padKind('057e')).selectLabel, 'B');
      expect(PadInfo(padKind('045e')).selectLabel, 'A');
    });
  });

  group('gamepad', () {
    List<int> ev(int value, int type, int number) =>
        [0, 0, 0, 0, value & 0xff, (value >> 8) & 0xff, type, number];

    test('buttons and the d-pad', () {
      expect(parsePadEvent(ev(1, 1, 0)), PadAction.select);
      expect(parsePadEvent(ev(1, 1, 1)), PadAction.back);
      expect(parsePadEvent(ev(0, 1, 0)), isNull); // release
      expect(parsePadEvent(ev(-32767, 2, 6)), PadAction.left);
      expect(parsePadEvent(ev(32767, 2, 7)), PadAction.down);
      expect(parsePadEvent(ev(1000, 2, 0)), isNull); // stick at rest
      expect(parsePadEvent(ev(1, 0x81, 0)), isNull); // initial state
    });
  });
}
