// The speech models: which there are, where they are looked for, and the
// download, only ever started by the user and checked before use.
import 'dart:io';

import 'config.dart';

class Model {
  const Model(this.id, this.name, this.note, this.file, this.bytes, this.sha256, this.url, this.vramMb);

  final String id, name, note, file, sha256, url;
  final int bytes;

  /// Graphics memory it needs, about.
  final int vramMb;

  String get size => '${(bytes / 1000000).round()} MB';
}

// Fixed revisions, so the checksums stay true.
const _whisper = 'https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1';
const _vad = 'https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b';

const base = Model('base', 'Base', 'Quickest, more mistakes', 'ggml-base-q5_1.bin', 59707625,
    '422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898', '$_whisper/ggml-base-q5_1.bin', 400);
const small = Model('small', 'Small', 'Good, also without a graphics card', 'ggml-small-q5_1.bin', 190085487,
    'ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb', '$_whisper/ggml-small-q5_1.bin', 800);
const turbo = Model('turbo', 'Large turbo', 'Best; wants a graphics card', 'ggml-large-v3-turbo-q5_0.bin', 574041195,
    '394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2', '$_whisper/ggml-large-v3-turbo-q5_0.bin', 1200);

/// Finds where the voice is, so silence isn't turned into words.
const vadModel = Model('vad', 'Voice finder', '', 'ggml-silero-v5.1.2.bin', 885098,
    '29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf', '$_vad/ggml-silero-v5.1.2.bin', 0);

const models = [base, small, turbo];

String get ownModels => '$dataHome/bellows/models';

/// Where models are looked for; Etch' are used rather than fetched twice.
List<String> get modelFolders {
  final only = Platform.environment['BELLOWS_MODELS'];
  if (only != null && only.isNotEmpty) return [only];
  return [
    ownModels,
    '/usr/share/bellows/models',
    '$dataHome/etch/models',
    '/usr/share/etch/models',
    // Where they were when Etch was Forge Notes.
    '$dataHome/forge-notes/models',
    '/usr/share/forge-notes/models',
    '$dataHome/classnotes/models',
  ];
}

String? findModel(Model m) {
  for (final dir in modelFolders) {
    final f = File('$dir/${m.file}');
    if (f.existsSync() && f.lengthSync() > 0) return f.path;
  }
  return null;
}

/// The model to use: the chosen one if it is there, else the best of what is
/// for a graphics card ([gpu]) or for the processor.
Model? pickModel(String wanted, {required bool gpu, required bool Function(Model) have}) {
  for (final m in models) {
    if (m.id == wanted && have(m)) return m;
  }
  for (final m in gpu ? const [turbo, small, base] : const [small, base, turbo]) {
    if (have(m)) return m;
  }
  return null;
}

/// Fetches [m] into [dir]; [progress] gets 0..1. Throws unless the file
/// arrives whole and with the right checksum.
Future<void> download(Model m, String dir, void Function(double) progress, {HttpClient? client}) async {
  await Directory(dir).create(recursive: true);
  final part = File('$dir/${m.file}.part');
  final http = client ?? HttpClient();
  try {
    final request = await http.getUrl(Uri.parse(m.url));
    final response = await request.close();
    if (response.statusCode != 200) throw HttpException('the server said ${response.statusCode}');
    final out = part.openWrite();
    var got = 0, told = 0.0;
    try {
      await for (final chunk in response) {
        got += chunk.length;
        if (got > m.bytes) throw const HttpException('the file is bigger than it should be');
        out.add(chunk);
        if (got / m.bytes - told >= 0.005 || got == m.bytes) progress(told = got / m.bytes);
      }
    } finally {
      await out.close();
    }
    final sum = await Process.run('sha256sum', [part.path]);
    if (sum.exitCode != 0 || !(sum.stdout as String).startsWith(m.sha256)) {
      throw const FileSystemException('the file failed its checksum');
    }
    await part.rename('$dir/${m.file}');
  } finally {
    http.close(force: true);
    if (part.existsSync()) part.deleteSync();
  }
}
