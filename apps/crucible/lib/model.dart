// What the screens show and what the person has chosen so far. Nothing here
// changes a disk; only `start` does, through the backend, after the last check.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'names.dart';

enum Screen { start, welcome, disk, partitions, you, programs, check, install, done, failed }

const gb = 1000000000;

/// Disk sizes as they are sold: decimal.
String sizeText(num bytes) {
  final g = bytes / 1e9;
  if (g >= 995) {
    final t = g / 1000;
    return '${(t - t.round()).abs() < 0.05 ? t.round() : t.toStringAsFixed(1)} TB';
  }
  return g >= 1 ? '${g.round()} GB' : '${(bytes / 1e6).round()} MB';
}

/// The same rules crucible-run holds (core/src/choice.rs, secrets.rs): here so
/// that they are said while typing.
/// Signs a disk password must not hold, by keyboard, and how they are named.
/// The same list as AWKWARD_AT_UNLOCK in core/src/choice.rs, where the reason
/// is told.
const awkwardAtUnlock = {'de/': ('~', '~'), 'fr/': ('`~^', '` ~ or ^'), 'it/': ('`~{}', '` ~ { or }'), 'se/': ('^~', '^ or ~')};

String? passwordProblem(String password, String again, {required bool encrypt, String layout = 'us', String variant = ''}) {
  if (password.runes.length < 8) return 'Use at least 8 characters.';
  if (encrypt && password.codeUnits.any((c) => c < 0x20 || c > 0x7e)) {
    return 'To lock the disk, use letters, digits and signs found on an English keyboard.';
  }
  final awkward = awkwardAtUnlock['$layout/$variant'];
  if (encrypt && awkward != null && password.split('').any(awkward.$1.contains)) {
    return 'With this keyboard the unlock screen may not type ${awkward.$2} the same way. Leave it out of a disk password.';
  }
  return password != again ? 'The two passwords are different.' : null;
}

String? accountProblem(String name, String user, String host, {List<Object?> taken = const []}) {
  if (name.trim().isEmpty || name.contains(RegExp(r'[:,]'))) return 'Enter your name, without : or ,';
  if (!RegExp(r'^[a-z_][a-z0-9_-]{0,31}$').hasMatch(user)) return 'A username starts with a small letter and holds small letters, digits, - and _.';
  if (const ['root', 'liveuser', 'nobody', 'sddm', 'http', 'mail', 'git'].contains(user) || taken.contains(user)) return 'That username is used by the system. Choose another.';
  if (!RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$').hasMatch(host) || host.toLowerCase() == 'localhost') {
    return 'A computer name holds letters, digits and dashes.';
  }
  return null;
}

String usernameFrom(String name) {
  final first = name.trim().toLowerCase().split(RegExp(r'\s+')).first.replaceAll(RegExp(r'[^a-z0-9_-]'), '');
  return first.isEmpty || !RegExp(r'^[a-z_]').hasMatch(first) ? '' : first.substring(0, first.length.clamp(0, 32));
}

/// Likely time zone and keyboard for a language, to start from.
const _defaults = {
  'en_IN.UTF-8': ('Asia/Kolkata', 'in', 'eng'),
  'en_GB.UTF-8': ('Europe/London', 'gb', ''),
  'en_US.UTF-8': ('America/New_York', 'us', ''),
  'de_DE.UTF-8': ('Europe/Berlin', 'de', ''),
  'fr_FR.UTF-8': ('Europe/Paris', 'fr', ''),
  'hi_IN.UTF-8': ('Asia/Kolkata', 'in', 'eng'),
  'te_IN.UTF-8': ('Asia/Kolkata', 'in', 'eng'),
};

class Job {
  const Job(this.name, this.done, this.now);
  final String name;
  final bool done, now;
}

class Model extends ChangeNotifier {
  Model(this.backend);

  final Backend backend;

  Screen screen = Screen.start;
  bool largeText = false;
  String? wifiProblem;
  Json? info;
  String? problem;
  Machine machine = const Machine();
  List<(String, String)> zones = const [];
  String zoneTime = '';

  String language = 'en_US.UTF-8';
  String timezone = 'America/New_York';
  String layout = 'us', variant = '';
  bool _zoneChosen = false, _keyboardChosen = false;

