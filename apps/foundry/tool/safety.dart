// What a hostile file can do, tried with real engines:
//   FOUNDRY_ENGINE=build/proto/foundry-engine dart run tool/safety.dart
// Each thing is done boxed as the app does it, and where it can be, once more
// with the box and our settings off, to show the test file really does it.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:foundry/doc/files.dart';
import 'package:foundry/engine/engine.dart';

import 'coverage.dart';
import 'vba.dart';

var failed = false;
void check(String what, bool ok) {
  print('${ok ? 'ok  ' : 'FAIL'} $what');
  failed |= !ok;
}

final temps = <Directory>[];
Directory temp() {
  final d = Directory.systemTemp.createTempSync('foundry-safe-');
  temps.add(d);
  return d;
}

int crc32(List<int> data) {
  var c = 0xffffffff;
  for (final b in data) {
    c ^= b;
    for (var i = 0; i < 8; i++) {
      c = c.isOdd ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
  }
  return c ^ 0xffffffff;
}

/// A zip of [files], in order and unpacked (an OpenDocument file names its
/// type first). `bsdtar`'s are not read by LibreOffice.
File zip(String name, Map<String, String> files) {
  final out = BytesBuilder(), list = BytesBuilder();
  Uint8List le(List<(int, int)> fields) {
    final b = BytesBuilder();
    for (final (size, v) in fields) {
      for (var i = 0; i < size; i++) {
        b.addByte((v >> (8 * i)) & 0xff);
      }
    }
    return b.takeBytes();
  }

  for (final e in files.entries) {
    final path = utf8.encode(e.key), data = utf8.encode(e.value);
    final at = out.length;
    final common = [(2, 20), (2, 0), (2, 0), (2, 0), (2, 0x21), (4, crc32(data)), (4, data.length), (4, data.length), (2, path.length), (2, 0)];
    out
      ..add(le([(4, 0x04034b50), ...common]))
      ..add(path)
      ..add(data);
    list
      ..add(le([(4, 0x02014b50), (2, 20), ...common, (2, 0), (2, 0), (2, 0), (4, 0), (4, at)]))
      ..add(path);
  }
  final start = out.length, central = list.takeBytes();
  out
    ..add(central)
    ..add(le([(4, 0x06054b50), (2, 0), (2, 0), (2, files.length), (2, files.length), (4, central.length), (4, start), (2, 0)]));
  return File('${temp().path}/$name')..writeAsBytesSync(out.takeBytes());
}

const ns = 'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
    'xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" '
    'xmlns:script="urn:oasis:names:tc:opendocument:xmlns:script:1.0" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:dom="http://www.w3.org/2001/xml-events" xmlns:ooo="http://openoffice.org/2004/office"';

File odt(String name, String body, {String scripts = '', Map<String, String> extra = const {}}) => zip(name, {
      'mimetype': 'application/vnd.oasis.opendocument.text',
      'content.xml': '<?xml version="1.0" encoding="UTF-8"?><office:document-content $ns office:version="1.3">$scripts<office:body><office:text>$body</office:text></office:body></office:document-content>',
      ...extra,
      'META-INF/manifest.xml': '<?xml version="1.0" encoding="UTF-8"?><manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3">'
          '<manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/>'
          '<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>'
          '${extra.isEmpty ? '' : '<manifest:file-entry manifest:full-path="Basic/" manifest:media-type=""/><manifest:file-entry manifest:full-path="Basic/Standard/" manifest:media-type=""/>'}'
          '${[for (final k in extra.keys) '<manifest:file-entry manifest:full-path="$k" manifest:media-type="text/xml"/>'].join()}'
          '</manifest:manifest>',
    });

/// A document whose opening runs a macro that replaces its text.
File macroFile() => odt('macro.odt', '<text:p>untouched</text:p>',
    scripts: '<office:scripts><office:event-listeners><script:event-listener script:language="ooo:script" script:event-name="dom:load" '
        'xlink:href="vnd.sun.star.script:Standard.Module1.Main?language=Basic&amp;location=document" xlink:type="simple"/></office:event-listeners></office:scripts>',
    extra: {
      'Basic/script-lc.xml': '<?xml version="1.0" encoding="UTF-8"?><library:libraries xmlns:library="http://openoffice.org/2000/library" xmlns:xlink="http://www.w3.org/1999/xlink"><library:library library:name="Standard" library:link="false"/></library:libraries>',
      'Basic/Standard/script-lb.xml': '<?xml version="1.0" encoding="UTF-8"?><library:library xmlns:library="http://openoffice.org/2000/library" library:name="Standard" library:readonly="false" library:passwordprotected="false"><library:element library:name="Module1"/></library:library>',
      'Basic/Standard/Module1.xml': '<?xml version="1.0" encoding="UTF-8"?><script:module xmlns:script="http://openoffice.org/2000/script" script:name="Module1" script:language="StarBasic">Sub Main\n  ThisComponent.getText().setString(&quot;MACRO_RAN&quot;)\n  ThisComponent.store()\n  StarDesktop.terminate()\nEnd Sub</script:module>',
    });

/// An OpenDocument file of [kind] whose opening writes a file at [marker].
File markerFile(String ext, String kind, String marker) {
  final type = 'application/vnd.oasis.opendocument.${switch (kind) { 'sheet' => 'spreadsheet', 'slides' => 'presentation', _ => 'text' }}';
  final body = switch (kind) {
    'sheet' => '<office:spreadsheet xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"><table:table table:name="S"><table:table-row><table:table-cell/></table:table-row></table:table></office:spreadsheet>',
    'slides' => '<office:presentation><draw:page draw:name="p"/></office:presentation>',
    _ => '<office:text><text:p>untouched</text:p></office:text>',
  };
  final code = 'Sub Main\n  Open &quot;file://$marker&quot; For Output As #1\n  Print #1, &quot;ran&quot;\n  Close #1\n  StarDesktop.terminate()\nEnd Sub';
  const basic = 'xmlns:library="http://openoffice.org/2000/library"';
  final parts = {
    'Basic/script-lc.xml': '<?xml version="1.0" encoding="UTF-8"?><library:libraries $basic xmlns:xlink="http://www.w3.org/1999/xlink"><library:library library:name="Standard" library:link="false"/></library:libraries>',
    'Basic/Standard/script-lb.xml': '<?xml version="1.0" encoding="UTF-8"?><library:library $basic library:name="Standard" library:readonly="false" library:passwordprotected="false"><library:element library:name="Module1"/></library:library>',
    'Basic/Standard/Module1.xml': '<?xml version="1.0" encoding="UTF-8"?><script:module xmlns:script="http://openoffice.org/2000/script" script:name="Module1" script:language="StarBasic">$code</script:module>',
  };
  return zip('marker.$ext', {
    'mimetype': type,
    'content.xml': '<?xml version="1.0" encoding="UTF-8"?><office:document-content $ns office:version="1.3"><office:scripts><office:event-listeners><script:event-listener script:language="ooo:script" script:event-name="dom:load" '
        'xlink:href="vnd.sun.star.script:Standard.Module1.Main?language=Basic&amp;location=document" xlink:type="simple"/></office:event-listeners></office:scripts><office:body>$body</office:body></office:document-content>',
    ...parts,
    'META-INF/manifest.xml': '<?xml version="1.0" encoding="UTF-8"?><manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3">'
        '<manifest:file-entry manifest:full-path="/" manifest:media-type="$type"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>'
        '${[for (final k in parts.keys) '<manifest:file-entry manifest:full-path="$k" manifest:media-type="text/xml"/>'].join()}</manifest:manifest>',
  });
}

/// Settings that let everything through, for the other side of each test.
void permissive(Directory work) {
  File('${work.path}/profile/user/registrymodifications.xcu')
    ..createSync(recursive: true)
    ..writeAsStringSync('<?xml version="1.0" encoding="UTF-8"?>\n<oor:items xmlns:oor="http://openoffice.org/2001/registry">\n'
        '${[
      for (final (path, prop, value) in [
        ('/org.openoffice.Office.Common/Security/Scripting', 'MacroSecurityLevel', '0'),
        ('/org.openoffice.Office.Common/Security/Scripting', 'DisableMacrosExecution', 'false'),
        ('/org.openoffice.Office.Common/Security/Scripting', 'BlockUntrustedRefererLinks', 'false'),
        ('/org.openoffice.Office.Writer/Content/Update', 'Link', '2'),
        ('/org.openoffice.Office.Calc/Content/Update', 'Link', '0'),
      ])
        '<item oor:path="$path"><prop oor:name="$prop" oor:op="fuse"><value>$value</value></prop></item>'
    ].join('\n')}\n</oor:items>\n');
}

