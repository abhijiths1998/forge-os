// A real VBA project, made by hand: a .xlsm and a .docm whose macro runs when
// the file is opened and writes a file. For tool/safety.dart, which first
// shows that LibreOffice does run it when allowed. The formats are Microsoft's
// published ones (MS-CFB, MS-OVBA).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'corpus.dart';

List<int> _le(int v, int n) => [for (var i = 0; i < n; i++) (v >> (8 * i)) & 0xff];

/// VBA's compressed container, with every byte written as it is.
Uint8List _compressed(List<int> data) {
  final out = <int>[1];
  for (var at = 0; at < data.length; at += 3000) {
    final end = at + 3000 < data.length ? at + 3000 : data.length;
    final chunk = <int>[];
    for (var i = at; i < end; i += 8) {
      chunk
        ..add(0)
        ..addAll(data.sublist(i, i + 8 < end ? i + 8 : end));
    }
    out
      ..addAll(_le((chunk.length + 2 - 3) | 0xb000, 2))
      ..addAll(chunk);
  }
  return Uint8List.fromList(out);
}

/// A compound file holding `PROJECT` and the storage `VBA` with [streams].
/// All its streams are small, so all live in the mini stream.
Uint8List _compound(Map<String, List<int>> top, Map<String, List<int>> vba) {
  const sector = 512, end = 0xfffffffe, free = 0xffffffff, fatSector = 0xfffffffd;
  final names = [...top.keys, ...vba.keys], data = [...top.values, ...vba.values];
  final mini = <int>[], miniFat = <int>[], starts = <int>[];
  for (final d in data) {
    assert(d.isNotEmpty && d.length < 4096);
    final n = (d.length + 63) ~/ 64;
    starts.add(miniFat.length);
    for (var i = 0; i < n; i++) {
      miniFat.add(i == n - 1 ? end : miniFat.length + 1);
    }
    mini
      ..addAll(d)
      ..addAll(List.filled(n * 64 - d.length, 0));
  }
  final fat = <int>[];
  final sectors = <int>[];
  int store(List<int> bytes, [int fill = 0]) {
    final at = fat.length, n = (bytes.length + sector - 1) ~/ sector;
    for (var i = 0; i < n; i++) {
      fat.add(i == n - 1 ? end : fat.length + 1);
    }
    sectors
      ..addAll(bytes)
      ..addAll(List.filled(n * sector - bytes.length, fill));
    return at;
  }

  final miniAt = store(mini);
  while (miniFat.length % 128 != 0) {
    miniFat.add(free);
  }
  final miniFatAt = store([for (final f in miniFat) ..._le(f, 4)]);
  List<int> entry(String name, int type, {int right = free, int child = free, int start = end, int size = 0}) {
    final units = name.codeUnits;
    return [
      for (var i = 0; i < 32; i++) ..._le(i < units.length ? units[i] : 0, 2),
      ..._le(name.isEmpty ? 0 : (units.length + 1) * 2, 2),
      type, 1,
      ..._le(free, 4), ..._le(right, 4), ..._le(child, 4),
      ...List.filled(36, 0),
      ..._le(start, 4), ..._le(size, 8),
    ];
  }

  // Entries: root, the top streams, the VBA storage, its streams; siblings
  // chained to the right, shortest names first as the format orders them.
  int byName(String a, String b) => a.length != b.length ? a.length - b.length : a.toUpperCase().compareTo(b.toUpperCase());
  final inTop = [...top.keys, 'VBA']..sort(byName), inVba = vba.keys.toList()..sort(byName);
  final ids = <String, int>{for (final (i, n) in names.indexed) n: i + 1, 'VBA': names.length + 1};
  int after(List<String> list, String n) => list.indexOf(n) + 1 < list.length ? ids[list[list.indexOf(n) + 1]]! : free;
  final directory = <int>[
    ...entry('Root Entry', 5, child: ids[inTop.first]!, start: miniAt, size: mini.length),
    for (final (i, n) in names.indexed) ...entry(n, 2, right: after(top.containsKey(n) ? inTop : inVba, n), start: starts[i], size: data[i].length),
    ...entry('VBA', 1, right: after(inTop, 'VBA'), child: ids[inVba.first]!, start: 0),
  ];
  while (directory.length % sector != 0) {
    directory.addAll(entry('', 0, start: 0));
  }
  final directoryAt = store(directory);
  final fatAt = fat.length;
  fat.add(fatSector);
  assert(fat.length <= 128);
  while (fat.length < 128) {
    fat.add(free);
  }
  return Uint8List.fromList([
    0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1, ...List.filled(16, 0),
    ..._le(0x3e, 2), ..._le(3, 2), ..._le(0xfffe, 2), ..._le(9, 2), ..._le(6, 2), ...List.filled(6, 0),
    ..._le(0, 4), ..._le(1, 4), ..._le(directoryAt, 4), ..._le(0, 4),
    ..._le(4096, 4),
    ..._le(miniFatAt, 4), ..._le(miniFat.length ~/ 128, 4), ..._le(end, 4), ..._le(0, 4),
    ..._le(fatAt, 4), for (var i = 1; i < 109; i++) ..._le(free, 4),
    ...sectors,
    for (final f in fat) ..._le(f, 4),
  ]);
}

