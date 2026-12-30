// A date field comes back with the code it had.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/fields.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';
import 'apart.dart';

const codes = [
  r' DATE \@ "d MMMM yyyy" ',
  r' DATE \@ "dd/MM/yyyy" ',
  r' TIME \@ "HH:mm" ',
  r' DATE \@ "dddd, d MMMM yyyy" \* MERGEFORMAT ',
  r""" DATE \@ "'on' d.M.yy" """,
  r' SAVEDATE \@ "MMMM d, yyyy h:mm am/pm" ',
];

void main() {
  apart();

  test('a new field\'s code is written Word\'s way', () {
    expect(wordCode(r'DATE \@"d\ MMMM\ yyyy"'), r'DATE \@ "d MMMM yyyy"');
    expect(wordCode(r'TIME \@"H:mm\ AM/PM"'), r'TIME \@ "h:mm AM/PM"');
  });

  final engine = Platform.environment['FOUNDRY_ENGINE'];
  test('the codes that came in are saved again', () async {
    final dir = Directory.systemTemp.createTempSync('foundry-fields-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const w = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"';
    String field(String code) =>
        '<w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve">${code.replaceAll('"', '&quot;')}</w:instrText></w:r>'
        '<w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>shown</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>';
    writeZip('${dir.path}/in.docx', {
      '[Content_Types].xml': '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
      '_rels/.rels': '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="r1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
      'word/document.xml': '<?xml version="1.0"?><w:document $w><w:body>${codes.map(field).join()}</w:body></w:document>',
    });
    final s = await DocSession.open(EngineSpec.find(), source: '${dir.path}/in.docx');
    addTearDown(s.close);
    expect(await s.save('${dir.path}/out.docx'), isNull);
    expect(dateCodes(File('${dir.path}/out.docx')), codes);
    // And again, from what was just written.
    expect(await s.save(), isNull);
    expect(dateCodes(File('${dir.path}/out.docx')), codes);
  }, skip: engine == null ? 'FOUNDRY_ENGINE is not set' : null);
}
