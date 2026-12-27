// Notes on disk and the recording engine (forge-notes-rec; on Windows the
// compiled lib/engine.dart). Paths are in paths.dart.
//
// ~/Documents/Forge Notes/<id>/note.md          the note (plain Markdown)
//                         /recordings/<stamp>/  audio.opus | screen.mp4,
//                                               transcript.txt/.srt, summary.md
// The engine records and transcribes; this app is the only writer of note.md,
// and merges each finished recording's AI notes into its note once (.merged).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'captions.dart';
import 'local_ai.dart';
import 'multilang.dart';
import 'paths.dart';

export 'local_ai.dart' show ModelChoice, defaultNvidiaModel, detectDevice, nvidiaModels, recommendModel;
export 'paths.dart' show home, isWin, notesRoot, configFile, stateDir;
export 'captions.dart' show teamsInCall;
export 'multilang.dart' show langModels, languageName, parseLangs;

String _findEngine() {
  final env = Platform.environment['FORGE_NOTES_REC'];
  for (final c in [
    ?env,
    // Windows: the Dart engine (forge-notes-rec.exe) sits next to the app.
    p.join(p.dirname(Platform.resolvedExecutable), isWin ? 'forge-notes-rec.exe' : 'forge-notes-rec'),
    '/usr/bin/forge-notes-rec',
    p.join(home, '.local/bin/forge-notes-rec'),
  ]) {
    if (File(c).existsSync()) return c;
  }
  return 'forge-notes-rec';
}

final String engine = _findEngine();

// ---------------- notes ----------------

class Note {
  Note(this.dir, this.title, this.preview, this.modified, this.recordingCount);
  final String dir;
  final String title;
  final String preview;
  final DateTime modified;
  final int recordingCount;
  File get file => File(p.join(dir, 'note.md'));
  String get id => p.basename(dir);
}

String titleOf(String text) {
  for (final line in text.split('\n')) {
    final t = line.replaceFirst(RegExp(r'^#+\s*'), '').trim();
    if (t.isNotEmpty) return t.length > 80 ? '${t.substring(0, 80)}…' : t;
  }
  return 'Untitled';
}

String previewOf(String text) {
  final lines = text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).skip(1);
  final s = lines
      .map((l) => l.replaceAll(RegExp(r'^(#+|[-*+]|\d+\.|>|- \[[ x]\])\s*'), '').replaceAll(RegExp(r'[*_`]'), ''))
      .where((l) => l.isNotEmpty)
      .join(' ');
  return s.length > 140 ? s.substring(0, 140) : s;
}

final Map<String, (DateTime, String)> _cache = {};

String readNote(Note n) {
  final f = n.file;
  if (!f.existsSync()) return '';
  final m = f.lastModifiedSync();
  final c = _cache[f.path];
  if (c != null && c.$1 == m) return c.$2;
  final s = f.readAsStringSync();
  _cache[f.path] = (m, s);
  return s;
}

List<Note> listNotes() {
  final root = Directory(notesRoot);
  if (!root.existsSync()) return [];
  final out = <Note>[];
  for (final d in root.listSync().whereType<Directory>()) {
    if (p.basename(d.path).startsWith('.')) continue;
    final f = File(p.join(d.path, 'note.md'));
    if (!f.existsSync()) continue;
    final n0 = Note(d.path, '', '', f.lastModifiedSync(), 0);
    final text = readNote(n0);
    final recs = Directory(p.join(d.path, 'recordings'));
    final count = recs.existsSync() ? recs.listSync().whereType<Directory>().length : 0;
    // A recording in progress keeps the note at the top.
    var modified = n0.modified;
    if (recs.existsSync()) {
      for (final r in recs.listSync().whereType<Directory>()) {
        final m = r.statSync().modified;
        if (m.isAfter(modified)) modified = m;
      }
    }
    out.add(Note(d.path, titleOf(text), previewOf(text), modified, count));
  }
  out.sort((a, b) => b.modified.compareTo(a.modified));
  return out;
}

String _slug(String s) {
  final t = s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  return t.isEmpty ? 'note' : (t.length > 40 ? t.substring(0, 40) : t);
}