/// A project of one module, `Module1`, holding [code].
Uint8List vbaProject(String code) {
  final dir = <int>[];
  void record(int id, List<int> data) => dir
    ..addAll(_le(id, 2))
    ..addAll(_le(data.length, 4))
    ..addAll(data);
  List<int> wide(String s) => [for (final c in s.codeUnits) ..._le(c, 2)];
  record(1, _le(1, 4));
  record(2, _le(0x409, 4));
  record(0x14, _le(0x409, 4));
  record(3, _le(1252, 2));
  record(4, ascii.encode('VBAProject'));
  record(5, []);
  record(0x40, []);
  record(6, []);
  record(0x3d, []);
  record(7, _le(0, 4));
  record(8, _le(0, 4));
  dir.addAll([..._le(9, 2), ..._le(4, 4), ..._le(1, 4), ..._le(0, 2)]);
  record(0x0c, []);
  record(0x3c, []);
  record(0x0f, _le(1, 2));
  record(0x13, _le(0xffff, 2));
  record(0x19, ascii.encode('Module1'));
  record(0x47, wide('Module1'));
  record(0x1a, ascii.encode('Module1'));
  record(0x32, wide('Module1'));
  record(0x1c, []);
  record(0x48, []);
  record(0x31, _le(0, 4));
  record(0x1e, _le(0, 4));
  record(0x2c, _le(0xffff, 2));
  record(0x21, []);
  record(0x2b, []);
  record(0x10, []);
  const project = 'ID="{00000000-0000-0000-0000-000000000000}"\r\nModule=Module1\r\nName="VBAProject"\r\nHelpContextID="0"\r\n';
  return _compound({
    'PROJECT': ascii.encode(project),
  }, {
    'dir': _compressed(dir),
    'Module1': _compressed(ascii.encode('Attribute VB_Name = "Module1"\r\n${code.replaceAll('\n', '\r\n')}\r\n')),
    '_VBA_PROJECT': [0xcc, 0x61, 0xff, 0xff, 0, 0, 0],
  });
}

const _head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const _office = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _vbaRel = 'http://schemas.microsoft.com/office/2006/relationships/vbaProject';

/// A .xlsm or .docm at [path] whose opening macro writes [marker].
File macroOfficeFile(String path, String marker) {
  final word = path.endsWith('.docm');
  final main = word ? 'word/document.xml' : 'xl/workbook.xml';
  String rels(List<(String, String, String)> all) => '$_head<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '${[for (final (id, type, target) in all) '<Relationship Id="$id" Type="$type" Target="$target"/>'].join()}</Relationships>';
  final kind = word ? 'application/vnd.ms-word.document.macroEnabled.main+xml' : 'application/vnd.ms-excel.sheet.macroEnabled.main+xml';
  writeZip(path, {
    '[Content_Types].xml': '$_head<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/><Default Extension="bin" ContentType="application/vnd.ms-office.vbaProject"/><Override PartName="/$main" ContentType="$kind"/>'
        '${word ? '' : '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'}</Types>',
    '_rels/.rels': rels([('a', '$_office/officeDocument', main)]),
    if (word) ...{
      main: '$_head<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>untouched</w:t></w:r></w:p></w:body></w:document>',
      'word/_rels/document.xml.rels': rels([('v', _vbaRel, 'vbaProject.bin')]),
    } else ...{
      main: '$_head<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="$_office"><sheets><sheet name="Sheet1" sheetId="1" r:id="s"/></sheets></workbook>',
      'xl/_rels/workbook.xml.rels': rels([('s', '$_office/worksheet', 'worksheets/sheet1.xml'), ('v', _vbaRel, 'vbaProject.bin')]),
      'xl/worksheets/sheet1.xml': '$_head<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/></worksheet>',
    },
    '${word ? 'word' : 'xl'}/vbaProject.bin': vbaProject('Sub ${word ? 'AutoOpen' : 'Auto_Open'}()\n  Open "$marker" For Output As #1\n  Print #1, "ran"\n  Close #1\nEnd Sub'),
  });
  return File(path);
}