/// The plain `soffice` with everything allowed: the proof that a test file
/// does do what it is meant to. [convert] writes it as PDF; without, it is
/// opened as from the command line and left until it quits (or 20 s). Returns
/// the text of the file afterwards.
Future<String> control(File file, {bool convert = false}) async {
  final work = temp();
  permissive(work);
  final ext = file.path.split('.').last;
  final copy = file.copySync('${work.path}/in.$ext');
  final p = await Process.start(
      '/usr/bin/soffice',
      ['-env:UserInstallation=file://${work.path}/profile', '--headless', if (convert) ...['--convert-to', 'pdf', '--outdir', '${work.path}/out'], copy.path],
      environment: {'HOME': work.path});
  p.stdout.drain<void>();
  p.stderr.drain<void>();
  await p.exitCode.timeout(Duration(seconds: convert ? 90 : 20), onTimeout: () {
    p.kill();
    return -1;
  });
  if (ext != 'odt') return '';
  return (Process.runSync('unzip', ['-p', copy.path, 'content.xml']).stdout as String).contains('MACRO_RAN') ? 'MACRO_RAN' : 'untouched';
}

/// The Basic a permissive soffice finds in [file].
Future<String> basicOf(File file) async {
  final work = temp();
  permissive(work);
  final to = file.path.endsWith('.xlsm') ? 'ods' : 'odt';
  final copy = file.copySync('${work.path}/in.${file.path.split('.').last}');
  await Process.run('/usr/bin/soffice', ['-env:UserInstallation=file://${work.path}/profile', '--headless', '--convert-to', to, '--outdir', '${work.path}/out', copy.path], environment: {'HOME': work.path});
  return (Process.runSync('unzip', ['-p', '${work.path}/out/in.$to', 'Basic/*/Module1.xml']).stdout as String);
}