String _two(int n) => n.toString().padLeft(2, '0');

Note createNote({String title = 'Untitled'}) {
  final now = DateTime.now();
  final id = '${now.year}-${_two(now.month)}-${_two(now.day)}_${_two(now.hour)}${_two(now.minute)}${_two(now.second)}-${_slug(title)}';
  final dir = Directory(p.join(notesRoot, id))..createSync(recursive: true);
  final f = File(p.join(dir.path, 'note.md'))..writeAsStringSync('# $title\n\n');
  return Note(dir.path, title, '', f.lastModifiedSync(), 0);
}

Future<bool> trash(String path) async {
  try {
    final r = isWin
        // The Recycle Bin. In PowerShell's '…' strings, ' is written ''.
        ? await Process.run('powershell', [
            '-NoProfile',
            '-Command',
            "Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory("
                "'${path.replaceAll("'", "''")}', 'OnlyErrorDialogs', 'SendToRecycleBin')",
          ])
        : await Process.run('gio', ['trash', path]);
    return r.exitCode == 0;
  } catch (_) {
    return false;
  }
}

// ---------------- recordings ----------------

enum RecState { recording, paused, converting, preparing, transcribing, summarizing, done, failed, unknown }

RecState _parseState(String s) => switch (s.trim()) {
      'recording' => RecState.recording,
      'paused' => RecState.paused,
      'converting' => RecState.converting,
      'preparing' => RecState.preparing,
      'transcribing' => RecState.transcribing,
      'summarizing' => RecState.summarizing,
      'done' => RecState.done,
      'failed' => RecState.failed,
      _ => RecState.unknown,
    };

extension RecStateX on RecState {
  bool get busy => const {RecState.converting, RecState.preparing, RecState.transcribing, RecState.summarizing}.contains(this);
  bool get live => this == RecState.recording || this == RecState.paused;
  String get label => switch (this) {
        RecState.recording => 'Recording',
        RecState.paused => 'Paused',
        RecState.converting => 'Converting',
        RecState.preparing => 'Preparing audio',
        RecState.transcribing => 'Transcribing',
        RecState.summarizing => 'Writing AI notes',
        RecState.done => 'Ready',
        RecState.failed => 'Failed',
        RecState.unknown => 'Saved',
      };
}

class Recording {
  Recording(this.dir);
  final String dir;

  String get stamp => p.basename(dir);
  Map<String, String> get meta {
    final f = File(p.join(dir, 'meta'));
    if (!f.existsSync()) return {};
    final m = <String, String>{};
    for (final l in f.readAsLinesSync()) {
      final i = l.indexOf('=');
      if (i > 0) m[l.substring(0, i)] = l.substring(i + 1);
    }
    return m;
  }

  String get mode => meta['mode'] ?? 'audio';
  Duration? get length {
    final s = int.tryParse(meta['length'] ?? '');
    return s == null ? null : Duration(seconds: s);
  }

  DateTime? get when {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(\d{2})').firstMatch(stamp);
    if (m == null) return null;
    return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
  }

  RecState get state {
    final f = File(p.join(dir, '.status'));
    return f.existsSync() ? _parseState(f.readAsStringSync()) : RecState.unknown;
  }

  File? get media {
    for (final n in ['screen.mp4', 'screen.mkv', 'audio.opus']) {
      final f = File(p.join(dir, n));
      if (f.existsSync() && f.lengthSync() > 0) return f;
    }
    return null;
  }

  File get transcript => File(p.join(dir, 'transcript.txt'));
  File get srt => File(p.join(dir, 'transcript.srt'));
  File get summary => File(p.join(dir, 'summary.md'));
  File get mergedMark => File(p.join(dir, '.merged'));

  /// Teams live captions were read during the recording (captions.jsonl).
  bool get hasCaptions {
    final f = File(p.join(dir, 'captions.jsonl'));
    return f.existsSync() && f.lengthSync() > 0;
  }

  /// The transcript came from Teams' captions: lines are "Speaker: text".
  bool get fromTeams => meta['transcript'] == 'teams';

  /// Transcribed sentence by sentence in the languages spoken
  /// (transcript.jsonl has each one's language).
  bool get mixed => meta['transcript'] == 'mixed';

