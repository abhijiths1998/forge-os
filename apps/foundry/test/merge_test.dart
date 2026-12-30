import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/doc/merge.dart';

void main() {
  test('a CSV list with quotes, semicolons and a mark', () {
    expect(parseCsv('\uFEFFName,Town\r\n"Rao, A.","the ""old"" town"\r\n\r\nB,C\n'), [
      ['Name', 'Town'],
      ['Rao, A.', 'the "old" town'],
      ['B', 'C'],
    ]);
    expect(parseCsv('a;b\n1;2'), [['a', 'b'], ['1', '2']]);
  });

  test('a letter is copied once per row with its fields filled', () {
    const field = '<w:r><w:fldChar w:fldCharType="begin"></w:fldChar></w:r><w:r><w:instrText xml:space="preserve"> MERGEFIELD &quot;First name&quot; </w:instrText></w:r>'
        '<w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>«First name»</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>';
    const xml = '<w:document><w:body><w:p><w:r><w:t>Dear </w:t></w:r>$field</w:p><w:p><w:fldSimple w:instr=" MERGEFIELD Town "><w:r><w:t>«Town»</w:t></w:r></w:fldSimple></w:p><w:sectPr/></w:body></w:document>';
    final docx = zipParts({'word/document.xml': Uint8List.fromList(utf8.encode(xml))});
    final out = utf8.decode(unzip(mailMerge(docx, [['First name', 'Town'], ['Asha', 'R&D'], ['Ben', 'Pune']]))!['word/document.xml']!);
    expect(out, isNot(contains('MERGEFIELD')));
    expect(out, contains('<w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">Asha</w:t></w:r>'));
    expect(out, contains('R&amp;D'));
    expect(out.indexOf('Ben'), greaterThan(out.indexOf('w:br w:type="page"')));
    expect('<w:sectPr/>'.allMatches(out).length, 1);
    expect(() => mailMerge(docx, [['First name']]), throwsFormatException);
  });
}
