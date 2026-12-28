// Flutter's keys as LibreOffice's (com.sun.star.awt.Key).
import 'package:flutter/services.dart';

const shiftMask = 0x1000, ctrlMask = 0x2000, altMask = 0x4000;

final _named = <LogicalKeyboardKey, int>{
  LogicalKeyboardKey.arrowDown: 1024,
  LogicalKeyboardKey.arrowUp: 1025,
  LogicalKeyboardKey.arrowLeft: 1026,
  LogicalKeyboardKey.arrowRight: 1027,
  LogicalKeyboardKey.home: 1028,
  LogicalKeyboardKey.end: 1029,
  LogicalKeyboardKey.pageUp: 1030,
  LogicalKeyboardKey.pageDown: 1031,
  LogicalKeyboardKey.enter: 1280,
  LogicalKeyboardKey.numpadEnter: 1280,
  LogicalKeyboardKey.escape: 1281,
  LogicalKeyboardKey.tab: 1282,
  LogicalKeyboardKey.backspace: 1283,
  LogicalKeyboardKey.space: 1284,
  LogicalKeyboardKey.insert: 1285,
  LogicalKeyboardKey.delete: 1286,
  LogicalKeyboardKey.f1: 768,
  LogicalKeyboardKey.f2: 769,
  LogicalKeyboardKey.f3: 770,
  LogicalKeyboardKey.f4: 771,
  LogicalKeyboardKey.f5: 772,
  LogicalKeyboardKey.f6: 773,
  LogicalKeyboardKey.f7: 774,
  LogicalKeyboardKey.f8: 775,
  LogicalKeyboardKey.f9: 776,
  LogicalKeyboardKey.f10: 777,
  LogicalKeyboardKey.f11: 778,
  LogicalKeyboardKey.f12: 779,
};

int _codeFor(int character) {
  final c = String.fromCharCode(character).toLowerCase();
  final u = c.codeUnitAt(0);
  if (u >= 0x61 && u <= 0x7a) return 512 + u - 0x61;
  if (u >= 0x30 && u <= 0x39) return 256 + u - 0x30;
  return switch (c) {
    '+' => 1287,
    '-' => 1288,
    '*' => 1289,
    '/' => 1290,
    '.' => 1291,
    ',' => 1292,
    '<' => 1293,
    '>' => 1294,
    '=' => 1295,
    _ => 0,
  };
}

/// (character, key code with modifiers) for [event]; null for a key that is
/// nothing on its own.
(int, int)? loKey(KeyEvent event, {required bool shift, required bool ctrl, required bool alt}) {
  final mods = (shift ? shiftMask : 0) | (ctrl ? ctrlMask : 0) | (alt ? altMask : 0);
  final named = _named[event.logicalKey];
  if (named != null) {
    final char = named == 1284 && !ctrl ? 32 : 0;
    return (char, named | mods);
  }
  final character = event.character;
  var char = character != null && character.isNotEmpty && character.runes.first >= 32 ? character.runes.first : 0;
  final label = event.logicalKey.keyLabel;
  var code = label.length == 1 ? _codeFor(label.codeUnitAt(0)) : 0;
  if (code == 0 && char != 0 && char < 128) code = _codeFor(char);
  if (ctrl) {
    // A shortcut, not a letter.
    char = 0;
    if (code == 0) return null;
  }
  if (char == 0 && code == 0) return null;
  return (char, code | mods);
}