  /// Lines carry speaker names (from Teams).
  bool get hasSpeakers => fromTeams || meta['speakers'] == '1';

  /// The transcript's lines, with speaker and language where known.
  List<Segment> segments() {
    final j = File(p.join(dir, 'transcript.jsonl'));
    if (mixed && j.existsSync()) {
      return [for (final s in parseSegments(j.readAsStringSync())) Segment(s.start, s.text, s.speaker, s.lang)];
    }
    return readSrt(srt, speakers: hasSpeakers);
  }

  String? get summaryText {
    if (!summary.existsSync()) return null;
    return summary.readAsStringSync().replaceFirst(RegExp(r'^<!--.*?-->\s*\n'), '').trim();
  }

  int? get progress {
    final log = File(p.join(dir, 'whisper.log'));
    if (!log.existsSync()) return null;
    final ms = RegExp(r'progress\s*=\s*(\d+)%').allMatches(log.readAsStringSync());
    return ms.isEmpty ? null : int.parse(ms.last[1]!);
  }

  String? get errorText {
    for (final n in ['process.log', 'record.log', 'whisper.log']) {
      final f = File(p.join(dir, n));
      if (!f.existsSync()) continue;
      final lines = f.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
      if (lines.isNotEmpty) return lines.sublist(lines.length > 6 ? lines.length - 6 : 0).join('\n');
    }
    return null;
  }
}

List<Recording> recordingsOf(Note n) {
  final d = Directory(p.join(n.dir, 'recordings'));
  if (!d.existsSync()) return [];
  final list = d.listSync().whereType<Directory>().map((e) => Recording(e.path)).toList()
    ..sort((a, b) => b.stamp.compareTo(a.stamp));
  return list;
}

class Segment {
  Segment(this.start, this.text, [this.speaker, this.lang]);
  final Duration start;
  final String text;
  final String? speaker; // from Teams
  final String? lang; // mixed-language transcripts
}

/// [speakers]: lines are "Speaker: text" (a transcript from Teams' captions).
List<Segment> readSrt(File f, {bool speakers = false}) {
  if (!f.existsSync()) return [];
  final out = <Segment>[];
  final ts = RegExp(r'(\d+):(\d+):(\d+)[,.](\d+)\s*-->');
  for (final b in f.readAsStringSync().replaceAll('\r', '').split(RegExp(r'\n\s*\n'))) {
    final lines = b.trim().split('\n');
    if (lines.length < 3) continue;
    final m = ts.firstMatch(lines[1]);
    if (m == null) continue;
    final at = Duration(hours: int.parse(m[1]!), minutes: int.parse(m[2]!), seconds: int.parse(m[3]!));
    final text = lines.sublist(2).join(' ').trim();
    if (speakers) {
      final (who, said) = splitSpeaker(text);
      out.add(Segment(at, said, who));
    } else {
      out.add(Segment(at, text));
    }
  }
  return out;
}

/// Finished recordings whose AI notes aren't in the note yet. Put them in with
/// [applyTo], and only once that is saved call [markDone].
class Unmerged {
  Unmerged(this.recordings, this.sections);
  final List<Recording> recordings;
  final List<(String heading, String body)> sections;
  bool get isEmpty => recordings.isEmpty;

  /// Each recording has one section, "## From the … · <time>". Rewritten notes
  /// replace that section; new ones go at the end.
  String applyTo(String text) {
    var t = text;
    for (final (heading, body) in sections) {
      final block = '$heading\n\n$body\n';
      final at = t.startsWith('$heading\n') ? 0 : t.indexOf('\n$heading\n');
      if (at < 0) {
        t = '${t.trimRight()}\n\n$block';
        continue;
      }
      final start = at == 0 ? 0 : at + 1;
      final next = t.indexOf('\n## ', start + heading.length);
      t = t.replaceRange(start, next < 0 ? t.length : next + 1, next < 0 ? block : '$block\n');
    }
    return t;
  }
  void markDone() {
    for (final r in recordings) {
      try {
        r.mergedMark.writeAsStringSync('');
      } catch (_) {}
    }
  }
}

