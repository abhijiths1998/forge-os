// The recording/transcription engine in Dart, for Windows (forge-notes-rec.exe).
// Linux uses the bash engine (bin/forge-notes-rec); this one does the same
// commands, leaves the same files, and also runs on Linux for testing.
//
// Recording on Windows goes through fn-capture.exe (windows/capture), which
// takes the speakers' sound (WASAPI loopback, plus the microphone if asked)
// and feeds it to ffmpeg; for the screen it runs a second ffmpeg. Each
// pause/resume is a new segment; stop joins them.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'caption_ocr.dart';
import 'captions.dart';
import 'local_ai.dart';
import 'multilang.dart';
import 'paths.dart';

const modelName = 'ggml-large-v3-turbo-q5_0.bin';
const vadName = 'ggml-silero-v5.1.2.bin';
const modelUrl = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$modelName';
const vadUrl = 'https://huggingface.co/ggml-org/whisper-vad/resolve/main/$vadName';

final Map<String, String> _env = Platform.environment;

class Die implements Exception {
  Die(this.message);
  final String message;
}

Never _die(String m) => throw Die(m);

// Output also goes to the recording's process.log while processing (the
// process runs detached, without a terminal).
IOSink? _log;
String? _procDir;

/// No console: set for the detached "process" run, which has no stdout
/// (writing to it could fail on Windows).
bool quiet = false;

/// stdout/stderr that never throws (the reader may be gone).
void out(String s, {bool err = false}) {
  if (quiet) return;
  try {
    (err ? stderr : stdout).writeln(s);
  } catch (_) {}
}

void say(String s) {
  out(s);
  _log?.writeln(s);
}

// ---------------- state ----------------

String st(String k) {
  try {
    return File(p.join(stateDir, k)).readAsStringSync().trim();
  } catch (_) {
    return '';
  }
}

void put(String k, Object v) => File(p.join(stateDir, k)).writeAsStringSync('$v\n');

/// Whether the recorder process is really running. On Windows the PID must
/// still be fn-capture.exe (a PID can be reused after a crash or reboot); the
/// app only looks at run\alive, which is cheaper but can't tell a hang.
Future<bool> running(String pid, {String exe = 'fn-capture.exe'}) async {
  if (pid.isEmpty) return false;
  if (!isWin) return recorderAlive(pid);
  try {
    final r = await Process.run('tasklist', ['/FI', 'PID eq $pid', '/FO', 'CSV', '/NH']);
    return '${r.stdout}'.toLowerCase().contains('"$exe"');
  } catch (_) {
    return false;
  }
}

Future<bool> _alive() => running(st('pid'));

/// A recording is in progress: running, or paused (paused = between segments,
/// no process).
Future<bool> active() async => switch (st('state')) {
      'recording' => await _alive(),
      'paused' => true,
      _ => false,
    };

/// The state says recording but the recorder is gone (crash, logout, kill).
/// Also a stop that never finished (the engine killed mid-stop): "stopping"
/// for over 10 minutes. A stop in progress is not stale, so the app's
/// recovery doesn't finish the same recording a second time.
Future<bool> stale() async => switch (st('state')) {
      'recording' => !await _alive(),
      'stopping' => _now() - (int.tryParse(st('stopping_at')) ?? 0) > 600,
      _ => false,
    };

