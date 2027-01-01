// Draws every slide of the templates with Foundry's own engine, beside the
// design's, and makes the small pictures the start screen shows.
//
//   FOUNDRY_ENGINE=build/linux/x64/release/bundle/foundry-engine \
//     dart run tool/templates/proof.dart [--arial] [--design templates.html] [id…]
//
// Pictures go to target/pictures; assets/templates/<id>.png is each first
// slide. --arial draws with every font of the templates taken for Arial, as a
// computer without them might, into target/pictures/arial. The shipped fonts
// must be where the engine looks: installed, or in $HOME/.local/share/fonts.
import 'dart:io';

import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import '../coverage.dart';
import 'all.dart';
import 'shots.dart';

Future<void> main(List<String> args) async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final arial = args.contains('--arial');
  final at = args.indexOf('--design');
  final design = at < 0 ? null : args[at + 1];
  final only = [for (final (i, a) in args.indexed) if (!a.startsWith('--') && (at < 0 || i != at + 1)) a];
  final pictures = Directory('target/pictures${arial ? '/arial' : ''}')..createSync(recursive: true);
  for (final (n, id) in designs.keys.indexed) {
    if (only.isNotEmpty && !only.contains(id)) continue;
    final work = Directory.systemTemp.createTempSync('templates-');
    var bytes = File('templates/$id.pptx').readAsBytesSync();
    if (arial) {
      final zip = Zip.read(bytes)!;
      for (final part in zip.names.toList().where((p) => p.endsWith('.xml'))) {
        zip.write(part, zip.text(part)!.replaceAll(RegExp('typeface="(${[jakarta, grotesk, serif, anton, mono, fredoka].join('|')})"'), 'typeface="Arial"'));
      }
      bytes = zip.bytes();
    }
    File('${work.path}/in.pptx').writeAsBytesSync(bytes);
    final doc = await Doc.open('in.pptx', 'pptx', dir: work);
    await doc.wait(1500);
    final pdf = await doc.save('pdf');
    _run('pdftoppm', ['-png', '-scale-to-x', '800', '-scale-to-y', '450', pdf.path, '${pictures.path}/$id']);
    if (!arial) {
      Directory('assets/templates').createSync(recursive: true);
      _run('pdftoppm', ['-png', '-singlefile', '-f', '1', '-scale-to-x', '320', '-scale-to-y', '180', pdf.path, 'assets/templates/$id']);
    }
    await doc.close();
    work.createSync();
    final slides = (pictures.listSync().map((f) => f.path).where((f) => RegExp('/$id-\\d+\\.png\$').hasMatch(f)).toList()..sort());
    if (design != null && !arial) {
      // The design's cover, points, chart and closing slide; ours beside them.
      final pairs = <String>[];
      await shoot(design, n, '${pictures.path}/design-$id');
      for (var k = 0; k < 4; k++) {
        pairs.addAll(['${pictures.path}/design-$id-${k + 1}.png', slides[const [0, 1, 2, 5][k]]]);
      }
      _run('magick', ['montage', '-label', '', ...pairs, '-tile', '2x', '-geometry', '800x450+6+6', '-background', '#808080', '${pictures.path}/compare-$id.png']);
    }
    // All our slides on one sheet.
    _run('magick', ['montage', '-label', '', ...slides, '-tile', '2x', '-geometry', '800x450+6+6', '-background', '#808080', '${pictures.path}/all-$id.png']);
    work.deleteSync(recursive: true);
    print('$id: ${slides.length} slides');
  }
  exit(0);
}

void _run(String program, List<String> args) {
  final r = Process.runSync(program, args);
  if (r.exitCode != 0) throw StateError('$program: ${r.stderr}');
}