/// Opens a copy of [file] and hands the engine to [then].
Future<T> opened<T>(EngineSpec s, File file, Future<T> Function(Engine, List<Map<String, Object?>>) then, {String password = ''}) async {
  final work = temp();
  final name = 'in.${file.path.split('.').last}';
  file.copySync('${work.path}/$name');
  final e = await Engine.start(s, work, name, password: password);
  final events = <Map<String, Object?>>[];
  final up = Completer<void>();
  e.events.listen((v) {
    events.add(v);
    if (const {'loaded', 'failed', 'exit'}.contains(v['ev']) && !up.isCompleted) up.complete();
  });
  await up.future.timeout(const Duration(seconds: 60));
  if (events.any((v) => v['ev'] == 'loaded')) {
    e.view(512 * 15, 0, 0, 1200, 900);
    await Future<void>.delayed(const Duration(seconds: 3));
  }
  final out = await then(e, events);
  await e.close();
  return out;
}

Future<String> words(Engine e) async {
  e.uno('.uno:SelectAll');
  return (await e.copy())['text/plain;charset=utf-8'] ?? '';
}

/// Every command line on the machine that holds [text].
List<String> commandLines(String text) => [
      for (final p in Directory('/proc').listSync())
        if (RegExp(r'/\d+$').hasMatch(p.path))
          () {
            try {
              return File('${p.path}/cmdline').readAsStringSync().replaceAll('\u0000', ' ');
            } catch (_) {
              return '';
            }
          }()
    ].where((l) => l.contains(text)).toList();

