// A local AI model for the notes, for computers without Claude Code: picks a
// model that fits this computer, installs Ollama if needed (Windows; on Linux
// Forge OS ships it) and downloads the model. Pure dart:io, so both the app
// and the engine (forge-notes-rec local-ai) use it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'paths.dart';

final Map<String, String> _env = Platform.environment;

final String ollamaHost = () {
  var h = _env['OLLAMA_HOST'] ?? '127.0.0.1:11434';
  if (!h.contains('://')) h = 'http://$h';
  return h.replaceFirst('0.0.0.0', '127.0.0.1').replaceFirst(RegExp(r'/+$'), '');
}();

/// One call to Ollama's API; the decoded JSON, or null if it failed.
Future<Object?> ollamaApi(String method, String path, {Object? body, int timeout = 10}) async {
  final c = HttpClient()..connectionTimeout = Duration(seconds: timeout < 5 ? timeout : 5);
  try {
    final rq = await c.openUrl(method, Uri.parse('$ollamaHost$path')).timeout(Duration(seconds: timeout));
    if (body != null) {
      rq.headers.contentType = ContentType.json;
      rq.write(jsonEncode(body));
    }
    final rs = await rq.close().timeout(Duration(seconds: timeout));
    final text = await rs.transform(utf8.decoder).join().timeout(Duration(seconds: timeout));
    if (rs.statusCode != 200) return null;
    return jsonDecode(text);
  } catch (_) {
    return null;
  } finally {
    c.close(force: true);
  }
}

Future<bool> ollamaUp() async => await ollamaApi('GET', '/api/version', timeout: 2) != null;

/// How Ollama names a model: "qwen3" is "qwen3:latest".
String fullModelName(String m) => m.split('/').last.contains(':') ? m : '$m:latest';

const defaultLocalModel = 'qwen3:4b';

/// The model AI notes use: Settings' "Local model", else (Linux) Forge Mind's,
/// else qwen3:4b.
String localModel() {
  final env = _env['FORGE_MIND_MODEL'];
  if (env != null && env.isNotEmpty) return env;
  var model = readKv(File(configFile))['ollama_model'] ?? '';
  if (model.isEmpty && !isWin) {
    for (final f in [p.join(_env['XDG_CONFIG_HOME'] ?? p.join(home, '.config'), 'forge', 'mind.conf'), '/etc/forge/mind.conf']) {
      model = readKv(File(f))['model'] ?? '';
      if (model.isNotEmpty) break;
    }
  }
  return model.isEmpty ? defaultLocalModel : model;
}

/// NVIDIA's OpenAI-compatible endpoint (build.nvidia.com keys, nvapi-...).
const nvidiaUrl = 'https://integrate.api.nvidia.com/v1/chat/completions';
const defaultNvidiaModel = 'nvidia/nemotron-3.5-lightning-30b-a3b';
const nvidiaModelsUrl = 'https://integrate.api.nvidia.com/v1/models';

/// NVIDIA model name from config or default.
String nvidiaModel() {
  final env = _env['FORGE_NVIDIA_MODEL'];
  if (env != null && env.isNotEmpty) return env;
  final model = readKv(File(configFile))['nvidia_model'] ?? '';
  return model.isEmpty ? defaultNvidiaModel : model;
}

/// Models that are not chat models — listing them in a chat picker only
/// produces 404s at generation time. (The /v1/models list carries no
/// capability flag we can rely on, so this is a name heuristic.)
final _nvidiaNonChat = RegExp(r'(embed|clip|safety|guard|pii|detector|decider)', caseSensitive: false);

/// The models this NVIDIA key can use, from the live /v1/models list (all of
/// them free on the hosted endpoint). Throws [AiSetupError] when the key is
/// missing or the endpoint refuses/fails; non-chat models are filtered out.
Future<List<String>> nvidiaModels() async {
  final key = nvidiaApiKey();
  if (key == null || key.isEmpty) throw AiSetupError('No NVIDIA API key set — add one below first.');
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final rq = await c.getUrl(Uri.parse(nvidiaModelsUrl));
    rq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
    rq.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final rs = await rq.close().timeout(const Duration(seconds: 20));
    final text = await rs.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
    if (rs.statusCode != 200) {
      final body = text.length > 300 ? text.substring(0, 300) : text;
      throw AiSetupError('Could not list models (HTTP ${rs.statusCode}): $body');
    }
    final decoded = jsonDecode(text);
    final data = decoded is Map ? decoded['data'] : null;
    final ids = <String>[
      for (final m in (data is List ? data : const []))
        if (m is Map && m['id'] is String) m['id'] as String,
    ].where((id) => !_nvidiaNonChat.hasMatch(id)).toList()
      ..sort();
    return ids;
  } on AiSetupError {
    rethrow;
  } catch (e) {
    throw AiSetupError('Could not list models: $e');
  } finally {
    c.close(force: true);
  }
}

