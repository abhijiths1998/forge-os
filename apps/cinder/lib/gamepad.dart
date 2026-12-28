// A gamepad as the Arcade's remote: d-pad or left stick to move, A (or Start)
// to play, B to go back or quit, right stick to scroll the details. Flutter on
// Linux has no gamepad input, so this reads the kernel's joystick devices
// (/dev/input/js*) directly. Reading does not take the pad from a game: every
// reader gets every event.
//
// Button and axis numbers differ between drivers, so each pad's layout is
// worked out from the capability bits in /sys. Pads are looked for again every
// two seconds, so one plugged in later works.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

enum PadAction { left, right, up, down, select, back, scrollUp, scrollDown }

/// What is printed on the pad's buttons.
enum PadKind { xbox, playstation, nintendo }

/// What is plugged in now.
class PadInfo {
  const PadInfo(this.kind);
  final PadKind kind;
  String get selectLabel => switch (kind) {
        PadKind.playstation => 'Cross',
        PadKind.nintendo => 'B',
        PadKind.xbox => 'A',
      };
  String get backLabel => switch (kind) {
        PadKind.playstation => 'Circle',
        PadKind.nintendo => 'A',
        PadKind.xbox => 'B',
      };
}

PadKind padKind(String vendor) => switch (vendor.trim().toLowerCase()) {
      '054c' => PadKind.playstation,
      '057e' => PadKind.nintendo,
      _ => PadKind.xbox,
    };

// Linux input codes (input-event-codes.h).
const _absX = 0, _absY = 1, _absZ = 2, _absRy = 4, _absRz = 5, _absHatX = 16, _absHatY = 17;
const _btnSouth = 0x130, _btnEast = 0x131, _btnStart = 0x13b;
const _btnTrigger = 0x120, _btnThumb = 0x121, _btnBase4 = 0x129;
const _btnDpadUp = 0x220;

/// The bits set in a /sys capabilities line: hex words, the highest first.
List<int> capabilityBits(String line) {
  final words = line.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList().reversed.toList();
  return [
    for (var w = 0; w < words.length; w++)
      for (var b = 0; b < 64; b++)
        if ((BigInt.parse(words[w], radix: 16) >> b) & BigInt.one == BigInt.one) w * 64 + b,
  ];
}

/// Which js button and axis numbers mean what on one pad.
class PadLayout {
  const PadLayout({
    this.select = const {0},
    this.back = const {1},
    this.dpad = const {},
    this.horizontal = const {0, 6},
    this.vertical = const {1, 7},
    this.scroll = const {4},
  });

  /// joydev numbers the axes in code order, and the buttons from BTN_JOYSTICK
  /// up first, then the ones below it.
  factory PadLayout.fromCapabilities(String abs, String key) {
    final axes = capabilityBits(abs);
    final codes = capabilityBits(key);
    final buttons = [
      ...codes.where((c) => c >= _btnTrigger),
      ...codes.where((c) => c >= 0x100 && c < _btnTrigger),
    ];
    Set<int> ax(List<int> wanted) => {
          for (final c in wanted)
            if (axes.contains(c)) axes.indexOf(c),
        };
    Set<int> bt(List<int> wanted) => {
          for (final c in wanted)
            if (buttons.contains(c)) buttons.indexOf(c),
        };
    final gamepad = codes.contains(_btnSouth);
    return PadLayout(
      // A plain joystick has no "south": its first two buttons, and button 10.
      select: gamepad ? bt([_btnSouth, _btnStart]) : bt([_btnTrigger, _btnBase4]),
      back: gamepad ? bt([_btnEast]) : bt([_btnThumb]),
      dpad: {
        for (var i = 0; i < 4; i++)
          if (buttons.contains(_btnDpadUp + i))
            buttons.indexOf(_btnDpadUp + i): const [PadAction.up, PadAction.down, PadAction.left, PadAction.right][i],
      },
      horizontal: ax([_absX, _absHatX]),
      vertical: ax([_absY, _absHatY]),
      // The right stick is RY on pads that have it, else RZ (or Z).
      scroll: axes.contains(_absRy) ? ax([_absRy]) : ax(axes.contains(_absRz) ? [_absRz] : [_absZ]),
    );
  }