Unmerged unmergedOf(Note n) {
  final sections = <(String, String)>[];
  final recs = <Recording>[];
  for (final r in recordingsOf(n).reversed) {
    if (r.state != RecState.done || r.mergedMark.existsSync()) continue;
    final s = r.summaryText;
    if (s == null || s.isEmpty) continue;
    final when = r.when;
    final kind = switch (r.mode) {
      'screen' => 'screen recording',
      'captions' => 'captions recording',
      'import' => r.meta['source'] ?? 'file',
      _ => 'recording',
    };
    sections.add(('## From the $kind · ${when == null ? r.stamp : fmtWhen(when)}', s));
    recs.add(r);
  }
  return Unmerged(recs, sections);
}

// ---------------- the live recording ----------------

class Live {
  Live({required this.state, required this.dir, required this.note, required this.mode, required this.elapsed});
  final RecState state; // recording | paused
  final String dir;
  final String note;
  final String mode;
  final Duration elapsed;
}

String _st(String k) {
  final f = File(p.join(stateDir, k));
  return f.existsSync() ? f.readAsStringSync().trim() : '';
}

Live? liveRecording() {
  final s = _st('state');
  if (s != 'recording' && s != 'paused') return null;
  final alive = recorderAlive(_st('pid'));
  // A paused recording made of segments (audio on Linux, everything on
  // Windows) has no process; anything else must be alive.
  final segmented = _st('mode') == 'audio' || _st('segmented') == '1';
  if (!alive && !(s == 'paused' && segmented)) return null;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final started = int.tryParse(_st('started')) ?? now;
  final pausedTotal = int.tryParse(_st('paused_total')) ?? 0;
  final pausedAt = int.tryParse(_st('paused_at'));
  var e = now - started - pausedTotal;
  if (pausedAt != null) e -= now - pausedAt;
  return Live(
    state: s == 'paused' ? RecState.paused : RecState.recording,
    dir: _st('dir'),
    note: _st('note'),
    mode: _st('mode'),
    elapsed: Duration(seconds: e < 0 ? 0 : e),
  );
}

// ---------------- engine calls ----------------

String _clean(ProcessResult r) => '${r.stderr}${r.stdout}'.replaceFirst('error: ', '').trim();

Future<String?> _run(List<String> args) async {
  try {
    final r = await Process.run(engine, args);
    return r.exitCode == 0 ? null : _clean(r);
  } catch (e) {
    return 'forge-notes-rec is missing ($e)';
  }
}

/// [region] (x,y,w,h): a captions recording of that box instead of [screen].
Future<String?> startRecording(Note n,
        {required bool screen, required bool mic, required List<String> langs, String? region}) =>
    _run([
      'start', n.dir,
      if (region != null) ...['--region', region] else if (screen) '--screen',
      mic ? '--mic' : '--no-mic', '--langs', langs.join(','),
    ]);
Future<String?> quickRecording({String? title, bool mic = false, String? region}) =>
    _run(['quick', if (title != null) ...['--title', title], if (mic) '--mic', if (region != null) ...['--region', region]]);

/// The box around the captions for captions recordings, from settings.
String? get captionArea {
  final r = readConfig()['caption_region'];
  return r != null && RegExp(r'^-?\d+,-?\d+,\d+,\d+$').hasMatch(r) ? r : null;
}

/// Lets the user drag a box around the captions on screen (Windows,
/// tools\fn-region.ps1) and saves it. Null if cancelled.
Future<String?> pickCaptionArea() async {
  final script = p.join(p.dirname(Platform.resolvedExecutable), 'tools', 'fn-region.ps1');
  if (!File(script).existsSync()) return null;
  try {
    final r = await Process.run('powershell.exe', [
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script,
      if (captionArea != null) ...['-Current', captionArea!],
    ]);
    final area = '${r.stdout}'.trim();
    if (!RegExp(r'^-?\d+,-?\d+,\d+,\d+$').hasMatch(area)) return null;
    final c = readConfig()..['caption_region'] = area;
    writeConfig(c);
    return area;
  } catch (_) {
    return null;
  }
}
Future<String?> recoverRecording() => _run(['recover']);
Future<String?> pauseRecording() => _run(['pause']);
Future<String?> resumeRecording() => _run(['resume']);
Future<String?> stopRecording() => _run(['stop']);