Future<void> main() async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final bare = EngineSpec(binary: spec.binary, boxed: false);

  // Passwords.
  const secret = 'hunter2-zebra';
  final d = await Doc.blank('docx');
  d.type('secret body');
  await d.wait(500);
  await d.engine.save('p.docx', 'docx', lockOptions('docx', secret));
  final locked = File('${d.dir.path}/p.docx').copySync('${temp().path}/p.docx');
  await d.close();
  check('a locked .docx is encrypted (not a readable zip)', locked.readAsBytesSync()[0] != 0x50);
  await opened(spec, locked, (e, events) async {
    check('without a password it asks for one', events.any((v) => v['ev'] == 'password') && !events.any((v) => v['ev'] == 'loaded'));
  });
  await opened(spec, locked, password: secret, (e, events) async {
    check('with it the text is there', (await words(e)).contains('secret body'));
    check('the password is on no command line', commandLines(secret).isEmpty);
    check('(the engine\'s own command line was readable)', commandLines('/foundry-engine').isNotEmpty);
  });

  // Macros.
  final macro = macroFile();
  final ran = await control(macro);
  check('control: with macros allowed it runs on opening (got "$ran")', ran == 'MACRO_RAN');
  const main = 'vnd.sun.star.script:Standard.Module1.Main?language=Basic&location=document';
  final outright = await opened(spec, macro, (e, _) async {
    e.uno(main);
    await Future<void>.delayed(const Duration(seconds: 3));
    return words(e);
  });
  check('asked outright to run it, the engine does not (got "${outright.trim()}")', outright.trim() == 'untouched');
  final boxed = await opened(spec, macro, (e, _) => words(e));
  check('a macro does not run when a file is opened (got "${boxed.trim()}")', boxed.trim() == 'untouched');
  final unboxed = await opened(bare, macro, (e, _) => words(e));
  check('our settings alone stop it too (got "${unboxed.trim()}")', unboxed.trim() == 'untouched');

  // A macro that leaves a file when the document is opened, in each kind of
  // document, before and after one of Foundry's own steps has been used.
  for (final (ext, kind) in [('odt', 'text'), ('ods', 'sheet'), ('odp', 'slides'), ('docm', 'text'), ('xlsm', 'sheet')]) {
    final marker = File('${temp().path}/marker');
    File make(String path) => ext.endsWith('m') ? macroOfficeFile('${temp().path}/marker.$ext', path) : markerFile(ext, kind, path);
    final bareFile = make(marker.path);
    if (ext.endsWith('m')) {
      // LibreOffice runs a VBA open macro only from its own window, which no
      // test here has: the control shows that the hand-made project is real,
      // its code read, not that it would have run.
      check('control: LibreOffice reads the .$ext VBA code', (await basicOf(bareFile)).contains('Print #1'));
    } else {
      await control(bareFile);
      check('control: the .$ext macro does write its file when allowed', marker.existsSync());
    }
    for (final (where, engine, path) in [('boxed', spec, '/work/marker'), ('unboxed', bare, marker.path)]) {
      if (marker.existsSync()) marker.deleteSync();
      final file = make(path);
      await opened(engine, file, (e, _) async {
        final left = where == 'boxed' ? File('${e.work.path}/marker') : marker;
        check('$where .$ext: opening it leaves no file', !left.existsSync());
        await e.api([
          {'call': ['doc', 'getCurrentController'], 'let': 'c'},
        ]);
        e.uno(switch (ext) {
          'docm' => 'vnd.sun.star.script:VBAProject.Module1.AutoOpen?language=Basic&location=document',
          'xlsm' => 'vnd.sun.star.script:VBAProject.Module1.Auto_Open?language=Basic&location=document',
          _ => main,
        });
        await Future<void>.delayed(const Duration(seconds: 2));
        check('$where .$ext: after our own step, asked outright, still none', !left.existsSync());
      });
    }
  }

  // Things outside.
  final asked = <String>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((r) {
    asked.add(r.uri.path);
    r.response
      ..headers.contentType = ContentType('image', 'png')
      ..add(png)
      ..close();
  });
  final base = 'http://127.0.0.1:${server.port}';
  final rels = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  final docx = zip('remote.docx', {
    '[Content_Types].xml': '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
    '_rels/.rels': '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$rels/officeDocument" Target="word/document.xml"/></Relationships>',
    'word/_rels/document.xml.rels': '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId9" Type="$rels/image" Target="$base/word.png" TargetMode="External"/></Relationships>',
    'word/document.xml': '<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="$rels" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body><w:p><w:r><w:drawing><wp:inline><wp:extent cx="900000" cy="900000"/><wp:docPr id="1" name="p"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="1" name="p"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:link="rId9"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="900000" cy="900000"/></a:xfrm><a:prstGeom prst="rect"/></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p></w:body></w:document>',
  });
  for (final (name, file) in [('.docx', docx)]) {
    asked.clear();
    await control(file, convert: true);
    check('control: with everything allowed $name does ask (asked for $asked)', asked.isNotEmpty);
    asked.clear();
    await opened(spec, file, (e, events) async => check('remote $name opens boxed', events.any((v) => v['ev'] == 'loaded')));
    check('nothing is fetched for $name (asked for $asked)', asked.isEmpty);
    asked.clear();
    await opened(bare, file, (e, _) async {});
    check('our settings alone fetch nothing for $name (asked for $asked)', asked.isEmpty);
  }
  await server.close(force: true);
  for (final t in temps) {
    try {
      t.deleteSync(recursive: true);
    } catch (_) {}
  }
  exit(failed ? 1 : 0);
}
