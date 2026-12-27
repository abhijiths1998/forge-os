// The clipboard history, which cliphist records and keeps. Entries are only
// ever named to it on stdin, never on a command line.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// How much of each entry `cliphist list` is asked to show (and search sees).
const previewWidth = 1000;

/// Entries bigger than this are not read into memory.
const maxEntryBytes = 24 * 1024 * 1024;

enum ClipKind { text, image, binary }

class ClipEntry {
  ClipEntry(this.id, this.preview, this.kind, {this.format = '', this.size = '', this.dimensions = ''})
      : lower = preview.toLowerCase();

  final int id;
  final String preview;
  final String lower;
  final ClipKind kind;

  /// For images: "png", "12 KiB", "640×480".
  final String format;
  final String size;
  final String dimensions;

  String get mime => mimeFor(kind, format);
}

String mimeFor(ClipKind kind, String format) => switch (kind) {
      ClipKind.text => 'text/plain;charset=utf-8',
      ClipKind.image => 'image/${format == 'jpg' ? 'jpeg' : format}',
      ClipKind.binary => 'application/octet-stream',
    };

final _image = RegExp(r'^\[\[ binary data (\d+ \S+) (png|jpe?g|gif|bmp|webp|tiff) (\d+)x(\d+) \]\]$');
final _binary = RegExp(r'^\[\[ binary data .*\]\]$');

/// `cliphist list`: one `id<TAB>preview` line each, newest first. Lines that
/// aren't that are skipped; bytes that aren't UTF-8 become U+FFFD (what is
/// copied back comes from `cliphist decode`, byte for byte).
List<ClipEntry> parseList(List<int> bytes) {
  final out = <ClipEntry>[];
  for (final line in const Utf8Decoder(allowMalformed: true).convert(bytes).split('\n')) {
    final tab = line.indexOf('\t');
    if (tab < 1) continue;
    final id = int.tryParse(line.substring(0, tab));
    if (id == null) continue;
    final preview = line.substring(tab + 1);
    final image = _image.firstMatch(preview);
    if (image != null) {
      out.add(ClipEntry(id, preview, ClipKind.image,
          size: image[1]!, format: image[2]!, dimensions: '${image[3]}×${image[4]}'));
    } else {
      out.add(ClipEntry(id, preview, _binary.hasMatch(preview) ? ClipKind.binary : ClipKind.text));
    }
  }
  return out;
}

/// What a piece of text looks like; only the preview cares.
enum TextLook { plain, link, colour, code }

final _link = RegExp(r'^(https?|ftp|file)://\S+$|^www\.\S+\.\S+$');
final _hex = RegExp(r'^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');
final _rgb = RegExp(r'^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*(,\s*[\d.]+\s*)?\)$');
final _code = RegExp(r'[{};]\s*$|=>|\)\s*\{|^\s*(def|fn|func|class|import|const|let|var|pub|#include|SELECT|sudo|\$) ');

TextLook lookOf(String text) {
  final t = text.trim();
  if (_link.hasMatch(t)) return TextLook.link;
  if (colourOf(t) != null) return TextLook.colour;
  if (_code.hasMatch(t)) return TextLook.code;
  return TextLook.plain;
}

/// The ARGB value of "#rgb", "#rrggbb", "#rrggbbaa" or "rgb(…)".
int? colourOf(String text) {
  final t = text.trim();
  final hex = _hex.firstMatch(t);
  if (hex != null) {
    var h = hex[1]!;
    if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
    final v = int.parse(h.substring(0, 6), radix: 16);
    final a = h.length == 8 ? int.parse(h.substring(6), radix: 16) : 0xFF;
    return (a << 24) | v;
  }
  final rgb = _rgb.firstMatch(t);
  if (rgb == null) return null;
  final c = [for (var i = 1; i <= 3; i++) int.parse(rgb[i]!)];
  if (c.any((v) => v > 255)) return null;
  return 0xFF000000 | (c[0] << 16) | (c[1] << 8) | c[2];
}

/// Runs [exe] with [input] on stdin; its stdout, or null if it failed, took
/// too long or gave more than [limit] bytes. Throws [ProcessException] when
/// it isn't installed.
Future<Uint8List?> pipe(String exe, List<String> args,
    {List<int>? input, int limit = maxEntryBytes, Duration timeout = const Duration(seconds: 5)}) async {
  final p = await Process.start(exe, args);
  final out = BytesBuilder(copy: false);
  var tooBig = false;
  final stdoutDone = p.stdout.listen((chunk) {
    if (tooBig) return;
    out.add(chunk);
    if (out.length > limit) {
      tooBig = true;
      p.kill(ProcessSignal.sigkill);
    }
  }).asFuture<void>();
  final stderrDone = p.stderr.drain<void>();
  p.stdin.done.ignore(); // a program that exits early closes the pipe
  if (input != null) p.stdin.add(input);
  p.stdin.close().ignore();
  try {
    final code = await p.exitCode.timeout(timeout);
    await Future.wait([stdoutDone, stderrDone]).timeout(timeout);
    return code == 0 && !tooBig ? out.takeBytes() : null;
  } on TimeoutException {
    p.kill(ProcessSignal.sigkill);
    return null;
  }
}

enum HistoryState { ok, missing, failed }

class Cliphist {
  Cliphist([this.exe = 'cliphist']);

  final String exe;

  List<int> _line(int id) => utf8.encode('$id\t\n');

  Future<(HistoryState, List<ClipEntry>)> list() async {
    try {
      final out = await pipe(exe, ['-preview-width', '$previewWidth', 'list']);
      // With nothing ever copied there is no database, and it says so by
      // failing.
      return (HistoryState.ok, out == null ? <ClipEntry>[] : parseList(out));
    } on ProcessException {
      return (HistoryState.missing, <ClipEntry>[]);
    }
  }

  Future<Uint8List?> decode(int id) async {
    try {
      return await pipe(exe, ['decode'], input: _line(id));
    } on ProcessException {
      return null;
    }
  }

  Future<bool> delete(int id) async {
    try {
      return await pipe(exe, ['delete'], input: _line(id)) != null;
    } on ProcessException {
      return false;
    }
  }

  Future<bool> wipe() async {
    try {
      return await pipe(exe, ['wipe']) != null;
    } on ProcessException {
      return false;
    }
  }
}