Future<void> _detached(List<String> args) => Process.start(engine, args, mode: ProcessStartMode.detached);
Future<void> importFile(Note n, String file, List<String> langs) =>
    _detached(['import', n.dir, file, '--langs', langs.join(',')]);
Future<void> redoSummary(Recording r) => _detached(['summarize', r.dir]);
/// [whisper]: from the sound, even if Teams' captions were read.
Future<void> retranscribe(Recording r, {bool whisper = false}) =>
    _detached(['process', r.dir, if (whisper) '--whisper']);

class Doctor {
  Doctor(this.m);
  final Map<String, String> m;
  bool get whisper => (m['whisper'] ?? '').isNotEmpty;
  bool get model => (m['model'] ?? '').isNotEmpty;
  bool get screen => m['screen'] == 'yes';
  bool get claude => m['claude'] == 'yes';
  bool get ollama => m['ollama'] == 'yes';
  String get ai => m['ai'] ?? 'none';
  bool get engineFound => m.isNotEmpty;

  /// Ollama runs and has the model AI notes use (only checked without Claude).
  bool get localReady => m['local_ready'] != 'no';

  /// fn-captions.exe is installed (Windows): speaker names from Teams calls.
  bool get teamsCaptions => m['teams_captions'] == 'yes';

  /// fn-transcribe is installed (Windows): language detected per sentence.
  bool get mixedLangs => m['mixed_langs'] == 'yes';

  /// The fine-tuned model for [lang] is downloaded (true if it has none).
  bool hasLangModel(String lang) => !langModels.containsKey(lang) || m['lang_model_$lang'] == 'yes';
}

Future<Doctor> doctor() async {
  try {
    final r = await Process.run(engine, ['doctor']);
    final m = <String, String>{};
    for (final l in '${r.stdout}'.split('\n')) {
      final i = l.indexOf('=');
      if (i > 0) m[l.substring(0, i)] = l.substring(i + 1);
    }
    if (m.isNotEmpty && m['claude'] != 'yes') m['local_ready'] = await localModelReady() ? 'yes' : 'no';
    return Doctor(m);
  } catch (_) {
    return Doctor({});
  }
}

/// Downloads the speech models (and the fine-tuned ones for [langs] that
/// have one); yields progress text.
Stream<String> setupModels({List<String>? langs}) async* {
  final proc = await Process.start(engine, ['setup', if (langs != null) ...['--langs', langs.join(',')]]);
  proc.stderr.drain<void>();
  await for (final line in proc.stdout.transform(const SystemEncoding().decoder).expand((s) => s.split('\n'))) {
    final t = line.trim();
    if (t.isEmpty) continue;
    if (t.startsWith('progress=')) {
      yield t.substring(9);
    } else if (t.startsWith('downloading ')) {
      final special = langModels.values.where((m) => t.endsWith(m.file)).firstOrNull;
      yield special != null
          ? '${special.label} (${special.mb} MB)'
          : t.contains('silero')
              ? 'Voice detector'
              : 'Speech model (550 MB)';
    }
  }
  final code = await proc.exitCode;
  if (code != 0) throw Exception('download failed');
}

Future<void> openMedia(Recording r, {Duration? at}) async {
  final m = r.media;
  if (m == null) return;
  final secs = at?.inSeconds ?? 0;
  final vlcWin = [
    for (final v in ['ProgramFiles', 'ProgramFiles(x86)']) p.join(Platform.environment[v] ?? '', 'VideoLAN', 'VLC', 'vlc.exe'),
  ].where((f) => isWin && File(f).existsSync());
  for (final (exe, args) in [
    ('mpv', ['--start=$secs', m.path]),
    ('vlc', ['--start-time=$secs', m.path]),
    if (vlcWin.isNotEmpty) (vlcWin.first, ['--start-time=$secs', m.path]),
    if (!isWin) ('celluloid', [m.path]),
  ]) {
    final path = p.isAbsolute(exe) ? exe : which(exe);
    if (path != null) {
      await Process.start(path, args, mode: ProcessStartMode.detached);
      return;
    }
  }
  await openPath(m.path);
}