int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;
String _two(int n) => n.toString().padLeft(2, '0');
String _stamp() {
  final d = DateTime.now();
  return '${d.year}-${_two(d.month)}-${_two(d.day)}_${_two(d.hour)}${_two(d.minute)}${_two(d.second)}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String _when(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '${d.day} ${_months[d.month - 1]} ${d.year}, $h:${_two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
}

Map<String, String> _conf() => readKv(File(configFile));
String conf(String k, String def) {
  final v = _conf()[k];
  return v == null || v.isEmpty ? def : v;
}

String _abs(String path) => p.normalize(Directory(path).absolute.path);

// ---------------- tools ----------------

final String _exeDir = p.dirname(Platform.resolvedExecutable);

String _exe(String name) => isWin ? '$name.exe' : name;

/// Bundled tools live in the app's tools folder on Windows.
String? findTool(String name, {String? envVar}) {
  final env = envVar == null ? null : _env[envVar];
  for (final c in [
    if (env != null && env.isNotEmpty) env,
    p.join(_exeDir, 'tools', _exe(name)),
    p.join(_exeDir, _exe(name)),
    p.join(dataDir, 'tools', _exe(name)),
  ]) {
    if (File(c).existsSync()) return c;
  }
  return which(name);
}

String? get ffmpeg => findTool('ffmpeg', envVar: 'FORGE_NOTES_FFMPEG');
String? get ffprobe => findTool('ffprobe', envVar: 'FORGE_NOTES_FFPROBE');
String? get capture => isWin ? findTool('fn-capture') : null;
String? get captionsTool => isWin ? findTool('fn-captions') : null;

/// fn-transcribe (mixed languages) sits with whisper-cli, which shares its DLLs.
String? get transcribeTool {
  final env = _env['FORGE_NOTES_TRANSCRIBE'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  final w = findWhisper();
  if (w == null) return null;
  final t = p.join(p.dirname(w), _exe('fn-transcribe'));
  return File(t).existsSync() ? t : null;
}

/// The languages spoken, from the settings: langs=ml,ta,en (older: lang=xx).
List<String> defaultLangs() => parseLangs(conf('langs', conf('lang', 'en')));

/// A recording's languages (its meta: langs=, or lang= from before).
List<String> langsOf(String dir) {
  final m = readKv(File(p.join(dir, 'meta')));
  return parseLangs(m['langs'] ?? m['lang'] ?? defaultLangs().join(','));
}

/// lang= (one language, or auto for whisper-cli and older apps) and langs=.
String _langMeta(List<String> langs) => 'lang=${langs.length == 1 ? langs.first : 'auto'}\nlangs=${langs.join(',')}\n';

String? findWhisper() {
  for (final c in [
    _env['FORGE_NOTES_WHISPER'] ?? '',
    p.join(_exeDir, 'tools', 'whisper', _exe('whisper-cli')),
    p.join(dataDir, 'whisper', _exe('whisper-cli')),
    p.join(dataDir, _exe('whisper-cli')),
    if (!isWin) p.join(home, '.local/share/classnotes/whisper.cpp/build/bin/whisper-cli'),
  ]) {
    if (c.isNotEmpty && File(c).existsSync()) return c;
  }
  return which('whisper-cli');
}

String? findModel(String name) {
  // FORGE_NOTES_MODEL: use another speech model (tests use a tiny one).
  final override = name == modelName ? _env['FORGE_NOTES_MODEL'] : null;
  for (final c in [
    ?override,
    p.join(dataDir, 'models', name),
    p.join(_exeDir, 'models', name),
    if (!isWin) '/usr/share/forge-notes/models/$name',
    if (!isWin) p.join(home, '.local/share/classnotes/models/$name'),
  ]) {
    final f = File(c);
    if (f.existsSync() && f.lengthSync() > 0) return c;
  }
  return null;
}

bool hasScreen() => isWin ? ffmpeg != null && capture != null : false;

String? claudeExe() {
  final w = which('claude');
  if (w != null) return w;
  final local = p.join(home, '.local', 'bin', _exe('claude'));
  return File(local).existsSync() ? local : null;
}

Future<String> aiBackend() async {
  var a = conf('ai', 'auto');
  if (a == 'auto') {
    a = claudeExe() != null ? 'claude' : (await ollamaUp() ? 'ollama' : (nvidiaApiKey()?.isNotEmpty ?? false ? 'nvidia' : 'none'));
  }
  return a;
}

// ---------------- doctor / setup ----------------

/// `local-ai`: what this computer gets; `local-ai install [model] [--status F]`
/// sets it up. The Windows installer (packaging/forge-notes.iss) runs both:
/// the first for its "AI notes" page, the second with --status, a key=value
/// file it shows as progress (step=, percent=, beat= every 2 s while alive,
/// then done=ok, or done=error with error=).
Future<void> cmdLocalAi(List<String> args) async {
  final d = await detectDevice();
  final pick = recommendModel(d);
  if (args.isNotEmpty && args.first == 'install') {
    final rest = args.sublist(1);
    final at = rest.indexOf('--status');
    final statusFile = at >= 0 && at + 1 < rest.length ? rest[at + 1] : null;
    if (at >= 0) rest.removeRange(at, at + 2 > rest.length ? rest.length : at + 2);
    var step = 'Starting…';
    var percent = -1, beat = 0;
    void status([String done = '', String error = '']) {
      if (statusFile == null) return;
      // ASCII: the installer reads it in the ANSI code page.
      final text = 'step=${step.replaceAll('…', '...')}\npercent=$percent\nbeat=${beat++}\n'
          '${done.isEmpty ? '' : 'done=$done\n'}${error.isEmpty ? '' : 'error=${error.replaceAll(RegExp(r'\s*\n\s*'), ' ')}\n'}';
      try {
        // Whole, so the installer never reads half of it.
        File('$statusFile.tmp')
          ..writeAsStringSync(text)
          ..renameSync(statusFile);
      } catch (_) {
        try {
          File(statusFile).writeAsStringSync(text);
        } catch (_) {}
      }
    }

    final beats = Timer.periodic(const Duration(seconds: 2), (_) => status());
    try {
      final model = rest.isNotEmpty ? rest.first : pick?.model ?? _die('this computer has too little memory for a local model');
      String? last;
      await for (final s in installLocalAi(model)) {
        step = s.text;
        percent = s.fraction == null ? -1 : (s.fraction! * 100).floor();
        final line = percent < 0 ? step : '$step $percent%';
        if (line != last) {
          out(last = line);
          status();
        }
      }
      beats.cancel();
      status('ok');
    } catch (e) {
      beats.cancel();
      final msg = e is AiSetupError ? e.message : e is Die ? e.message : '$e';
      status('error', msg);
      _die(msg);
    }
    return;
  }
  out('ram_mb=${d.ramMb}');
  out('vram_mb=${d.vramMb}');
  out('gpu=${d.gpu}');
  out('recommended=${pick?.model ?? ''}');
  out('recommended_gb=${pick?.downloadGb ?? ''}');
  out('why=${pick?.why ?? ''}');
  out('claude=${claudeExe() != null ? 'yes' : 'no'}');
  out('model=${localModel()}');
  out('ollama=${await ollamaUp() ? 'running' : findOllama() != null ? 'installed' : 'no'}');
  out('ready=${await localModelReady() ? 'yes' : 'no'}');
}

Future<void> cmdDoctor() async {
  out('whisper=${findWhisper() ?? ''}');
  out('model=${findModel(modelName) ?? ''}');
  out('vad=${findModel(vadName) ?? ''}');
  out('ffmpeg=${ffmpeg ?? ''}');
  out('screen=${hasScreen() ? 'yes' : 'no'}');
  out('claude=${claudeExe() != null ? 'yes' : 'no'}');
  out('ollama=${await ollamaUp() ? 'yes' : 'no'}');
  out('ai=${await aiBackend()}');
  out('teams_captions=${captionsTool != null ? 'yes' : 'no'}');
  out('mixed_langs=${transcribeTool != null ? 'yes' : 'no'}');
  out('langs=${defaultLangs().join(',')}');
  for (final e in langModels.entries) {
    out('lang_model_${e.key}=${findModel(e.value.file) != null ? 'yes' : 'no'}');
  }
}

Future<void> _download(String url, File to) async {
  final c = HttpClient();
  try {
    final rs = await (await c.getUrl(Uri.parse(url))).close();
    if (rs.statusCode != 200) _die('download failed (HTTP ${rs.statusCode})');
    final total = rs.contentLength;
    final sink = to.openWrite();
    var got = 0, last = -1;
    await for (final chunk in rs) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) {
        final pc = got * 100 ~/ total;
        if (pc != last) {
          last = pc;
          say('progress=$pc%');
        }
      }
    }
    await sink.close();
    if (total > 0 && got != total) _die('download was cut off');
  } finally {
    c.close();
  }
}

/// `setup [--langs ml,ta]`: the speech models, plus the fine-tuned model of
/// each language given that has one (default: the languages in the settings).
Future<void> cmdSetup(List<String> args) async {
  final at = args.indexOf('--langs');
  final langs = at >= 0 && at + 1 < args.length ? parseLangs(args[at + 1]) : defaultLangs();
  final dir = Directory(p.join(dataDir, 'models'))..createSync(recursive: true);
  for (final (name, url) in [
    (vadName, vadUrl),
    (modelName, modelUrl),
    // Only where fn-transcribe can use them.
    if (transcribeTool != null)
      for (final l in langs)
        if (langModels[l] case final m?) (m.file, m.url),
  ]) {
    if (findModel(name) != null) {
      say('have $name');
      continue;
    }
    say('downloading $name');
    final part = File(p.join(dir.path, '$name.part'));
    try {
      await _download(url, part);
    } catch (e) {
      if (part.existsSync()) part.deleteSync();
      _die(e is Die ? e.message : 'download of $name failed ($e)');
    }
    part.renameSync(p.join(dir.path, name));
  }
  say('done');
}

// ---------------- recording ----------------

Future<ProcessResult> _ff(List<String> args) =>
    Process.run(ffmpeg ?? _die('ffmpeg not found'), ['-hide_banner', '-loglevel', 'error', '-nostdin', '-y', ...args]);

String _q(String s) => '"$s"'; // a path in a Windows command line (paths can't contain ")