/// The models Ollama has, or null if it isn't running.
Future<List<String>?> ollamaModels() async {
  final r = await ollamaApi('GET', '/api/tags', timeout: 3);
  if (r is! Map) return null;
  return [for (final m in (r['models'] as List? ?? [])) '${(m as Map)['name']}'];
}

/// Whether AI notes can run on this computer now: Ollama is up and has the model.
Future<bool> localModelReady() async {
  final have = await ollamaModels();
  return have != null && have.contains(fullModelName(localModel()));
}

/// The ollama program, or null.
String? findOllama() {
  final w = which('ollama');
  if (w != null) return w;
  if (isWin) {
    final f = p.join(_env['LOCALAPPDATA'] ?? p.join(home, 'AppData', 'Local'), 'Programs', 'Ollama', 'ollama.exe');
    if (File(f).existsSync()) return f;
  }
  return null;
}

// ---------------- what this computer can run ----------------

class Device {
  const Device({required this.ramMb, required this.vramMb, this.gpu = ''});
  final int ramMb;

  /// Memory of the biggest graphics card with its own memory (0: none).
  final int vramMb;
  final String gpu;

  double get ramGb => ramMb / 1024;
  double get vramGb => vramMb / 1024;
}

class ModelChoice {
  const ModelChoice(this.model, this.downloadGb, this.why);
  final String model;
  final double downloadGb;

  /// "your NVIDIA GeForce RTX 3070 (8 GB)", "this computer's 16 GB of memory".
  final String why;
}

String _gb(double g) => '${g.round()} GB';

/// 1.9 GB, 46 MB.
String sizeText(num bytes) => bytes >= 1e9 ? '${(bytes / 1e9).toStringAsFixed(1)} GB' : '${(bytes / 1e6).ceil()} MB';

/// The biggest model that fits. A model needs its size plus ~2.5 GB for the
/// context of a long transcript; one that runs on the graphics card is many
/// times faster than on the processor, so the card decides when it has
/// enough memory, else the RAM does (and the processor runs it). Null when
/// the computer has too little memory for one to be useful.
ModelChoice? recommendModel(Device d) {
  final card = d.gpu.isEmpty ? 'your graphics card (${_gb(d.vramGb)})' : 'your ${d.gpu} (${_gb(d.vramGb)})';
  if (d.vramGb >= 15.5) return ModelChoice('qwen3:14b', 9.2, card);
  if (d.vramGb >= 7.5) return ModelChoice('qwen3:8b', 5.2, card);
  if (d.vramGb >= 3.5) return ModelChoice('qwen3:4b', 2.4, card);
  final ram = "this computer's ${_gb(d.ramGb)} of memory";
  if (d.ramGb >= 15) return ModelChoice('qwen3:4b', 2.4, ram);
  if (d.ramGb >= 7) return ModelChoice('qwen3:1.7b', 1.3, ram);
  return null;
}

Future<Device>? _device;

/// This computer's memory and graphics card (worked out once).
Future<Device> detectDevice() => _device ??= _detect();

