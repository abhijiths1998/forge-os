// The core, played by the test: nothing on this computer is read or changed.
import 'package:stockpile/backend.dart';

class Fake extends Backend {
  final calls = <(String, Json)>[];
  final answers = <String, dynamic Function(Json)>{};
  String? folder;

  List<String> get commands => [for (final c in calls) c.$1];

  Json last(String cmd) => calls.lastWhere((c) => c.$1 == cmd).$2;

  @override
  Future<dynamic> ask(String cmd, [Json args = const {}, void Function(Json)? onProgress]) async {
    calls.add((cmd, args));
    final a = answers[cmd];
    return a == null ? null : a(args);
  }

  @override
  Future<String?> pickFolder(String title) async => folder;
}

Json repo(String name, {int changes = 0, int unpushed = 0, String? remote = 'u'}) => {
  'path': '/h/Projects/$name',
  'name': name,
  'branch': 'main',
  'changes': changes,
  'unpushed': unpushed,
  'untracked_branches': <dynamic>[],
  'stashes': 0,
  'remote': remote,
  'size': 1000000,
  'submodules': false,
  'risky': <dynamic>[],
  'error': null,
};

Json junk(String path, {bool suggested = true, List<String> usedBy = const []}) => {
  'path': path,
  'kind': 'build',
  'proof': 'Cargo.toml',
  'remake': 'cargo build',
  'size': 5000000,
  'last_used': 0,
  'project_changed': 0,
  'idle_days': 90,
  'used_by': usedBy,
  'suggested': suggested,
  'reason': 'Cargo.toml makes it again.',
};

Json library() => {
  'path': '/h/Steam',
  'install': true,
  'size': 90000000000,
  'games': [
    {
      'appid': '1',
      'name': 'Tidebound',
      'size': 1,
      'cloud': false,
      'saves': ['/h/Steam/s'],
      'save_size': 1000,
    },
  ],
  'excludes': ['/h/Steam'],
  'keeps': ['/h/Steam/userdata'],
  'saves': ['/h/Steam/s'],
  'save_size': 1000,
};

Fake world({List<Json>? repos, List<Json>? junkFound, List<Json>? steam}) {
  final f = Fake();
  f.answers.addAll({
    'hello': (_) => <String, dynamic>{
      'home': '/h',
      'folders': ['/h/Projects', '/h/Documents'],
      'settings': null,
    },
    'drives': (_) => <dynamic>[
      <String, dynamic>{'path': '/run/media/u/SSD', 'name': 'SSD', 'free': 447000000000},
    ],
    'places': (_) => <String, dynamic>{'free': 447000000000, 'dest_steam': <dynamic>[]},
    'scan': (_) => <String, dynamic>{
      'sources': ['/h/Projects'],
      'repos': repos ?? [repo('app'), repo('notes', changes: 2)],
      'junk':
          junkFound ??
          [
            junk('/h/Projects/app/target'),
            junk('/h/Projects/app/.venv', suggested: false, usedBy: ['python is using it']),
          ],
      'steam': steam ?? <Json>[],
      'totals': {'git': 1, 'junk': 1, 'steam': 0, 'other': 123456},
      'problems': <dynamic>[],
    },
    'plan': (_) => <String, dynamic>{
      'files': 12,
      'bytes': 2000000000,
      'new_bytes': 1000000,
      'free': 447000000000,
      'enough': true,
    },
    'delete_check': (a) => <String, dynamic>{
      'path': a['repo'],
      'blockers': <dynamic>[],
      'warnings': ['Its local git settings are not on the remote.'],
      'ignored': [
        <String, dynamic>{'path': 'secret.local', 'size': 12},
      ],
      'token': 't',
    },
    'backup': (_) => <String, dynamic>{
      'id': 'i',
      'set': 's',
      'version': 'v',
      'files': 12,
      'original': 2000000000,
      'added': 1000,
      'on_drive': 5000,
      'failed': <dynamic>[],
      'notes': <dynamic>[],
      'stopped': null,
    },
    'delete': (_) => <String, dynamic>{'undo': 0},
    'push_preview': (a) => <String, dynamic>{
      'remote': 'origin',
      'url': 'https://example.invalid/sam/app.git',
      'shared': <dynamic>[
        <String, dynamic>{'name': 'main', 'ahead': 2, 'to': 'main', 'new': false, 'note': null},
      ],
      'unshared': <dynamic>[
        <String, dynamic>{'name': 'scratch', 'ahead': 1, 'to': 'scratch', 'new': true, 'note': 'scratch is set to follow main'},
      ],
      'tags': <dynamic>['v1'],
    },
    'push': (a) => <String, dynamic>{
      'pushed': <String, dynamic>{'failed': <dynamic>[]},
      'info': null,
    },
    'detect': (_) => <String, dynamic>{'sets': <dynamic>[], 'silent': <dynamic>[]},
    'removed': (_) => <dynamic>[],
    'restore_plan': (a) => <String, dynamic>{
      'places': <dynamic>[
        <String, dynamic>{'from': '/home/old/Projects', 'to': '/h/Projects', 'state': 'mapped', 'why': ''},
      ],
      'new': 3,
      'same': 1,
      'in_way': 1,
      'bytes': 100,
      'drives': <dynamic>[
        <String, dynamic>{'at': '/h', 'need': 100, 'free': 1000000},
      ],
      'enough': true,
      'failed': <dynamic>[],
    },
    'sets': (_) => <dynamic>[
      <String, dynamic>{
        'name': 'pc',
        'path': '/run/media/u/SSD/Stockpile/pc',
        'id': 'i',
        'on_drive': 5000,
        'original': 2000000000,
        'sources': ['/h/Projects'],
        'error': null,
        'versions': [
          <String, dynamic>{'id': 'v', 'time': 1798460000, 'files': 12, 'original': 2000000000, 'added': 1000},
        ],
      },
    ],
    'browse': (_) => <dynamic>[
      <String, dynamic>{'path': '/h/Projects', 'name': 'Projects', 'dir': true, 'link': null, 'size': 0, 'changed': 1798460000},
    ],
    'junk_remove': (a) => <String, dynamic>{'removed': a['paths'], 'failed': <dynamic>[], 'undo': 1},
  });
  return f;
}