  final Set<int> select, back, horizontal, vertical, scroll;
  final Map<int, PadAction> dpad;
}

/// One js_event is 8 bytes: time u32, value s16, type u8, number u8.
/// Type 1 is a button, 2 an axis; 0x80 marks the initial state, which is
/// not a press. Returns null for anything that is not an action.
PadAction? parsePadEvent(List<int> bytes, [PadLayout layout = const PadLayout()]) {
  if (bytes.length < 8) return null;
  final d = ByteData.sublistView(Uint8List.fromList(bytes.sublist(0, 8)));
  final value = d.getInt16(4, Endian.little);
  final type = d.getUint8(6);
  final number = d.getUint8(7);
  if (type & 0x80 != 0) return null;
  if (type == 1 && value == 1) {
    if (layout.select.contains(number)) return PadAction.select;
    if (layout.back.contains(number)) return PadAction.back;
    return layout.dpad[number];
  }
  // Well past half way: a resting or worn stick does nothing.
  if (type == 2 && value.abs() > 16000) {
    if (layout.horizontal.contains(number)) return value < 0 ? PadAction.left : PadAction.right;
    if (layout.vertical.contains(number)) return value < 0 ? PadAction.up : PadAction.down;
    if (layout.scroll.contains(number)) return value < 0 ? PadAction.scrollUp : PadAction.scrollDown;
  }
  return null;
}

/// Turns a stick's flood of values into one action per push.
class PadReader {
  PadReader(this.layout);
  final PadLayout layout;
  final _held = <int>{};

  PadAction? read(List<int> event) {
    if (event.length < 8) return null;
    final a = parsePadEvent(event, layout);
    if (event[6] & 0x7f != 2) return a;
    final axis = event[7];
    if (a == null) {
      _held.remove(axis);
      return null;
    }
    return _held.add(axis) ? a : null;
  }
}

String _sys(String js, String file) {
  try {
    return File('/sys/class/input/$js/device/$file').readAsStringSync();
  } on FileSystemException {
    return '';
  }
}

/// Actions from every connected pad, and in [info] what is plugged in (null
/// for nothing). Quietly empty when there is none.
Stream<PadAction> padActions({void Function(PadInfo?)? info}) {
  late final StreamController<PadAction> controller;
  final subs = <String, StreamSubscription<List<int>>>{};
  final kinds = <String, PadKind>{};
  Timer? timer;

  void changed() => info?.call(kinds.isEmpty ? null : PadInfo(kinds.values.last));

  void gone(String path) {
    subs.remove(path)?.cancel();
    if (kinds.remove(path) != null) changed();
  }

  void scan() {
    final List<String> found;
    try {
      found = [
        for (final f in Directory('/dev/input').listSync())
          if (RegExp(r'/js\d+$').hasMatch(f.path)) f.path,
      ];
    } on FileSystemException {
      return; // No /dev/input to read.
    }
    for (final path in subs.keys.toList()) {
      if (!found.contains(path)) gone(path);
    }
    for (final path in found) {
      if (subs.containsKey(path)) continue;
      final js = path.split('/').last;
      final abs = _sys(js, 'capabilities/abs'), key = _sys(js, 'capabilities/key');
      final reader = PadReader(
          abs.isEmpty || key.isEmpty ? const PadLayout() : PadLayout.fromCapabilities(abs, key));
      // A js device delivers whole 8-byte events.
      subs[path] = File(path).openRead().listen((chunk) {
        for (var i = 0; i + 8 <= chunk.length; i += 8) {
          final a = reader.read(chunk.sublist(i, i + 8));
          if (a != null) controller.add(a);
        }
      }, onError: (_) => gone(path), onDone: () => gone(path), cancelOnError: true);
      kinds[path] = padKind(_sys(js, 'id/vendor'));
      changed();
    }
  }

  controller = StreamController<PadAction>(
    onListen: () {
      scan();
      timer = Timer.periodic(const Duration(seconds: 2), (_) => scan());
    },
    onCancel: () {
      timer?.cancel();
      for (final s in subs.values) {
        s.cancel();
      }
      subs.clear();
    },
  );
  return controller.stream;
}