Future<Device> _detect() async {
  var ram = 0, vram = 0;
  var gpu = '';
  void card(int mb, String name) {
    if (mb > vram) {
      vram = mb;
      gpu = name.trim();
    }
  }

  if (isWin) {
    // The registry has each card's real memory (WMI's AdapterRAM stops at 4 GB).
    const ps = r'''
$ErrorActionPreference = 'SilentlyContinue'
"ram=" + (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0*' | ForEach-Object {
  $m = $_.'HardwareInformation.qwMemorySize'
  if ($m -is [byte[]]) { $m = [BitConverter]::ToInt64($m, 0) }
  if ($m) { "gpu=" + [int64]$m + "|" + $_.DriverDesc }
}''';
    try {
      final r = await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-Command', '[Console]::OutputEncoding = [Text.Encoding]::UTF8; $ps'],
          stdoutEncoding: utf8);
      for (final l in '${r.stdout}'.split('\n')) {
        final t = l.trim();
        if (t.startsWith('ram=')) ram = (int.tryParse(t.substring(4)) ?? 0) ~/ (1 << 20);
        if (t.startsWith('gpu=')) {
          final i = t.indexOf('|');
          if (i > 4) card((int.tryParse(t.substring(4, i)) ?? 0) ~/ (1 << 20), t.substring(i + 1));
        }
      }
    } catch (_) {}
  } else {
    try {
      final m = RegExp(r'MemTotal:\s+(\d+)').firstMatch(File('/proc/meminfo').readAsStringSync());
      if (m != null) ram = int.parse(m.group(1)!) ~/ 1024;
    } catch (_) {}
    // AMD cards say how much memory they have here (an APU's is a small carve-out).
    try {
      for (final e in Directory('/sys/class/drm').listSync()) {
        final f = File(p.join(e.path, 'device', 'mem_info_vram_total'));
        if (!RegExp(r'card\d+$').hasMatch(e.path) || !f.existsSync()) continue;
        final name = File(p.join(e.path, 'device', 'product_name'));
        card((int.tryParse(f.readAsStringSync().trim()) ?? 0) ~/ (1 << 20),
            name.existsSync() ? name.readAsStringSync() : 'AMD graphics card');
      }
    } catch (_) {}
  }
  // NVIDIA, both systems.
  try {
    final r = await Process.run('nvidia-smi', ['--query-gpu=memory.total,name', '--format=csv,noheader,nounits']);
    if (r.exitCode == 0) {
      for (final l in '${r.stdout}'.split('\n')) {
        final i = l.indexOf(',');
        if (i > 0) card(int.tryParse(l.substring(0, i).trim()) ?? 0, l.substring(i + 1));
      }
    }
  } catch (_) {}
  return Device(ramMb: ram, vramMb: vram, gpu: gpu);
}

// ---------------- installing ----------------

class AiStep {
  const AiStep(this.text, [this.fraction]);
  final String text;

  /// 0..1 while downloading, else null.
  final double? fraction;
}

class AiSetupError implements Exception {
  AiSetupError(this.message);
  final String message;
  @override
  String toString() => message;
}

const ollamaWinSetupUrl = 'https://ollama.com/download/OllamaSetup.exe';

/// What installing needs first, for the app to say: 'install' (Windows:
/// download Ollama too), 'start' (installed, not running), '' (running), or
/// the commands to install it on Linux.
Future<String> ollamaNeeds() async {
  if (await ollamaUp()) return '';
  if (findOllama() != null) return 'start';
  return isWin ? 'install' : 'sudo pacman -S ollama ollama-vulkan\nsudo systemctl enable --now ollama';
}

/// Gets [model] ready: installs Ollama (Windows), starts it, downloads the
/// model, and makes it the one AI notes use. Throws [AiSetupError].
Stream<AiStep> installLocalAi(String model) async* {
  if (!await ollamaUp()) {
    var exe = findOllama();
    if (exe == null) {
      if (!isWin) {
        throw AiSetupError("Ollama isn't installed. Install it with:\n${await ollamaNeeds()}");
      }
      yield* _installOllamaWindows();
      exe = findOllama() ?? (throw AiSetupError("Ollama didn't install. Install it from ollama.com and try again."));
    }
    yield const AiStep('Starting Ollama…');
    await _startOllama(exe);
  }
  yield* pullModel(model);
  final c = readKv(File(configFile));
  saveConfig({
    'ollama_model': model,
    // Claude was asked for but isn't installed, or AI notes were off: use this.
    if (c['ai'] == 'claude' || c['ai'] == 'none') 'ai': 'auto',
  });
  yield const AiStep('Ready');
}

/// Sets these keys in the settings file, keeping the rest.
void saveConfig(Map<String, String> set) {
  final f = File(configFile)..parent.createSync(recursive: true);
  final lines = f.existsSync() ? f.readAsLinesSync() : <String>['# Forge Notes settings (also read by forge-notes-rec)'];
  final left = Map.of(set);
  final out = [
    for (final l in lines)
      if (l.indexOf('=') case final i when i > 0 && !l.startsWith('#') && left.containsKey(l.substring(0, i).trim()))
        '${l.substring(0, i).trim()}=${left.remove(l.substring(0, i).trim())}'
      else
        l,
    for (final e in left.entries) '${e.key}=${e.value}',
  ];
  f.writeAsStringSync('${out.join('\n')}\n');
}