  int disk = 0;
  /// '' until a disk is known. A disk with Windows starts on "beside":
  /// erasing is never what is already picked there.
  String mode = '';
  int forgeGb = 300;
  List<dynamic> ntfs = const [];
  bool inspecting = false;
  String? inspectProblem;

  String? ownRoot, ownEsp, ownBoot, ownHome;
  bool formatHome = false;

  String name = '', username = '', password = '', again = '', hostname = 'forge-laptop';
  bool _userTyped = false;
  bool encrypt = true;

  Json? summary, plan;

  /// "This computer": forge-tier's choices and the one taken.
  Json tiers = const {};
  String tier = '';

  /// The program groups on offer and the ids ticked.
  List<Json> offered = const [];
  final Set<String> picked = {};
  bool planning = false, confirmed = false, keptKey = false;

  int percent = 0, group = 0;
  String? recoveryKey;
  /// What went wrong after the new system had passed its check.
  String? doneNote;
  String failure = '', diskState = '', logPath = '';
  String? log;
  DateTime? _began;
  DateTime Function() clock = DateTime.now;
  StreamSubscription<Json>? _events;
  Timer? _poll;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _events?.cancel();
    super.dispose();
  }

  Future<void> load({bool poll = true}) async {
    await refreshMachine();
    zones = await backend.timezones();
    await _probe();
    await _zoneClock();
    tiers = await backend.tiers();
    tier = tiers['proposed'] as String? ?? '';
    offered = await backend.groups();
    picked.retainAll([for (final g in offered) g['id']]);
    notifyListeners();
    if (poll) _poll = Timer.periodic(const Duration(seconds: 10), (_) => refreshMachine());
  }

  Future<void> refreshMachine() async {
    final m = await backend.machine();
    if (m != machine) {
      machine = m;
      notifyListeners();
    }
  }

  Future<void> _probe() async {
    final before = chosen == null ? null : _sameDisk(chosen!);
    try {
      info = await backend.probe();
      problem = null;
    } on BackendError catch (e) {
      problem = e.message;
    }
    // The same disk, not the same place in the list.
    if (before != null || disk >= disks.length) {
      final at = disks.indexWhere((d) => _sameDisk(d) == before);
      if (at < 0) {
        mode = '';
        // What happens to another disk is never decided for the user.
        if (const [Screen.partitions, Screen.you, Screen.programs, Screen.check].contains(screen)) {
          screen = Screen.disk;
          plan = summary = null;
          confirmed = false;
        }
      }
      disk = at < 0 ? 0 : at;
    }
    _fitMode();
    notifyListeners();
  }

  /// The disk itself. Its table's hash is left out: the partition editor
  /// changes that, and "Set it up myself" must not turn into erasing the disk.
  static String _sameDisk(Json d) => jsonEncode({...d['id'] as Map}..remove('table_hash'));

  // --- the disks

  List<Json> get disks => [
        for (final d in (info?['disks'] as List? ?? const []))
          if ((d as Json)['excluded'] == null) d,
      ];

  /// Disks that are there but not offered, apart from the stick itself.
  List<Json> get refused => [
        for (final d in (info?['disks'] as List? ?? const []))
          if (const ['mounted', 'in_use', 'read_only', 'maybe_boot_medium', 'too_small'].contains((d as Json)['excluded'])) d,
      ];

  Json? get chosen => disks.isEmpty ? null : disks[disk];

  List<Json> get parts => [for (final p in (chosen?['parts'] as List? ?? const [])) p as Json];

  bool _looksWindows(Json d) => (d['parts'] as List).any((p) => const ['ntfs', 'BitLocker'].contains((p as Json)['fstype']));

  /// The inspection of this disk's Windows partition, if it has one.
  Json? get windows {
    Json? best;
    var size = -1;
    for (final p in parts) {
      for (final n in ntfs) {
        if ((n as Json)['part'] == p['path'] && n['windows'] == true && (p['size'] as int) > size) {
          best = n;
          size = p['size'] as int;
        }
      }
    }
    return best;
  }

  Json? get windowsPart => parts.where((p) => p['path'] == windows?['part']).firstOrNull;

  bool get hasWindows => windows != null || (chosen != null && ntfs.isEmpty && _looksWindows(chosen!));

  String describe(Json d) {
    final where = d['usb'] == true || d['removable'] == true ? 'USB drive' : 'Inside this computer';
    if (d['empty'] == true) return '$where, empty';
    final paths = [for (final p in d['parts'] as List) (p as Json)['path']];
    if (ntfs.any((n) => paths.contains((n as Json)['part']) && n['windows'] == true)) return '$where, has Windows';
    if (_looksWindows(d)) return '$where, has Windows or its files';
    return '$where, has files';
  }

  /// Why Forge OS can't go beside Windows here, in words; null when it can.
  String? get besideBlocked {
    final d = chosen;
    if (d == null) return null;
    if (info?['firmware'] == 'bios') return 'Beside Windows needs a computer that starts with UEFI. This one was started the old (BIOS) way.';
    if (d['table'] != 'gpt') return 'This disk has an old-style partition table, so Forge OS can’t be put beside Windows on it.';
    if (inspecting) return 'Looking at Windows…';
    if (inspectProblem != null) return inspectProblem;
    final shrink = windows?['shrink'] as Json?;
    if (shrink == null) return 'No Windows was found that could be made smaller.';
    if (shrink['state'] == 'possible') return splitMax < splitMin ? 'Windows doesn’t have 60 GB of free space to give.' : null;
    return switch (shrink['state']) {
      'bitlocker' => 'BitLocker is on. In Windows, turn it off and wait until decrypting has finished.',
      'hibernated' => 'Windows is hibernated. Start it, then hold Shift while choosing Shut down.',
      'dirty' => 'Windows didn’t close its disk properly. Turn fast startup off in Windows, then shut down.',
      'no_room' => 'Windows doesn’t have 60 GB of free space to give. Delete or move files in Windows first.',
      _ => 'The test of shrinking Windows failed. In Windows, run “chkdsk /f”, then shut down completely.',
    };
  }

  int get splitMin => ((info?['min_beside'] as int? ?? 60 * gb) / gb).ceil();

  int get splitMax {
    final keep = (windows?['shrink'] as Json?)?['keep'] as int?;
    final size = windowsPart?['size'] as int?;
    if (keep == null || size == null) return 0;
    // Whole tens of gigabytes, inside what Windows can give.
    return (size - keep - 2 * 1048576) ~/ (10 * gb) * 10;
  }

  void _fitMode() {
    final d = chosen;
    if (d == null) return;
    final windowsThere = _looksWindows(d);
    if (mode.isEmpty || (mode == 'beside' && !windowsThere)) mode = windowsThere ? 'beside' : 'erase';
    if (splitMax >= splitMin) forgeGb = forgeGb.clamp(splitMin, splitMax);
  }

  void pickDisk(int i) {
    disk = i;
    ownRoot = ownEsp = ownBoot = ownHome = null;
    mode = _looksWindows(disks[i]) ? 'beside' : 'erase';
    _fitMode();
    _changed();
  }

  void pickMode(String m) {
    mode = m;
    _fitMode();
    _changed();
  }

  void setSplit(int v) {
    forgeGb = v;
    _changed();
  }

  void setConfirmed(bool v) {
    confirmed = v;
    notifyListeners();
  }

  void setKeptKey(bool v) {
    keptKey = v;
    notifyListeners();
  }

  /// Any change means the plan and the tick are stale.
  void _changed() {
    plan = summary = null;
    confirmed = false;
    problem = null;
    notifyListeners();
  }

  void edit(VoidCallback change) {
    change();
    _changed();
  }

  Future<void> lookAtWindows() async {
    if (inspecting || !disks.any(_looksWindows)) return;
    inspecting = true;
    inspectProblem = null;
    notifyListeners();
    try {
      ntfs = await backend.inspect();
    } on BackendError catch (e) {
      inspectProblem = e.message;
    }
    inspecting = false;
    _fitMode();
    notifyListeners();
  }

  Future<void> rescan() async {
    ntfs = const [];
    ownRoot = ownEsp = ownBoot = ownHome = null;
    _changed();
    await _probe();
    await lookAtWindows();
  }

  // --- the first screen

  void toggleLargeText() {
    largeText = !largeText;
    notifyListeners();
  }

  Future<void> openWifi() async {
    try {
      await backend.openWifi();
      wifiProblem = null;
    } on BackendError catch (e) {
      wifiProblem = e.message;
    }
    notifyListeners();
  }

  // --- language, clock, keyboard

  Future<void> setLanguage(String l) async {
    language = l;
    final d = _defaults[l];
    if (d != null) {
      if (!_zoneChosen) timezone = d.$1;
      if (!_keyboardChosen) {
        layout = d.$2;
        variant = d.$3;
        await backend.setKeyboard(layout, variant);
      }
    }
    _changed();
    await _zoneClock();
  }

  Future<void> setZone(String z) async {
    timezone = z;
    _zoneChosen = true;
    _changed();
    await _zoneClock();
  }

  Future<void> _zoneClock() async {
    zoneTime = await backend.localTime(timezone);
    notifyListeners();
  }

  Future<void> setKeyboard(String l, String v) async {
    layout = l;
    variant = v;
    _keyboardChosen = true;
    _changed();
    await backend.setKeyboard(l, v);
  }

  void setName(String v) {
    name = v;
    if (!_userTyped) username = usernameFrom(v);
    _changed();
  }

  void setUsername(String v) {
    username = v;
    _userTyped = v.isNotEmpty;
    _changed();
  }

  void pickGroup(String id, bool on) => edit(() => on ? picked.add(id) : picked.remove(id));

  // --- moving through

  /// Which of the marks the screen is. Programs has one only when there is
  /// something to offer.
  int get step {
    final more = offered.isEmpty ? 0 : 1;
    return switch (screen) {
      Screen.start || Screen.welcome => 0,
      Screen.disk || Screen.partitions => 1,
      Screen.you => 2,
      Screen.programs => 3,
      Screen.check => 3 + more,
      Screen.install || Screen.failed => 4 + more,
      Screen.done => 5 + more,
    };
  }

  String? get youProblem => passwordProblem(password, again, encrypt: encrypt, layout: layout, variant: variant) ?? accountProblem(name, username, hostname, taken: info?['taken'] as List? ?? const []);

  String? get partitionsProblem {
    final uefi = info?['firmware'] != 'bios';
    if (ownRoot == null) return 'Choose the partition for $osName.';
    if (uefi && ownEsp == null) return 'Choose the EFI partition.';
    return null;
  }

  /// What Calamares asked for: 2 GB, less what the firmware keeps.
  /// Why setup can't go on with Secure Boot on; null when it is off.
  String? get secureBoot => info?['secure_boot'] as String?;

  bool get enoughMemory => (info?['memory'] as int? ?? 0) >= 1800 * (1 << 20);

  bool get canNext => switch (screen) {
        Screen.start => true,
        Screen.welcome => disks.isNotEmpty && enoughMemory && secureBoot == null,
        Screen.disk => chosen != null && (mode != 'beside' || besideBlocked == null),
        Screen.partitions => partitionsProblem == null,
        Screen.you => youProblem == null,
        Screen.programs => true,
        Screen.check => confirmed && plan != null && !planning,
        Screen.done || Screen.failed => recoveryKey == null || keptKey,
        Screen.install => false,
      };

  bool get canBack => const [Screen.welcome, Screen.disk, Screen.partitions, Screen.you, Screen.programs, Screen.check].contains(screen);

  Future<void> next() async {
    if (!canNext) return;
    switch (screen) {
      case Screen.start:
        await go(Screen.welcome);
      case Screen.welcome:
        await go(Screen.disk);
      case Screen.disk:
        await go(mode == 'own' ? Screen.partitions : Screen.you);
      case Screen.partitions:
        await go(Screen.you);
      case Screen.you:
        await go(offered.isEmpty ? Screen.check : Screen.programs);
      case Screen.programs:
        await go(Screen.check);
      case Screen.check:
        start();
      case Screen.done || Screen.failed:
        await backend.restart();
      case Screen.install:
        break;
    }
  }

  Future<void> back() async {
    final to = switch (screen) {
      Screen.welcome => Screen.start,
      Screen.disk => Screen.welcome,
      Screen.partitions => Screen.disk,
      Screen.you => mode == 'own' ? Screen.partitions : Screen.disk,
      Screen.programs => Screen.you,
      Screen.check => offered.isEmpty ? Screen.you : Screen.programs,
      _ => null,
    };
    if (to != null) await go(to);
  }

  Future<void> go(Screen to) async {
    // The install can't be walked away from.
    if (screen == Screen.install || screen == Screen.done) return;
    screen = to;
    // The last check always makes its plan afresh.
    plan = summary = null;
    confirmed = false;
    problem = null;
    notifyListeners();
    if (to == Screen.disk) await lookAtWindows();
    if (to == Screen.check) await makePlan();
  }

  Json get choice => {
        'disk': chosen!['id'],
        'mode': switch (mode) {
          'beside' => {'kind': 'beside', 'forge_bytes': forgeGb * gb},
          'own' => {
              'kind': 'own',
              'root': ownRoot,
              'esp': info?['firmware'] == 'bios' ? null : ownEsp,
              'boot': ownBoot,
              'home': ownHome == null ? null : {'part': ownHome, 'format': formatHome},
            },
          _ => {'kind': 'erase'},
        },
        'encrypt': encrypt,
        'account': {'full_name': name.trim(), 'username': username},
        'hostname': hostname,
        'locale': language,
        'timezone': timezone,
        'keyboard': {'layout': layout, 'variant': variant},
        // forge-tier's page calls them t1, t2l ...; what applies them, 1, 2l.
        if (tier.isNotEmpty) 'tier': tier.replaceFirst('t', ''),
        // In the list's order.
        if (picked.isNotEmpty) 'groups': [for (final g in offered) if (picked.contains(g['id'])) g['id']],
      };

  Future<void> makePlan() async {
    planning = true;
    plan = summary = null;
    problem = null;
    notifyListeners();
    try {
      final r = await backend.plan(choice, ntfs);
      summary = r['summary'] as Json;
      plan = r['plan'] as Json;
    } on BackendError catch (e) {
      problem = e.message;
    }
    planning = false;
    notifyListeners();
  }

  // --- installing

  void start() {
    final p = plan;
    if (screen != Screen.check || !confirmed || p == null) return;
    screen = Screen.install;
    percent = group = 0;
    recoveryKey = doneNote = null;
    keptKey = false;
    _began = clock();
    notifyListeners();
    _events = backend.install(p, password).listen(_event);
  }

  void _event(Json e) {
    switch (e['type']) {
      case 'step':
        group = e['group'] as int;
        doing = e['label'] as String? ?? '';
      case 'progress':
        percent = e['percent'] as int;
      // Told as soon as it works, so that it is shown however setup ends.
      case 'key':
        recoveryKey = e['recovery_key'] as String?;
      case 'done':
        recoveryKey = e['recovery_key'] as String? ?? recoveryKey;
        doneNote = e['note'] as String?;
        percent = 100;
        screen = Screen.done;
        password = again = '';
      case 'failed':
        failure = e['message'] as String? ?? '';
        diskState = e['disk_state'] as String? ?? '';
        logPath = e['log'] as String? ?? '';
        screen = Screen.failed;
    }
    notifyListeners();
  }

  Future<void> showLog() async {
    log = log == null ? await backend.readLog(logPath) : null;
    notifyListeners();
  }

  /// From a failure, back to the beginning with what was typed kept.
  Future<void> startOver() async {
    // A key that was never written down is not thrown away.
    if (!canNext) return;
    recoveryKey = null;
    keptKey = false;
    screen = Screen.welcome;
    log = null;
    await rescan();
  }

  /// A guess from the pace so far; nothing until there is a pace.
  String get timeLeft {
    final began = _began;
    if (percent >= 100) return 'Done';
    if (began == null || percent < 12) return 'This takes a while';
    // A download's length can't be told from the pace of the copy.
    if (doing.startsWith('Downloading ') || doing.startsWith('Installing ')) return 'Downloads can take a while';
    final spent = clock().difference(began).inSeconds;
    final minutes = (spent * (100 - percent) / percent / 60).ceil().clamp(1, 120);
    return 'About $minutes ${minutes == 1 ? 'minute' : 'minutes'} left';
  }

  /// The step in setup's own words: the graphics card's takes minutes and is
  /// part of a longer one.
  String doing = '';
  static const _jobs = ['Preparing the disk', 'Copying $osName', 'Setting up your account', 'Making it start on its own', 'Checking that it will start'];

  List<Job> get jobs => [
        for (var i = 0; i < _jobs.length; i++) Job(i == group && percent < 100 && doing.isNotEmpty ? doing : _jobs[i], i < group || percent >= 100, i == group && percent < 100),
      ];
}