/// Opens a file with its default app, or a folder in the file manager.
Future<void> openPath(String path) =>
    Process.start(isWin ? 'explorer.exe' : 'xdg-open', [path], mode: ProcessStartMode.detached);

Future<void> openFolder(String dir) => openPath(dir);

// ---------------- settings ----------------

Map<String, String> readConfig() {
  final f = File(configFile);
  final m = <String, String>{};
  if (!f.existsSync()) return m;
  for (final l in f.readAsLinesSync()) {
    final i = l.indexOf('=');
    if (i > 0 && !l.startsWith('#')) m[l.substring(0, i).trim()] = l.substring(i + 1).trim();
  }
  return m;
}

void writeConfig(Map<String, String> m) {
  final f = File(configFile)..parent.createSync(recursive: true);
  f.writeAsStringSync('# Forge Notes settings (also read by forge-notes-rec)\n'
      '${m.entries.where((e) => e.value.isNotEmpty).map((e) => '${e.key}=${e.value}').join('\n')}\n');
}

// ---------------- level meter ----------------

/// Live loudness (0..1) of what the speakers play, so you can see the class is
/// being heard. A separate tap on the same monitor source.
class LevelMeter {
  Process? _proc;
  final _ctrl = StreamController<double>.broadcast();
  Stream<double> get levels => _ctrl.stream;

  Timer? _poll;

  Future<void> start() async {
    if (isWin) {
      // fn-capture writes the loudness into run\alive while it records.
      _poll ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
        try {
          final v = double.tryParse(File(p.join(stateDir, 'alive')).readAsStringSync().trim()) ?? 0;
          if (!_ctrl.isClosed) _ctrl.add(v.clamp(0.0, 1.0));
        } catch (_) {}
      });
      return;
    }
    if (_proc != null) return;
    try {
      _proc = await Process.start('parec',
          ['-d', '@DEFAULT_MONITOR@', '--rate=8000', '--channels=1', '--format=s16le', '--latency-msec=100']);
    } catch (_) {
      return;
    }
    _proc!.stderr.drain<void>();
    _proc!.stdout.listen((chunk) {
      final bytes = Uint8List.fromList(chunk);
      final data = ByteData.sublistView(bytes);
      var peak = 0;
      for (var i = 0; i + 1 < bytes.length; i += 2) {
        final v = data.getInt16(i, Endian.little).abs();
        if (v > peak) peak = v;
      }
      if (!_ctrl.isClosed) _ctrl.add((peak / 32768).clamp(0.0, 1.0));
    });
  }

  void stop() {
    _poll?.cancel();
    _poll = null;
    _proc?.kill();
    _proc = null;
  }
}

// ---------------- formatting ----------------

String fmtDur(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  return h > 0 ? '$h:${_two(m)}:${_two(s)}' : '${_two(m)}:${_two(s)}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String fmtWhen(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '${d.day} ${_months[d.month - 1]} ${d.year}, $h:${_two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
}

String fmtRelative(DateTime d) {
  final now = DateTime.now();
  final diff = now.difference(d);
  if (diff.inMinutes < 1) return 'Just now';
  if (diff.inHours < 1) return '${diff.inMinutes} min ago';
  final today = DateTime(now.year, now.month, now.day);
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final time = '$h:${_two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
  if (!d.isBefore(today)) return time;
  if (!d.isBefore(today.subtract(const Duration(days: 1)))) return 'Yesterday';
  if (diff.inDays < 7) return const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d.weekday - 1];
  return '${d.day} ${_months[d.month - 1]}${d.year == now.year ? '' : ' ${d.year}'}';
}

/// The languages offered under "Languages spoken". Several can be on: each
/// sentence is then transcribed in whichever of them it is in.
const languages = {
  'en': 'English',
  'ml': 'Malayalam',
  'ta': 'Tamil',
  'hi': 'Hindi',
  'te': 'Telugu',
  'kn': 'Kannada',
  'mr': 'Marathi',
  'bn': 'Bengali',
  'es': 'Spanish',
  'fr': 'French',
  'de': 'German',
  'ja': 'Japanese',
};