/// Starts the recorder for the next segment. True once it is running.
///
/// Windows: fn-capture feeds the sound to one ffmpeg, which for a screen
/// recording also captures the screen, so both share a clock. Audio segments
/// are .seg-NNN.opus, screen segments .seg-NNN.mkv.
Future<bool> startSegment({bool gdigrab = false}) async {
  final dir = st('dir');
  final n = (int.tryParse(st('seg')) ?? 0) + 1;
  put('seg', n);
  final seg = n.toString().padLeft(3, '0');
  final region = st('mode') == 'captions' ? st('region') : '';
  final screen = st('mode') == 'screen' || region.isNotEmpty;
  final log = p.join(dir, 'record.log');
  final ff = ffmpeg ?? _die('ffmpeg not found (reinstall Forge Notes)');

  if (isWin) {
    final cap = capture ?? _die('fn-capture.exe is missing (reinstall Forge Notes)');
    // fn-capture fills in {fmt} {rate} {ch} once it knows the device format.
    const sound = '-f {fmt} -ar {rate} -ac {ch} -i pipe:0';
    final String cmd;
    if (region.isNotEmpty) {
      // Captions: only the box around them (real pixels, from the main
      // screen's corner), 2 frames a second, sharp enough to read.
      final r = region.split(',');
      cmd = '${_q(ff)} -hide_banner -loglevel error -y $sound '
          '-f gdigrab -framerate 2 -offset_x ${r[0]} -offset_y ${r[1]} -video_size ${r[2]}x${r[3]} -i desktop '
          '-map 1:v -map 0:a -vf format=yuv420p -c:v libx264 -preset veryfast -crf 20 -g 20 '
          '-c:a aac -b:a 128k -shortest ${_q(p.join(dir, '.seg-$seg.mkv'))}';
    } else if (screen) {
      // ddagrab: the main screen through the GPU (Windows 8+). gdigrab is the
      // fallback when that isn't available (remote desktop, old drivers).
      final picture = gdigrab
          ? '-f gdigrab -framerate 30 -i desktop'
          : '-f lavfi -i ddagrab=output_idx=0:framerate=30,hwdownload,format=bgra';
      cmd = '${_q(ff)} -hide_banner -loglevel error -y $sound $picture -map 1:v -map 0:a '
          '-vf "scale=\'min(1920,iw)\':-2,format=yuv420p" -c:v libx264 -preset veryfast -crf 30 -g 60 '
          '-c:a aac -b:a 128k -shortest ${_q(p.join(dir, '.seg-$seg.mkv'))}';
    } else {
      cmd = '${_q(ff)} -hide_banner -loglevel error -y $sound '
          '-ac 1 -ar 16000 -c:a libopus -b:a 32k -application voip ${_q(p.join(dir, '.seg-$seg.opus'))}';
    }
    final specFile = File(p.join(stateDir, 'capture.spec'))
      ..writeAsStringSync('alive=${p.join(stateDir, 'alive')}\n'
          'stop=${p.join(stateDir, 'stop')}\n'
          'log=$log\n'
          'mic=${st('mic')}\n'
          'cmd=$cmd\n');
    for (final f in ['alive', 'stop']) {
      try {
        File(p.join(stateDir, f)).deleteSync();
      } catch (_) {}
    }
    final proc = await Process.start(cap, [specFile.path], mode: ProcessStartMode.detached);
    final pid = '${proc.pid}';
    put('pid', pid);
    // The heartbeat starts once the sound runs; a screen ffmpeg that can't
    // capture gives up within a second or two, so watch it a little longer.
    final alive = File(p.join(stateDir, 'alive'));
    for (var i = 0; i < 50 && !alive.existsSync(); i++) {
      if (i % 5 == 4 && !await running(pid)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(Duration(milliseconds: screen ? 2500 : 700));
    return alive.existsSync() && await running(pid);
  }

  // Linux (testing this engine; the app uses the bash one there).
  if (screen) _die('screen recording on Linux uses the bash engine');
  final args = [
    ff, '-hide_banner', '-loglevel', 'error', '-nostdin', '-f', 'pulse', '-i', '@DEFAULT_MONITOR@',
    if (st('mic') == '1') ...['-f', 'pulse', '-i', '@DEFAULT_SOURCE@', '-filter_complex', 'amix=inputs=2:duration=longest:normalize=0'],
    '-ac', '1', '-ar', '16000', '-c:a', 'libopus', '-b:a', '32k', '-application', 'voip', p.join(dir, '.seg-$seg.opus'),
  ];
  final proc = await Process.start('sh', ['-c', r'exec "$@" 2>>"$FN_LOG"', 'sh', ...args],
      environment: {'FN_LOG': log}, mode: ProcessStartMode.detached);
  put('pid', proc.pid);
  await Future<void>.delayed(const Duration(milliseconds: 700)); // ffmpeg can still fail early
  return running('${proc.pid}');
}

/// Stops the recorder and waits until its files are finished.
Future<void> stopPid() async {
  final pid = st('pid');
  if (pid.isEmpty) return;
  if (isWin) {
    // fn-capture ends ffmpeg's input; ffmpeg finishes the file (it may take a
    // while for a long screen segment), then fn-capture exits.
    File(p.join(stateDir, 'stop')).writeAsStringSync('');
    final until = DateTime.now().add(const Duration(seconds: 45));
    while (DateTime.now().isBefore(until) && await running(pid)) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    // Still there: it hangs. running() checked that the PID is fn-capture.
    if (await running(pid)) await Process.run('taskkill', ['/PID', pid, '/T', '/F']);
    for (final f in ['alive', 'stop']) {
      try {
        File(p.join(stateDir, f)).deleteSync();
      } catch (_) {}
    }
  } else {
    final n = int.parse(pid);
    // An INT that lands while ffmpeg is still starting up is lost, so repeat it.
    for (var i = 1; i <= 80; i++) {
      if (!recorderAlive(pid)) break;
      if (i % 5 == 1) Process.killPid(n, ProcessSignal.sigint);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (recorderAlive(pid)) Process.killPid(n, ProcessSignal.sigterm);
  }
  put('pid', '');
}

String _tail(File f, int n) {
  if (!f.existsSync()) return '';
  final lines = f.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
  return lines.sublist(lines.length > n ? lines.length - n : 0).join('\n');
}

Future<void> checkCanStart(bool screen) async {
  if (await stale()) await finalizeStale();
  if (await active()) _die('already recording');
  if (st('state') == 'stopping') _die('the last recording is still being saved; try again in a moment');
  if (screen && !hasScreen()) _die('screen recording is not available here');
}

Future<void> cmdStart(List<String> args) async {
  String? note;
  var screen = false;
  String? region; // x,y,w,h: a captions recording of that box
  var mic = conf('mic', '0') == '1';
  var langs = defaultLangs();
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--screen':
        screen = true;
      case '--mic':
        mic = true;
      case '--no-mic':
        mic = false;
      case '--lang' || '--langs':
        langs = parseLangs(args[++i]);
      case '--region':
        region = args[++i].trim();
        if (!RegExp(r'^-?\d+,-?\d+,\d+,\d+$').hasMatch(region)) _die('--region takes x,y,width,height');
      default:
        note = args[i];
    }
  }
  if (note == null || !Directory(note).existsSync()) _die('note folder not found: ${note ?? ''}');
  if (region != null && !isWin) _die('captions recordings are Windows only');
  await checkCanStart(screen || region != null);
  final noteDir = _abs(note);
  final dir = p.join(noteDir, 'recordings', _stamp());
  Directory(dir).createSync(recursive: true);
  final mode = region != null ? 'captions' : (screen ? 'screen' : 'audio');
  File(p.join(dir, 'meta')).writeAsStringSync('mode=$mode\n${_langMeta(langs)}mic=${mic ? 1 : 0}\n'
      '${region != null ? 'region=$region\n' : ''}started_ms=${DateTime.now().millisecondsSinceEpoch}\n');
  final sd = Directory(stateDir)..createSync(recursive: true);
  for (final f in sd.listSync().whereType<File>()) {
    f.deleteSync();
  }
  put('dir', dir);
  put('note', noteDir);
  put('mic', mic ? 1 : 0);
  put('lang', langs.join(','));
  put('mode', mode);
  put('region', region ?? '');
  put('segmented', 1); // the app: a paused recording has no process
  put('started', _now());
  put('paused_total', 0);
  put('paused_at', '');
  put('seg', 0);
  File(p.join(dir, '.status')).writeAsStringSync('recording\n');
  put('state', 'recording');
  var started = false;
  String? error;
  try {
    started = await startSegment();
    if (!started && screen && isWin) {
      // The GPU capture didn't work; try the older way once.
      File(p.join(dir, 'record.log')).writeAsStringSync('(screen capture through the GPU failed, trying GDI)\n', mode: FileMode.append);
      await stopPid(); // in case it is still finishing
      started = await startSegment(gdigrab: true);
    }
  } catch (e) {
    error = e is Die ? e.message : '$e';
  }
  if (!started) {
    if (st('pid').isNotEmpty) await stopPid();
    put('state', 'idle');
    final why = error ?? _tail(File(p.join(dir, 'record.log')), 3);
    Directory(dir).deleteSync(recursive: true);
    _die('recording did not start${why.isEmpty ? '' : ': $why'}');
  }
  await _startCaptions(dir);
  say('recording $dir');
}

/// A new note "Recording · (date)", recording right away.
/// `--title <t>`: `<t> · (date)` instead.
Future<void> cmdQuick(List<String> args0) async {
  final args = [...args0];
  final at = args.indexOf('--title');
  var title = 'Recording';
  if (at >= 0 && at + 1 < args.length) {
    title = args[at + 1].replaceAll(RegExp(r'[\r\n]'), ' ').trim();
    args.removeRange(at, at + 2);
  }
  final screen = args.contains('--screen') || args.contains('--region');
  await checkCanStart(screen); // before making a note that would stay empty
  final note = Directory(p.join(notesRoot, '${_stamp()}-recording'))..createSync(recursive: true);
  File(p.join(note.path, 'note.md')).writeAsStringSync('# $title · ${_when(DateTime.now())}\n\n');
  try {
    await cmdStart([note.path, ...args]);
  } catch (_) {
    note.deleteSync(recursive: true);
    rethrow;
  }
}

/// The recorder died mid-recording: keep what was recorded and process it.
Future<void> finalizeStale() async {
  final dir = st('dir');
  if (dir.isEmpty || !Directory(dir).existsSync()) {
    put('state', 'idle');
    return;
  }
  say('finishing a recording that stopped unexpectedly: $dir');
  put('paused_at', '');
  await finishRecording(dir);
}

Future<void> cmdPause() async {
  if (st('state') != 'recording') _die('not recording');
  await stopPid();
  put('paused_at', _now());
  put('paused_at_ms', DateTime.now().millisecondsSinceEpoch);
  put('state', 'paused');
  File(p.join(st('dir'), '.status')).writeAsStringSync('paused\n');
  say('paused');
}

Future<void> cmdResume() async {
  if (st('state') != 'paused') _die('not paused');
  if (!await startSegment()) {
    await stopPid();
    _die('the recorder did not start again: ${_tail(File(p.join(st('dir'), 'record.log')), 3)}');
  }
  final pausedAt = int.tryParse(st('paused_at')) ?? _now();
  put('paused_total', (int.tryParse(st('paused_total')) ?? 0) + _now() - pausedAt);
  put('paused_at', '');
  _endPause(st('dir'));
  put('state', 'recording');
  File(p.join(st('dir'), '.status')).writeAsStringSync('recording\n');
  say('resumed');
}

int elapsed() {
  final s = int.tryParse(st('started'));
  if (s == null) return 0;
  final now = _now();
  var e = now - s - (int.tryParse(st('paused_total')) ?? 0);
  final pa = int.tryParse(st('paused_at'));
  if (pa != null) e -= now - pa;
  return e < 0 ? 0 : e;
}

Future<void> cmdStatus() async {
  final state = await active() ? st('state') : 'idle';
  out('state=$state');
  if (state != 'idle') {
    out('dir=${st('dir')}\nnote=${st('note')}\nmode=${st('mode')}\nelapsed=${elapsed()}\nmic=${st('mic')}');
  }
}

Future<void> cmdStop() async {
  if (await stale()) return finalizeStale();
  if (!await active()) _die('not recording');
  final dir = st('dir');
  // While the recorder finishes its file it is gone but the recording isn't
  // done: say so, or the app's recovery would finish it too (twice).
  put('stopping_at', _now());
  put('state', 'stopping');
  await stopPid();
  await finishRecording(dir);
}

Future<bool> _valid(File f) async =>
    f.existsSync() && f.lengthSync() > 0 && (await Process.run(ffprobe ?? 'ffprobe', ['-v', 'error', f.path])).exitCode == 0;

/// Joins segments (plain names relative to the list, so no quoting trouble).
Future<bool> _join(String dir, List<String> names, String out, List<String> reencode) async {
  if (names.length == 1) {
    File(p.join(dir, names.first)).renameSync(p.join(dir, out));
    return true;
  }
  final list = File(p.join(dir, '.concat'))..writeAsStringSync(names.map((n) => "file '$n'\n").join());
  final base = ['-f', 'concat', '-safe', '0', '-i', list.path];
  if ((await _ff([...base, '-c', 'copy', p.join(dir, out)])).exitCode == 0) return true;
  return (await _ff([...base, ...reencode, p.join(dir, out)])).exitCode == 0;
}

Future<double?> _duration(File f) async {
  final r = await Process.run(ffprobe ?? 'ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f.path]);
  return double.tryParse('${r.stdout}'.trim());
}

/// Joins the segments, resets the state, and processes in the background.
/// Never stops half-way: the state always ends idle.
Future<void> finishRecording(String dir) async {
  _endPause(dir); // stopped while paused
  await _stopCaptions(dir);
  var ok = true;
  try {
    final files = Directory(dir).listSync().whereType<File>().map((f) => p.basename(f.path)).toList()..sort();
    final audio = <String>[], screen = <String>[];
    for (final n in files) {
      // Skip empty/broken segments (a very quick pause-resume, a failed start).
      if (!n.startsWith('.seg-') || !await _valid(File(p.join(dir, n)))) continue;
      (n.endsWith('.mkv') ? screen : audio).add(n);
    }
    if (screen.isNotEmpty) {
      // Screen segments hold picture and sound. MP4 plays everywhere; if the
      // remux fails, the MKV is kept as it is.
      ok = await _join(dir, screen, 'screen.mkv',
          ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '30', '-c:a', 'aac', '-b:a', '128k']);
      if (ok &&
          (await _ff(['-i', p.join(dir, 'screen.mkv'), '-c', 'copy', '-movflags', '+faststart', p.join(dir, 'screen.mp4')]))
                  .exitCode ==
              0) {
        File(p.join(dir, 'screen.mkv')).deleteSync();
      }
    } else {
      ok = audio.isNotEmpty && await _join(dir, audio, 'audio.opus', ['-c:a', 'libopus', '-b:a', '64k']);
    }
    if (ok) {
      for (final f in Directory(dir).listSync().whereType<File>()) {
        final b = p.basename(f.path);
        if (b.startsWith('.seg-') || b == '.concat') f.deleteSync();
      }
    }
  } catch (e) {
    ok = false;
    File(p.join(dir, 'record.log')).writeAsStringSync('$e\n', mode: FileMode.append);
  }
  final media = mediaOf(dir);
  final secs = media == null ? null : await _duration(media);
  File(p.join(dir, 'meta')).writeAsStringSync('length=${secs?.floor() ?? elapsed()}\n', mode: FileMode.append);
  put('state', 'idle');
  put('pid', '');
  if (ok) {
    File(p.join(dir, '.status')).writeAsStringSync('preparing\n');
    say('stopped $dir');
    await Process.start(Platform.resolvedExecutable, ['process', dir], mode: ProcessStartMode.detached);
  } else {
    File(p.join(dir, '.status')).writeAsStringSync('failed\n');
    File(p.join(dir, 'process.log')).writeAsStringSync('nothing usable was recorded\n');
    say('stopped $dir (nothing usable was recorded)');
  }
}

// ---------------- Teams captions (Windows) ----------------

/// Starts fn-captions for the whole recording (pauses included) when Teams is
/// running and the teams_captions setting isn't off. Never stops a recording
/// from starting.
Future<void> _startCaptions(String dir) async {
  final tool = captionsTool;
  if (tool == null || conf('teams_captions', '1') != '1') return;
  try {
    final procs = '${(await Process.run('tasklist', ['/FO', 'CSV', '/NH'])).stdout}'.toLowerCase();
    if (!procs.contains('"ms-teams.exe"') && !procs.contains('"teams.exe"')) return;
    final stop = File(p.join(stateDir, 'captions.stop'));
    if (stop.existsSync()) stop.deleteSync();
    final spec = File(p.join(stateDir, 'captions.spec'))
      ..writeAsStringSync('out=${p.join(dir, 'captions.jsonl')}\nstop=${stop.path}\nlog=${p.join(dir, 'record.log')}\n');
    final proc = await Process.start(tool, [spec.path], mode: ProcessStartMode.detached);
    put('captions_pid', proc.pid);
  } catch (e) {
    File(p.join(dir, 'record.log')).writeAsStringSync('Teams captions did not start: $e\n', mode: FileMode.append);
  }
}

Future<void> _stopCaptions(String dir) async {
  final pid = st('captions_pid');
  if (pid.isEmpty) return;
  try {
    File(p.join(stateDir, 'captions.stop')).writeAsStringSync('');
    for (var i = 0; i < 20 && await running(pid, exe: 'fn-captions.exe'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (await running(pid, exe: 'fn-captions.exe')) await Process.run('taskkill', ['/PID', pid, '/F']);
  } catch (_) {}
  put('captions_pid', '');
  File(p.join(dir, 'meta')).writeAsStringSync('ended_ms=${DateTime.now().millisecondsSinceEpoch}\n', mode: FileMode.append);
}

/// Ends the pause in progress: `<from> <to>` (ms) in the recording's `pauses`,
/// so captions said while paused are left out.
void _endPause(String dir) {
  final a = st('paused_at_ms');
  if (a.isEmpty || dir.isEmpty) return;
  try {
    File(p.join(dir, 'pauses')).writeAsStringSync('$a ${DateTime.now().millisecondsSinceEpoch}\n', mode: FileMode.append);
  } catch (_) {}
  put('paused_at_ms', '');
}

/// Sets (or with null removes) a key in the recording's meta file.
void _setMeta(String dir, String key, String? value) {
  final f = File(p.join(dir, 'meta'));
  final lines = f.existsSync() ? f.readAsLinesSync().where((l) => !l.startsWith('$key=')).toList() : <String>[];
  if (value != null) lines.add('$key=$value');
  f.writeAsStringSync('${lines.join('\n')}\n');
}

/// The recording's Teams captions on its timeline; null if it has none.
List<CaptionLine>? _captionLines(String dir) {
  // Read from Teams (UI Automation) and/or off the filmed captions area
  // (a captions recording, already on the recording's timeline). With both,
  // the one with more separate captions: Teams' panel read as one caption
  // (before fn-captions found the list properly) loses to the screen.
  List<CaptionLine> teams = const [];
  final f = File(p.join(dir, 'captions.jsonl'));
  final meta = readKv(File(p.join(dir, 'meta')));
  final start = int.tryParse(meta['started_ms'] ?? '');
  if (f.existsSync() && f.lengthSync() > 0 && start != null) {
    final pauses = File(p.join(dir, 'pauses'));
    teams = captionsFrom(f.readAsStringSync(),
        startMs: start,
        endMs: int.tryParse(meta['ended_ms'] ?? ''),
        pauses: pauses.existsSync() ? parsePauses(pauses.readAsStringSync()) : const []);
  }
  final o = File(p.join(dir, 'captions-ocr.jsonl'));
  final screen = o.existsSync() ? captionLinesFromJsonl(o.readAsStringSync()) : const <CaptionLine>[];
  final best = screen.length > teams.length ? screen : teams;
  return best.isEmpty ? null : best;
}

/// transcript.srt/.txt from Teams' captions, if the recording has any.
bool _transcriptFromCaptions(String dir) {
  final lines = _captionLines(dir);
  if (lines == null) return false;
  File(p.join(dir, 'transcript.srt')).writeAsStringSync(captionsToSrt(lines));
  File(p.join(dir, 'transcript.txt')).writeAsStringSync(captionsToText(lines));
  _setMeta(dir, 'transcript', 'teams');
  _setMeta(dir, 'speakers', '1');
  _setMeta(dir, 'langs_heard', null);
  final people = {for (final l in lines) if (l.speaker.isNotEmpty) l.speaker};
  say('transcript from Teams captions: ${lines.length} captions, ${people.length} speakers');
  return true;
}

/// A captions recording: reads the filmed captions area with Windows' text
/// recognition (tools\fn-ocr.ps1) into captions-ocr.jsonl, who said what.
/// Never fails the recording: without it, the transcript comes from whisper.
Future<void> _readCaptionArea(String dir, File media) async {
  final script = _env['FORGE_NOTES_OCR'] ?? p.join(_exeDir, 'tools', 'fn-ocr.ps1');
  if (!File(script).existsSync()) {
    say('fn-ocr.ps1 is missing (reinstall Forge Notes); captions not read');
    return;
  }
  _status(dir, 'preparing');
  final frames = Directory(p.join(dir, '.frames'));
  final raw = File(p.join(dir, '.ocr.jsonl'));
  try {
    if (frames.existsSync()) frames.deleteSync(recursive: true);
    frames.createSync();
    // One frame a second, only when the captions changed (mpdecimate), at
    // twice the size for small text, which the recognizer reads better.
    final r = await Process.run(ffmpeg ?? _die('ffmpeg not found'), [
      '-hide_banner', '-nostdin', '-y', '-i', media.path, '-an',
      '-vf', "fps=1,mpdecimate,scale='if(gt(iw,1600),iw,2*iw)':-2:flags=lanczos,showinfo",
      '-fps_mode', 'vfr', p.join(frames.path, '%06d.png'),
    ]);
    final times = showinfoTimes('${r.stderr}');
    if (r.exitCode != 0 || times.isEmpty) {
      say('could not read the captions video');
      return;
    }
    final names = {for (var i = 0; i < times.length; i++) '${(i + 1).toString().padLeft(6, '0')}.png': times[i]};
    say('reading captions: ${times.length} frames');
    final code = await _whisper('powershell.exe', [
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script,
      '-Frames', frames.path, '-Out', raw.path,
    ], File(p.join(dir, 'whisper.log')));
    if (code != 0 || !raw.existsSync()) {
      say('Windows text recognition failed; captions not read');
      return;
    }
    final lines = captionsFromFrames(parseOcr(raw.readAsStringSync(), names));
    File(p.join(dir, 'captions-ocr.jsonl')).writeAsStringSync(captionLinesToJsonl(lines));
    final people = {for (final l in lines) if (l.speaker.isNotEmpty) l.speaker};
    say('captions read: ${lines.length} captions, ${people.length} speakers');
  } finally {
    try {
      if (frames.existsSync()) frames.deleteSync(recursive: true);
      if (raw.existsSync()) raw.deleteSync();
    } catch (_) {}
  }
}

/// `captions-dump [file]`: how Teams' window looks to UI Automation, to see
/// why captions aren't found (or fix fn-captions after a Teams update).
Future<void> cmdCaptionsDump(List<String> args) async {
  final tool = captionsTool ?? _die('fn-captions.exe is missing (Windows only)');
  final file = args.isNotEmpty ? args.first : p.join(notesRoot, 'teams-captions-dump.txt');
  final r = await Process.run(tool, ['--dump', file]);
  if (r.exitCode != 0) _die('could not read Teams: ${r.stderr}');
  out('${'${r.stdout}'.trim()}\nwritten to $file');
}

// ---------------- transcription + notes ----------------

File? mediaOf(String dir) {
  for (final n in ['screen.mp4', 'screen.mkv', 'audio.opus']) {
    final f = File(p.join(dir, n));
    if (f.existsSync() && f.lengthSync() > 0) return f;
  }
  return null;
}

void _status(String dir, String s) => File(p.join(dir, '.status')).writeAsStringSync('$s\n');

void _openLog(String dir, {bool append = false}) {
  _procDir = dir;
  _log = File(p.join(dir, 'process.log')).openWrite(mode: append ? FileMode.append : FileMode.write);
}

Future<int> _whisper(String exe, List<String> args, File log) async {
  final proc = await Process.start(exe, args);
  final sink = log.openWrite();
  await Future.wait([proc.stdout.drain<void>(), sink.addStream(proc.stderr)]);
  await sink.close();
  return proc.exitCode;
}

/// [forceWhisper]: transcribe the sound even if there are Teams captions,
/// and without speaker names.
Future<void> cmdProcess(String dir0, {bool forceWhisper = false}) async {
  final dir = _abs(dir0);
  _procDir = dir;
  final media = mediaOf(dir) ?? _die('no media in $dir');
  final langs = langsOf(dir);
  final mixed = needsMultilang(langs) && transcribeTool != null;
  if (readKv(File(p.join(dir, 'meta')))['mode'] == 'captions' && !File(p.join(dir, 'captions-ocr.jsonl')).existsSync()) {
    await _readCaptionArea(dir, media);
  }
  // A Teams call in English with live captions on: Teams' own words, with
  // who said them. (Teams captions one language per meeting, so with other
  // languages the words come from whisper and only the names from Teams.)
  if (!forceWhisper && !mixed && _transcriptFromCaptions(dir)) {
    await summarize(dir);
    _status(dir, 'done');
    return;
  }
  final model = findModel(modelName) ?? _die('speech model missing (download it in Forge Notes)');
  final vad = findModel(vadName);

  _status(dir, 'preparing');
  final wav = p.join(dir, '.audio16k.wav');
  final conv = await _ff(['-i', media.path, '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'pcm_s16le', wav]);
  if (conv.exitCode != 0) _die('could not read the recording: ${conv.stderr}');

  _status(dir, 'transcribing');
  try {
    File(p.join(dir, 'transcript.jsonl')).deleteSync();
  } catch (_) {}
  if (mixed) {
    await _transcribeMixed(dir, wav, model, vad, langs, speakers: !forceWhisper);
  } else {
    await _transcribeOne(dir, wav, model, vad, langs.length == 1 ? langs.first : 'auto');
  }
  File(wav).deleteSync();

  await summarize(dir);
  _status(dir, 'done');
  if (!isWin) {
    final note = p.dirname(p.dirname(dir));
    try {
      await Process.run('notify-send', ['-a', 'Forge Notes', '-i', 'org.forgeos.notes', 'Notes ready', p.basename(note)]);
    } catch (_) {}
  }
}

/// Runs a transcriber; if it fails, frees the GPU (an idle Ollama model) and
/// tries again, then falls back to the CPU.
Future<void> _transcribe(String exe, List<String> args, String noGpu) async {
  final wlog = File(p.join(_procDir!, 'whisper.log'));
  if (await _whisper(exe, args, wlog) != 0 && !(await ollamaUnload() && await _whisper(exe, args, wlog) == 0)) {
    // The GPU is still full (a game?): do it on the CPU instead.
    say('GPU transcription failed; retrying on the CPU (slower)');
    if (await _whisper(exe, [...args, noGpu], wlog) != 0) {
      _log?.writeln(_tail(wlog, 5));
      _die('transcription failed');
    }
  }
}

/// One language (or whisper's own guess for the whole file): whisper-cli.
Future<void> _transcribeOne(String dir, String wav, String model, String? vad, String lang) async {
  final whisper = findWhisper() ?? _die('whisper-cli not found (reinstall Forge Notes)');
  await _transcribe(whisper, [
    '-m', model, '-f', wav, '-l', lang, '-t', '${Platform.numberOfProcessors}',
    if (vad != null) ...['--vad', '-vm', vad],
    '-ml', '160', '-sow', '-otxt', '-osrt', '-of', p.join(dir, 'transcript'), '-pp',
  ], '--no-gpu');
  _setMeta(dir, 'transcript', null); // whisper's now, even if Teams' captions were used before
  _setMeta(dir, 'speakers', null);
  _setMeta(dir, 'langs_heard', null);
  final t = File(p.join(dir, 'transcript.txt'));
  final text = t.readAsStringSync().split('\n').map((l) => l.trimLeft()).join('\n');
  t.writeAsStringSync(text);
  say('transcript: ${text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length} words');
}

/// Several languages: fn-transcribe picks the language of each stretch of
/// speech (and the fine-tuned model for it, if downloaded).
Future<void> _transcribeMixed(String dir, String wav, String model, String? vad, List<String> langs,
    {required bool speakers}) async {
  final tool = transcribeTool!;
  final raw = p.join(dir, '.segments.jsonl');
  final extra = <String>[];
  for (final l in langs) {
    final m = langModels[l];
    if (m == null) continue;
    final path = findModel(m.file);
    if (path != null) {
      extra.addAll(['--lang-model', '$l=$path']);
    } else {
      say('${m.label} is not downloaded; using the general model for ${languageName(l)}');
    }
  }
  say('languages: ${langs.map(languageName).join(', ')}');
  await _transcribe(tool, [
    '--wav', wav, '--model', model, '--out', raw, '--langs', langs.join(','),
    '--threads', '${Platform.numberOfProcessors}',
    if (vad != null) ...['--vad', vad],
    ...extra,
  ], '--no-gpu');
  final segs = parseSegments(File(raw).readAsStringSync());
  File(raw).deleteSync();
  final caps = speakers ? _captionLines(dir) : null;
  if (caps != null) attachSpeakers(segs, caps);
  File(p.join(dir, 'transcript.jsonl')).writeAsStringSync(segmentsToJsonl(segs));
  File(p.join(dir, 'transcript.srt')).writeAsStringSync(segmentsToSrt(segs));
  File(p.join(dir, 'transcript.txt')).writeAsStringSync(segmentsToText(segs));
  final heard = languagesHeard(segs);
  _setMeta(dir, 'transcript', 'mixed');
  _setMeta(dir, 'speakers', segs.any((s) => s.speaker != null) ? '1' : null);
  _setMeta(dir, 'langs_heard', heard.entries.map((e) => '${e.key}:${e.value}').join(','));
  say('transcript: ${segs.length} segments (${heard.entries.map((e) => '${languageName(e.key)} ${e.value}').join(', ')})'
      '${caps != null ? ', speaker names from Teams' : ''}');
}

const _teamsPrompt = '''This transcript is from the live captions of a Microsoft Teams call. Each line starts with
the speaker's name. Say who said what where it matters, and name the person for each action
item and decision.

''';

/// Notes for a transcript that switches languages; written in the language
/// of the notes_lang setting (English unless set).
String _mixedPrompt(Map<String, String> meta) {
  final heard = [
    for (final e in (meta['langs_heard'] ?? '').split(','))
      if (e.contains(':')) languageName(e.split(':').first),
  ];
  final speakers = meta['speakers'] == '1'
      ? ' Each line starts with the speaker\'s name (from Teams); say who said what where it matters, '
          'and name the person for each action item and decision.'
      : '';
  return 'This transcript switches between languages (${heard.isEmpty ? 'several' : heard.join(', ')}); '
      'lines are in each language\'s own script. Speech recognition makes more mistakes in Malayalam and '
      'Tamil than in English, so read past garbled words using the context.$speakers '
      'Write all the notes in ${conf('notes_lang', 'English')}, keeping people\'s names, and give a key term '
      'in its original language too where that helps.\n\n';
}

/// The notes prompt for a style (conf `style`): precise, standard (default)
/// or detailed.
String summaryPrompt(String style) {
  const head = '''Below is an automatic transcript of a recording (a class, lecture, meeting or video) that
I did not watch live. It may contain transcription errors; fix obvious ones from context.
Write my notes in Markdown, using exactly these sections (use ### headings, the note
already has a title):
''';
  switch (style) {
    case 'precise':
      return '$head\n### Summary\n2–3 one-line bullets.\n### Action items & deadlines\n'
          'Only assignments, exams, due dates, tasks and decisions explicitly stated. '
          '"None mentioned" if none.\n### Key terms\nterm: one-line definition\n\n'
          'Be terse and strictly factual; skip anything not clearly stated. '
          'Output only the Markdown, nothing before or after it.\n';
    case 'detailed':
      return '''Below is an automatic transcript of a recording (a class, lecture, meeting or video) that
I did not watch live. It may contain transcription errors; fix obvious ones from context.
Create detailed, structured study notes from it — the kind of document someone revises from
instead of watching the recording. Requirements:

- Open with a single H1 line naming the subject (e.g. "# SQL & Data Engineering Study Notes"),
  then an italic line naming the session topics.
- Organise by topic, not chronologically. Use "## " headings with an emoji that fits the topic,
  and "### " sub-headings inside them.
- Capture logistical items (dates, deadlines, breaks, announcements, action items) in a first
  "Session announcements"-style table, so nothing administrative is lost.
- Turn definitions, syntax, comparisons and procedures into tables where they fit.
- Put all commands, SQL, code and formulas in fenced code blocks with a language tag, and write
  complete runnable examples where the transcript contains them.
- Bold key terms on first use. Use callout quotes ("> **Note:** …", "> **Warning:** …") for
  rules, gotchas and mistakes to avoid.
- Include a "## Quick command reference" of the commands/syntax shown in the session, and finish
  with "## ✅ Key takeaways": a checklist of exam/interview-ready points drawn from the session.
- Be exhaustive: cover everything taught, plus every date, deadline and task mentioned.
  Base every fact strictly on the transcript; never invent content to fill gaps.
- Output only the Markdown, nothing before or after it.
''';
    default:
      return '$head\n### Summary\n3–5 bullets.\n### Action items & deadlines\n'
          'Assignments, exams, due dates, tasks, decisions, anything someone said to do. '
          '"None mentioned" if none.\n### Detailed notes\n'
          'In order, grouped by topic with bold sub-topics, bullets, definitions, formulas, examples and steps. '
          'Be thorough: I\'m relying on this instead of the recording.\n'
          '### Key terms\nterm: one-line definition\n### Questions & answers\nQuestions asked and the answers given.\n'
          '### To review\nAnything unclear in the transcript, or flagged as important.\n\n'
          'Output only the Markdown, nothing before or after it.\n';
  }
}

/// Frees the GPU memory an idle local model holds. False if nothing was loaded,
/// so the caller doesn't retry for nothing.
Future<bool> ollamaUnload() async {
  final ps = await ollamaApi('GET', '/api/ps', timeout: 3);
  final models = ps is Map ? [for (final m in (ps['models'] as List? ?? [])) '${(m as Map)['name']}'] : <String>[];
  if (models.isEmpty) return false;
  say('GPU busy; unloading the local AI model (${models.join(' ')}) and retrying');
  for (final m in models) {
    await ollamaApi('POST', '/api/generate', body: {'model': m, 'keep_alive': 0}, timeout: 20);
  }
  await Future<void>.delayed(const Duration(seconds: 2));
  return true;
}

Future<String?> ollamaGen(String prompt) async {
  final model = localModel();
  // Thinking models (qwen3 2507) must think; others reject the flag.
  final show = await ollamaApi('POST', '/api/show', body: {'model': model});
  final think = show is Map && (show['capabilities'] as List? ?? []).contains('thinking');
  // Context just big enough for this prompt + the answer, so the model stays on the GPU.
  var ctx = ((prompt.length ~/ 3 + (think ? 9000 : 3000) + 2047) ~/ 2048) * 2048;
  if (ctx > 16384) ctx = 16384;
  final r = await ollamaApi('POST', '/api/chat', timeout: 1800, body: {
    'model': model,
    'stream': false,
    'think': think,
    'messages': [
      {'role': 'user', 'content': prompt},
    ],
    'options': {'num_ctx': ctx, 'temperature': 0.3},
  });
  final out = r is Map ? ((r['message'] as Map?)?['content'] as String?) : null;
  return out?.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
}

Future<String?> _claude(String prompt) async {
  final exe = claudeExe();
  if (exe == null) return null;
  final proc = await Process.start(exe, ['-p'], runInShell: isWin && !exe.toLowerCase().endsWith('.exe'));
  proc.stdin.write(prompt);
  await proc.stdin.close();
  final out = proc.stdout.transform(utf8.decoder).join();
  final err = proc.stderr.transform(utf8.decoder).join();
  final code = await proc.exitCode;
  final e = (await err).trim();
  if (e.isNotEmpty) _log?.writeln(e);
  return code == 0 ? await out : null;
}

/// Generate text using NVIDIA API.
Future<String?> nvidiaGen(String prompt) async {
  final model = nvidiaModel();
  final key = nvidiaApiKey();
  if (key == null || key.isEmpty) {
    say('NVIDIA API key not set');
    return null;
  }
  // Stream: the gateway answers 504 after ~5 min to non-streaming calls, which a
  // slow model exceeds; SSE responses are not cut off. Retry transient failures.
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  try {
    for (var attempt = 1; attempt <= 3; attempt++) {
      late HttpClientResponse rs;
      late String text;
      // Thinking off first: reasoning models otherwise spend the whole budget
      // thinking and return no notes. A model that rejects the switch (400)
      // is asked again without it.
      for (final noThink in [true, false]) {
        final rq = await c.postUrl(Uri.parse(nvidiaUrl));
        rq.headers.contentType = ContentType.json;
        rq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
        rq.write(jsonEncode({
          'model': model,
          'messages': [
            {'role': 'user', 'content': prompt},
          ],
          'max_tokens': 4096,
          'temperature': 0.3,
          'stream': true,
          if (noThink) 'chat_template_kwargs': {'enable_thinking': false},
        }));
        rs = await rq.close();
        text = await rs.transform(utf8.decoder).join().timeout(const Duration(minutes: 30));
        if (rs.statusCode != 400) break;
      }
      if (rs.statusCode == 200) {
        // SSE: reassemble choices[0].delta.content from the data: lines.
        final buf = StringBuffer();
        for (final line in text.split('\n')) {
          if (!line.startsWith('data:')) continue;
          final d = line.substring(5).trim();
          if (d.isEmpty || d == '[DONE]') continue;
          final content = ((((jsonDecode(d) as Map)['choices'] as List?)?.first as Map?)?['delta'] as Map?)?['content'];
          if (content is String) buf.write(content);
        }
        final out = buf.toString().replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
        if (out.isNotEmpty) return out;
      } else {
        say('NVIDIA API error ${rs.statusCode}: ${text.length > 300 ? text.substring(0, 300) : text}');
      }
      if (attempt < 3) await Future<void>.delayed(const Duration(seconds: 10));
    }
    return null;
  } catch (e) {
    say('NVIDIA API request failed: $e');
    return null;
  } finally {
    c.close(force: true);
  }
}

Future<void> summarize(String dir) async {
  final ai = await aiBackend();
  if (ai == 'none') {
    say('AI notes off');
    return;
  }
  var style = conf('style', 'standard');
  if (style != 'precise' && style != 'standard' && style != 'detailed') style = 'standard';
  final t = File(p.join(dir, 'transcript.txt'));
  if (!t.existsSync() || t.lengthSync() == 0) return;
  _status(dir, 'summarizing');
  final transcript = t.readAsStringSync();
  final meta = readKv(File(p.join(dir, 'meta')));
  final prompt = [
    if (meta['transcript'] == 'teams') _teamsPrompt,
    if (meta['transcript'] == 'mixed') _mixedPrompt(meta),
    summaryPrompt(style),
  ].join();
  String? out;
  if (ai == 'claude') {
    out = await _claude('$prompt\nTRANSCRIPT:\n$transcript');
  } else if (ai == 'ollama') {
    final words = transcript.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (words <= 3000) {
      out = await ollamaGen('$prompt\nTRANSCRIPT:\n$transcript');
    } else {
      // Too long for a small local model: notes per chunk, then merge.
      final lines = transcript.split('\n');
      final parts = StringBuffer();
      for (var i = 0; i < lines.length; i += 100) {
        final chunk = lines.sublist(i, i + 100 > lines.length ? lines.length : i + 100).join('\n');
        final n = await ollamaGen('Write detailed Markdown bullet notes (topics, definitions, examples, deadlines, questions) '
            'of this part of a lecture transcript. Output only the notes.\n\n$chunk');
        if (n != null) parts.writeln('$n\n');
      }
      out = await ollamaGen('$prompt\nThese are notes taken from consecutive parts of the recording, merge them:\n$parts');
    }
  } else if (ai == 'nvidia') {
    out = await nvidiaGen('$prompt\nTRANSCRIPT:\n$transcript');
  }
  if (out != null && out.trim().isNotEmpty) {
    File(p.join(dir, 'summary.md')).writeAsStringSync('<!-- forge-notes ai=$ai style=$style -->\n${out.trim()}\n');
    try {
      File(p.join(dir, '.merged')).deleteSync(); // new notes: the app adds them to the note again
    } catch (_) {}
    say('summary written ($ai)');
  } else {
    say('AI notes failed ($ai); transcript is still there');
  }
}

Future<void> cmdImport(List<String> args) async {
  String? note, file;
  var langs = defaultLangs();
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--lang' || args[i] == '--langs') {
      langs = parseLangs(args[++i]);
    } else if (note == null) {
      note = args[i];
    } else {
      file = args[i];
    }
  }
  if (note == null || file == null || !Directory(note).existsSync() || !File(file).existsSync()) {
    _die('usage: import <note-dir> <file>');
  }
  final dir = p.join(_abs(note), 'recordings', _stamp());
  Directory(dir).createSync(recursive: true);
  _openLog(dir);
  _status(dir, 'converting');
  File(p.join(dir, 'meta')).writeAsStringSync('mode=import\n${_langMeta(langs)}source=${p.basename(file)}\n');
  final probe = await Process.run(ffprobe ?? _die('ffprobe not found'),
      ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=codec_type', '-of', 'csv=p=0', file]);
  if ('${probe.stdout}'.contains('video')) {
    final out = p.join(dir, 'screen.mp4');
    if ((await _ff(['-i', file, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '28', '-c:a', 'aac', '-b:a', '96k', out])).exitCode != 0) {
      await _ff(['-i', file, '-c', 'copy', out]);
    }
  } else {
    await _ff(['-i', file, '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'libopus', '-b:a', '32k', p.join(dir, 'audio.opus')]);
  }
  final media = mediaOf(dir) ?? _die('could not read $file');
  File(p.join(dir, 'meta')).writeAsStringSync('length=${(await _duration(media))?.floor() ?? 0}\n', mode: FileMode.append);
  await cmdProcess(dir);
}

const usage = '''forge-notes-rec — the recording/transcription engine behind Forge Notes.

  forge-notes-rec start <note-dir> [--screen] [--mic] [--langs ml,ta,en]
                                         languages spoken (one, several, or auto)
  forge-notes-rec start <note-dir> --region x,y,w,h [--mic] [--langs ...]
                                         Windows: films only that box (the live
                                         captions) with the sound; afterwards the
                                         captions are read into who said what
  forge-notes-rec quick [--screen]       new note "Recording · <date>" + start
  forge-notes-rec pause | resume | toggle-pause | stop
  forge-notes-rec toggle                 stop if recording, else quick
  forge-notes-rec status                 key=value lines (state=idle|recording|paused ...)
  forge-notes-rec process <rec-dir> [--whisper]
                                         transcribe + AI notes (run by stop); Teams
                                         captions are used if the recording has them,
                                         unless --whisper
  forge-notes-rec captions-dump [file]   Windows: how Teams looks to UI Automation
  forge-notes-rec summarize <rec-dir>    redo only the AI notes
  forge-notes-rec import <note-dir> <audio-or-video-file> [--langs ml,ta,en]
  forge-notes-rec doctor                 what is available (key=value)
  forge-notes-rec setup [--langs ml,ta]  download the speech models (and the
                                         Malayalam/Tamil ones if those are spoken)
  forge-notes-rec local-ai [install [model] [--status file]]
                                         the local AI model that fits this computer;
                                         install: Ollama (Windows) + the model (the
                                         Windows installer runs it)''';

Future<int> runEngine(List<String> argv) async {
  Directory(stateDir).createSync(recursive: true);
  final cmd = argv.isEmpty ? '' : argv.first;
  final rest = argv.skip(1).toList();
  try {
    switch (cmd) {
      case 'start':
        await cmdStart(rest);
      case 'quick':
        await cmdQuick(rest);
      case 'pause':
        await cmdPause();
      case 'resume':
        await cmdResume();
      case 'toggle-pause':
        await (st('state') == 'paused' ? cmdResume() : cmdPause());
      case 'stop':
        await cmdStop();
      case 'toggle':
        await (await active() || await stale() ? cmdStop() : cmdQuick(const []));
      case 'recover':
        if (await stale()) await finalizeStale();
      case 'status':
        await cmdStatus();
      case 'process':
        if (rest.isEmpty) _die('usage: process <rec-dir>');
        quiet = true; // started detached, without a console
        _openLog(_abs(rest.first));
        await cmdProcess(rest.first, forceWhisper: rest.contains('--whisper'));
      case 'summarize':
        if (rest.isEmpty) _die('usage: summarize <rec-dir>');
        final d = _abs(rest.first);
        _openLog(d, append: true);
        await summarize(d);
        _status(d, 'done');
      case 'import':
        await cmdImport(rest);
      case 'doctor':
        await cmdDoctor();
      case 'setup':
        await cmdSetup(rest);
      case 'captions-dump':
        await cmdCaptionsDump(rest);
      case 'local-ai':
        await cmdLocalAi(rest);
      default:
        out(usage, err: true);
        return 1;
    }
    return 0;
  } catch (e, s) {
    final msg = e is Die ? e.message : '$e';
    out('error: $msg', err: true);
    if (e is! Die) out('$s', err: true);
    _log?.writeln('error: $msg');
    if (_procDir != null) {
      try {
        _status(_procDir!, 'failed');
      } catch (_) {}
    }
    return 1;
  } finally {
    await _log?.flush();
    await _log?.close();
  }
}
