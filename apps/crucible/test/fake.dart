// An invented computer: nothing here runs a program or touches a disk.
import 'dart:async';

import 'package:crucible/backend.dart';

const gb = 1000000000;

Json _part(String path, int size, String text, String fstype, {bool esp = false}) =>
    {'path': path, 'size': size, 'size_text': text, 'fstype': fstype, 'label': '', 'esp': esp, 'container': false};

Json _disk(String path, String name, int size, String text, List<Json> parts, {String? excluded, String? why}) => {
      'id': {'path': path, 'model': name, 'serial': 'S', 'size': size, 'table_hash': 'h'},
      'name': name,
      'size': size,
      'size_text': text,
      'table': parts.isEmpty ? '' : 'gpt',
      'usb': false,
      'removable': false,
      'excluded': excluded,
      'why': why,
      'parts': parts,
      'empty': parts.isEmpty,
    };

class FakeBackend implements Backend {
  String firmware = 'uefi64';
  String? secureBoot;
  List<String> taken = ['power', 'kvm'];
  Json shrink = {'state': 'possible', 'keep': 570 * gb};
  int windowsGb = 999;
  String? planError;
  final installs = <(Json, String)>[];
  final keyboards = <String>[];
  var events = StreamController<Json>();
  int restarts = 0;
  Json? lastChoice;
  bool reversed = false;
  String tableHash = 'h', serial = 'S';

  @override
  Future<Json> probe() async => {
        'firmware': firmware,
        'secure_boot': secureBoot,
        'taken': taken,
        'memory': 16 * (1 << 30),
        'min_beside': 60 * gb,
        'languages': [
          {'id': 'en_IN.UTF-8', 'name': 'English (India)'},
          {'id': 'en_US.UTF-8', 'name': 'English (United States)'},
          {'id': 'te_IN.UTF-8', 'name': 'తెలుగు'},
        ],
        'keyboards': [
          {'layout': 'us', 'variant': '', 'name': 'English (US)'},
          {'layout': 'in', 'variant': 'eng', 'name': 'English (India, with rupee)'},
          {'layout': 'de', 'variant': '', 'name': 'German'},
        ],
        'disks': _order([
          _disk('/dev/nvme0n1', 'Samsung SSD 990', 1000 * gb, '1 TB', [
            _part('/dev/nvme0n1p1', gb ~/ 10, '100 MB', 'vfat', esp: true),
            _part('/dev/nvme0n1p3', windowsGb * gb, '$windowsGb GB', 'ntfs'),
          ]),
          _disk('/dev/nvme1n1', 'Crucial P3', 500 * gb, '500 GB', []),
          _disk('/dev/sda', 'USB Stick', 32 * gb, '32 GB', [], excluded: 'boot_medium', why: 'It is the stick this system started from.'),
        ]),
      };

  List<Json> _order(List<Json> disks) {
    for (final d in disks) {
      d['id'] = {...d['id'] as Json, 'table_hash': tableHash, 'serial': serial};
    }
    return reversed ? disks.reversed.toList() : disks;
  }

  @override
  Future<List<dynamic>> inspect() async => [
        {'part': '/dev/nvme0n1p3', 'windows': true, 'shrink': shrink},
      ];

  @override
  Future<Json> plan(Json choice, List<dynamic> ntfs) async {
    lastChoice = choice;
    if (planError != null) throw BackendError(planError!);
    final erase = choice['mode']['kind'] == 'erase';
    return {
      'plan': {'choice': choice},
      'summary': {
        'loss': erase ? 'Everything on Samsung SSD 990 will be erased' : 'Windows and your files stay',
        'loss_more': erase ? 'Windows (nvme0n1p3, 999 GB). This can\'t be undone.' : 'Windows shrinks from 999 GB to 699 GB to make room. Back up anything you can\'t replace first.',
        'confirm': erase ? 'Erase this disk. I have copies of what I need.' : 'This is right. Start installing.',
        'button': erase ? 'Erase and install' : 'Install',
        'after': [
          if (!erase) {'label': 'Windows and your files, 699 GB', 'bytes': 699 * gb, 'tone': 'windows'},
          {'label': erase ? 'Forge OS, 1 TB' : 'Forge OS, 300 GB', 'bytes': erase ? 1000 * gb : 300 * gb, 'tone': 'forge'},
        ],
        'before': [],
        'facts': [
          {'name': 'Disk', 'value': erase ? 'Samsung SSD 990, The whole disk' : 'Samsung SSD 990, 300 GB beside Windows', 'screen': 1},
          {'name': 'Disk lock', 'value': choice['encrypt'] == true ? 'On, with a recovery key' : 'Off', 'screen': 2},
          {'name': 'Account', 'value': '${choice['account']['full_name']} (${choice['account']['username']})', 'screen': 2},
          {'name': 'Computer', 'value': choice['hostname'], 'screen': 2},
          {'name': 'Language', 'value': 'English (India)', 'screen': 0},
          if (offered.isNotEmpty)
            {'name': 'Programs', 'value': choice['groups'] == null ? 'None to download' : '${(choice['groups'] as List).join(', ')}, downloaded while setting up', 'screen': 3},
        ],
        'done': ['It was checked and will start on its own', 'You choose Forge OS or Windows each time you start up', 'Your keyboard, language and Wi-Fi came along'],
      },
    };
  }

  @override
  Stream<Json> install(Json plan, String password) {
    installs.add((plan, password));
    events = StreamController<Json>();
    return events.stream;
  }

  Json computer = const {
    'proposed': 't2',
    'items': [
      {'id': 't1', 'name': 'Light', 'description': 'For older computers.'},
      {'id': 't2', 'name': 'Standard (proposed)', 'description': 'Frosted glass and all apps.'},
    ],
  };

  @override
  Future<Json> tiers() async => computer;

  /// What setup offers to download; none unless a test says so.
  List<Json> offered = const [];

  @override
  Future<List<Json>> groups() async => offered;

  @override
  Future<Machine> machine() async => const Machine(network: 'Wi-Fi: Home 5G', power: 'Plugged in, 82%', graphics: 'NVIDIA driver included');
  @override
  Future<List<(String, String)>> timezones() async => [('Asia/Kolkata', 'India'), ('Europe/London', 'Britain (UK)'), ('America/New_York', 'United States')];
  @override
  Future<String> localTime(String zone) async => '07:31';
  @override
  Future<void> setKeyboard(String layout, String variant) async => keyboards.add('$layout:$variant');
  @override
  Future<void> openPartitionEditor() async {}

  int wifiOpened = 0;

  @override
  Future<void> openWifi() async => wifiOpened++;
  @override
  Future<String> readLog(String path) async => '\$ rsync -aHAX\n  exit 23: pretend\n== stopped';
  @override
  Future<void> restart() async => restarts++;
}