Stream<AiStep> _installOllamaWindows() async* {
  final setup = File(p.join(Directory.systemTemp.path, 'OllamaSetup-forge-notes.exe'));
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    yield const AiStep('Downloading Ollama…');
    final rs = await (await c.getUrl(Uri.parse(ollamaWinSetupUrl))).close();
    if (rs.statusCode != 200) throw AiSetupError('Ollama download failed (HTTP ${rs.statusCode}).');
    final total = rs.contentLength;
    final sink = setup.openWrite();
    var got = 0, shown = -1;
    try {
      await for (final chunk in rs.timeout(const Duration(minutes: 2))) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0 && got * 100 ~/ total != shown) {
          shown = got * 100 ~/ total;
          yield AiStep('Downloading Ollama (${sizeText(total)})', got / total);
        }
      }
    } finally {
      await sink.close();
    }
    if (total > 0 && got != total) throw AiSetupError('Ollama download was cut off. Try again.');
  } on AiSetupError {
    rethrow;
  } catch (e) {
    throw AiSetupError('Ollama download failed. Check your connection and try again.');
  } finally {
    c.close(force: true);
  }
  yield const AiStep('Installing Ollama…');
  // Per-user (no admin); it starts Ollama when it is done.
  final r = await Process.run(setup.path, ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-']);
  try {
    setup.deleteSync();
  } catch (_) {}
  if (r.exitCode != 0) throw AiSetupError('Ollama setup failed (exit code ${r.exitCode}).');
}

Future<void> _startOllama(String exe) async {
  if (!await _waitUp(const Duration(seconds: 3))) {
    if (isWin) {
      // The tray app (it also starts with Windows), else the server alone.
      final app = File(p.join(p.dirname(exe), 'ollama app.exe'));
      await Process.start(app.existsSync() ? app.path : exe, app.existsSync() ? [] : ['serve'], mode: ProcessStartMode.detached);
    } else if (['/etc/systemd/system/ollama.service', '/usr/lib/systemd/system/ollama.service'].any((f) => File(f).existsSync())) {
      // Forge OS runs Ollama as a system service (it keeps the models in
      // /var/lib/ollama); starting it may ask for your password.
      await Process.run('systemctl', ['start', 'ollama.service']);
    } else {
      final log = File(p.join(dataDir, 'ollama.log'))..parent.createSync(recursive: true);
      await Process.start('sh', ['-c', r'exec "$0" serve >>"$1" 2>&1', exe, log.path], mode: ProcessStartMode.detached);
    }
  }
  if (!await _waitUp(const Duration(seconds: 60))) {
    throw AiSetupError(isWin
        ? "Ollama didn't start. Open Ollama from the Start menu and try again."
        : "Ollama didn't start. Start it with:\nsudo systemctl enable --now ollama");
  }
}

Future<bool> _waitUp(Duration d) async {
  final until = DateTime.now().add(d);
  while (true) {
    if (await ollamaUp()) return true;
    if (DateTime.now().isAfter(until)) return false;
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

/// Downloads [model] into Ollama (an interrupted download resumes).
Stream<AiStep> pullModel(String model) async* {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  final label = 'Downloading $model';
  yield AiStep(label);
  try {
    final rq = await c.postUrl(Uri.parse('$ollamaHost/api/pull'));
    rq.headers.contentType = ContentType.json;
    rq.write(jsonEncode({'model': model, 'stream': true}));
    final rs = await rq.close();
    final progress = PullProgress();
    var shown = -1;
    // Ollama reports every half second or so; minutes of silence means it is stuck.
    await for (final line in rs.transform(utf8.decoder).transform(const LineSplitter()).timeout(const Duration(minutes: 3))) {
      if (line.trim().isEmpty) continue;
      final ev = jsonDecode(line);
      if (ev is! Map) continue;
      final err = progress.add(ev);
      if (err != null) throw AiSetupError(err.contains('not exist') || err.contains('not found') ? 'Ollama has no model called $model.' : 'Download failed: $err');
      final pct = (progress.fraction * 100).floor();
      if (progress.total > 0 && pct != shown) {
        shown = pct;
        yield AiStep('$label (${sizeText(progress.total)})', progress.fraction);
      }
    }
    if (!progress.done) throw AiSetupError('Download of $model stopped. Try again (it picks up where it stopped).');
  } on AiSetupError {
    rethrow;
  } catch (e) {
    throw AiSetupError('Download failed. Check your connection and try again.');
  } finally {
    c.close(force: true);
  }
}

/// Sums Ollama's pull events (one total/completed per file of the model).
class PullProgress {
  final _total = <String, int>{};
  final _done = <String, int>{};
  bool done = false;

  int get total => _total.values.fold(0, (a, b) => a + b);
  double get fraction => total == 0 ? 0 : (_done.values.fold(0, (a, b) => a + b) / total).clamp(0, 1);

  /// Takes one event; returns its error, if it is one.
  String? add(Map ev) {
    if (ev['error'] != null) return '${ev['error']}';
    final d = ev['digest'];
    if (d is String && ev['total'] is int) {
      _total[d] = ev['total'] as int;
      _done[d] = (ev['completed'] as int?) ?? _done[d] ?? 0;
    }
    if (ev['status'] == 'success') done = true;
    return null;
  }
}
