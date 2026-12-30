// Office files written by hand, holding the things other programs put in them,
// for tool/fidelity.dart. Small, and only as complete as LibreOffice needs.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

void writeZip(String path, Map<String, Object> parts) {
  final table = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });
  int crc(List<int> data) {
    var c = 0xffffffff;
    for (final b in data) {
      c = table[(c ^ b) & 0xff] ^ (c >> 8);
    }
    return c ^ 0xffffffff;
  }

  List<int> le(int v, int n) => [for (var i = 0; i < n; i++) (v >> (8 * i)) & 0xff];
  final out = BytesBuilder(), list = BytesBuilder();
  for (final MapEntry(key: name, value: v) in parts.entries) {
    final data = v is String ? utf8.encode(v) : v as List<int>;
    final n = utf8.encode(name), at = out.length;
    final common = [...le(20, 2), ...le(0, 2), ...le(0, 2), ...le(0, 4), ...le(crc(data), 4), ...le(data.length, 4), ...le(data.length, 4), ...le(n.length, 2), ...le(0, 2)];
    out..add(le(0x04034b50, 4))..add(common)..add(n)..add(data);
    list..add(le(0x02014b50, 4))..add(le(20, 2))..add(common)..add(le(0, 2))..add(le(0, 2))..add(le(0, 2))..add(le(0, 4))..add(le(at, 4))..add(n);
  }
  final at = out.length, size = list.length;
  out..add(list.takeBytes())..add([...le(0x06054b50, 4), ...le(0, 4), ...le(parts.length, 2), ...le(parts.length, 2), ...le(size, 4), ...le(at, 4), ...le(0, 2)]);
  File(path).writeAsBytesSync(out.takeBytes());
}

const _head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const _rt = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _ns = 'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
    'xmlns:r="$_rt" '
    'xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" '
    'xmlns:dgm="http://schemas.openxmlformats.org/drawingml/2006/diagram"';
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP8z8DAwMDAxMDAwMDAAAAOGwEDjzs7ZwAAAABJRU5ErkJggg==');

String _rels(Map<String, (String, String)> m) =>
    '$_head<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${[
      for (final MapEntry(key: id, value: (type, target)) in m.entries)
        '<Relationship Id="$id" Type="${type.startsWith('http') ? type : '$_rt/$type'}" Target="$target"${target.startsWith('http') ? ' TargetMode="External"' : ''}/>'
    ].join()}</Relationships>';

String _types(Map<String, String> over) => '$_head<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>'
    '<Default Extension="mp4" ContentType="video/mp4"/><Default Extension="bin" ContentType="application/vnd.ms-office.vbaProject"/>'
    '<Default Extension="xlsx" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"/>'
    '${[for (final MapEntry(key: part, value: type) in over.entries) '<Override PartName="/$part" ContentType="$type"/>'].join()}</Types>';

const _ct = 'application/vnd.openxmlformats-officedocument';
const _chartType = '$_ct.drawingml.chart+xml';
const _dgmTypes = {
  'data': '$_ct.drawingml.diagramData+xml',
  'layout': '$_ct.drawingml.diagramLayout+xml',
  'quickStyle': '$_ct.drawingml.diagramStyle+xml',
  'colors': '$_ct.drawingml.diagramColors+xml',
};

/// What Word and PowerPoint add to every chart: the workbook its numbers are in.
String _chartWithBook() => _chart('Sheet1').replaceFirst('</c:chartSpace>', '<c:externalData r:id="book"><c:autoUpdate val="0"/></c:externalData></c:chartSpace>');

String _chart(String sheet) => '$_head<c:chartSpace $_ns><c:chart><c:autoTitleDeleted val="1"/><c:plotArea><c:layout/><c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>'
    '<c:ser><c:idx val="0"/><c:order val="0"/><c:tx><c:strRef><c:f>$sheet!\$B\$1</c:f><c:strCache><c:ptCount val="1"/><c:pt idx="0"><c:v>Sales</c:v></c:pt></c:strCache></c:strRef></c:tx>'
    '<c:cat><c:strRef><c:f>$sheet!\$A\$2:\$A\$3</c:f><c:strCache><c:ptCount val="2"/><c:pt idx="0"><c:v>Jan</c:v></c:pt><c:pt idx="1"><c:v>Feb</c:v></c:pt></c:strCache></c:strRef></c:cat>'
    '<c:val><c:numRef><c:f>$sheet!\$B\$2:\$B\$3</c:f><c:numCache><c:formatCode>General</c:formatCode><c:ptCount val="2"/><c:pt idx="0"><c:v>3</c:v></c:pt><c:pt idx="1"><c:v>5</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>'
    '<c:axId val="1"/><c:axId val="2"/></c:barChart>'
    '<c:catAx><c:axId val="1"/><c:scaling><c:orientation val="minMax"/></c:scaling><c:delete val="0"/><c:axPos val="b"/><c:crossAx val="2"/></c:catAx>'
    '<c:valAx><c:axId val="2"/><c:scaling><c:orientation val="minMax"/></c:scaling><c:delete val="0"/><c:axPos val="l"/><c:crossAx val="1"/></c:valAx></c:plotArea></c:chart></c:chartSpace>';

/// The five parts of a SmartArt diagram with two boxes.
Map<String, String> _diagram(String dir) {
  const dn = 'xmlns:dgm="http://schemas.openxmlformats.org/drawingml/2006/diagram" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"';
  String node(int id, String text) => '<dgm:pt modelId="$id"><dgm:prSet/><dgm:spPr/><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>$text</a:t></a:r></a:p></dgm:t></dgm:pt>';
  return {
    '$dir/data1.xml': '$_head<dgm:dataModel $dn><dgm:ptLst><dgm:pt modelId="0" type="doc"><dgm:prSet/><dgm:spPr/></dgm:pt>${node(1, 'Survey')}${node(2, 'Repair')}</dgm:ptLst>'
        '<dgm:cxnLst><dgm:cxn modelId="11" srcId="0" destId="1" srcOrd="0" destOrd="0"/><dgm:cxn modelId="12" srcId="0" destId="2" srcOrd="1" destOrd="0"/></dgm:cxnLst><dgm:bg/><dgm:whole/></dgm:dataModel>',
    '$dir/layout1.xml': '$_head<dgm:layoutDef $dn uniqueId="urn:microsoft.com/office/officeart/2005/8/layout/default"><dgm:layoutNode name="diagram"><dgm:alg type="snake"/><dgm:shape/><dgm:presOf/>'
        '<dgm:forEach name="f" axis="ch" ptType="node"><dgm:layoutNode name="node"><dgm:alg type="tx"/><dgm:shape type="rect"/><dgm:presOf axis="desOrSelf" ptType="node"/></dgm:layoutNode></dgm:forEach></dgm:layoutNode></dgm:layoutDef>',
    '$dir/quickStyle1.xml': '$_head<dgm:styleDef $dn uniqueId="urn:microsoft.com/office/officeart/2005/8/quickstyle/simple1"/>',
    '$dir/colors1.xml': '$_head<dgm:colorsDef $dn uniqueId="urn:microsoft.com/office/officeart/2005/8/colors/accent1_2"/>',
  };
}

String _graphic(int id, String uri, String inner) => '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/$uri">$inner</a:graphicData></a:graphic>';
String _inline(int id, String graphic) => '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="2743200" cy="1828800"/><wp:docPr id="$id" name="Object $id"/>$graphic</wp:inline></w:drawing></w:r>';

/// A part of a kind the app has no name for (an add-in's pane), to see that its
/// going is told of.
const _webext = 'http://schemas.microsoft.com/office/2011/relationships/webextensiontaskpanes';
const _webextType = 'application/vnd.ms-office.webextensiontaskpanes+xml';
const _webextPart = '$_head<wetp:taskpanes xmlns:wetp="http://schemas.microsoft.com/office/webextensions/taskpanes/2010/11"/>';

/// Functions newer than LibreOffice may know, number formats, rows and columns
/// hidden, and formulas whose value is another every time.
String _functions() {
  String f(String ref, String formula, String v, {String type = '', String array = '', int style = 0}) =>
      '<c r="$ref"${type.isEmpty ? '' : ' t="$type"'}${style == 0 ? '' : ' s="$style"'}${array.isEmpty ? '' : ' cm="1"'}>'
      '<f${array.isEmpty ? '' : ' t="array" ref="$array"'}>$formula</f><v>$v</v></c>';
  String n(String ref, num v, [int style = 0]) => '<c r="$ref" s="$style"><v>$v</v></c>';
  final rows = [
    '<row r="1">${f('A1', '_xlfn.XLOOKUP("Feb",Sheet1!A2:A5,Sheet1!B2:B5)', '5')}${n('B1', 1234.5, 2)}<c r="D1"><f t="shared" ref="D1:D3" si="0">B1*2</f><v>2469</v></c></row>',
    '<row r="2">${f('A2', '_xlfn.LET(_xlpm.x,2,_xlpm.x*3)', '6')}${n('B2', 0.25, 3)}<c r="D2"><f t="shared" si="0"/><v>0.5</v></c></row>',
    '<row r="3">${f('A3', '_xlfn.LAMBDA(_xlpm.a,_xlpm.a+1)(4)', '5')}${n('B3', 45000, 4)}<c r="D3"><f t="shared" si="0"/><v>90000</v></c></row>',
    '<row r="4">${f('A4', '_xlfn.IFS(1&gt;0,"yes")', 'yes', type: 'str')}${n('B4', 99.5, 5)}</row>',
    '<row r="5">${f('A5', '_xlfn.SEQUENCE(3)', '1', array: 'A5:A7')}${n('B5', 0.5625, 6)}</row>',
    '<row r="6"><c r="A6"><v>2</v></c>${n('B6', 123456, 7)}</row>',
    '<row r="7"><c r="A7"><v>3</v></c><c r="B7" t="b"><v>1</v></c></row>',
    '<row r="8">${f('A8', '_xlfn._xlws.SORT(Sheet1!B2:B5)', '3', array: 'A8:A11')}<c r="B8" t="e"><v>#N/A</v></c></row>',
    '<row r="9"><c r="A9"><v>4</v></c></row><row r="10"><c r="A10"><v>5</v></c></row><row r="11"><c r="A11"><v>6</v></c></row>',
    '<row r="12" hidden="1">${n('A12', 7)}</row>',
    '<row r="13">${f('A13', 'NOW()', '1')}${f('B13', 'A13+1', '2')}${f('C13', 'RAND()', '0.5')}</row>',
    '<row r="14">${f('A14', '_xlfn.TEXTJOIN(",",TRUE,Sheet1!A2:A3)', 'Jan,Feb', type: 'str')}</row>',
  ].join();
  return '$_head<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cols><col min="2" max="2" width="30" customWidth="1"/><col min="3" max="3" width="9" hidden="1"/></cols><sheetData>$rows</sheetData></worksheet>';
}

void docx(String path, {bool macros = false}) {
  const w = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" $_ns '
      'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
      'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" '
      'xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape" '
      'xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math" '
      'xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office"';
  String p(String runs, [String style = '']) => '<w:p>${style.isEmpty ? '' : '<w:pPr><w:pStyle w:val="$style"/></w:pPr>'}$runs</w:p>';
  String r(String text) => '<w:r><w:t xml:space="preserve">$text</w:t></w:r>';
  String field(String instr, String shown) => '<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> $instr </w:instrText></w:r>'
      '<w:r><w:fldChar w:fldCharType="separate"/></w:r>${r(shown)}<w:r><w:fldChar w:fldCharType="end"/></w:r>';
  const by = 'w:author="Ann" w:date="2026-01-02T10:00:00Z"';
  final body = [
    p(r('Harbour report'), 'Heading1'),
    p(r('Quay wall notes. '), 'SiteNote'),
    p('<w:commentRangeStart w:id="0"/>${r('Commented words')}<w:commentRangeEnd w:id="0"/><w:r><w:commentReference w:id="0"/></w:r>'),
    p('<w:ins w:id="5" $by>${r('added words ')}</w:ins><w:del w:id="6" $by><w:r><w:delText>removed words</w:delText></w:r></w:del>'),
    p('${r('Note')}<w:r><w:footnoteReference w:id="1"/></w:r>${r(' and end')}<w:r><w:endnoteReference w:id="1"/></w:r>'),
    p('${r('Page ')}${field('PAGE', '1')}${r(' on ')}${field('DATE \\@ "d MMMM yyyy"', '2 January 2026')}${r(' for ')}${field('MERGEFIELD Client', 'Client')}'),
    p(field('TOC \\o "1-3"', 'Harbour report')),
    p('<w:bookmarkStart w:id="8" w:name="costs"/>${r('Costs here')}<w:bookmarkEnd w:id="8"/>${r(' see ')}${field('REF costs', 'Costs here')}'),
    '<w:sdt><w:sdtPr><w:alias w:val="Site"/><w:dropDownList><w:listItem w:displayText="North" w:value="North"/><w:listItem w:displayText="South" w:value="South"/></w:dropDownList></w:sdtPr><w:sdtContent>${p(r('North'))}</w:sdtContent></w:sdt>',
    p('<m:oMath><m:f><m:num><m:r><m:t>a</m:t></m:r></m:num><m:den><m:r><m:t>b</m:t></m:r></m:den></m:f></m:oMath>'),
    p('<w:hyperlink r:id="link">${r('harbour site')}</w:hyperlink>'),
    p('<w:r><w:rPr><w:rFonts w:ascii="Garamond Premier" w:hAnsi="Garamond Premier"/></w:rPr><w:t>Set in a font of its own.</w:t></w:r>'),
    p(_inline(1, _graphic(1, 'picture', '<pic:pic><pic:nvPicPr><pic:cNvPr id="1" name="p.png"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="pic"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="914400" cy="914400"/></a:xfrm><a:prstGeom prst="rect"/></pic:spPr></pic:pic>'))),
    p(_inline(2, _graphic(2, 'chart', '<c:chart r:id="chart"/>'))),
    p(_inline(3, _graphic(3, 'diagram', '<dgm:relIds r:dm="dd" r:lo="dl" r:qs="dq" r:cs="dc"/>'))),
    p('<w:r><w:object w:dxaOrig="3000" w:dyaOrig="1500"><v:shape id="o1" style="width:150pt;height:75pt" o:ole=""><v:imagedata r:id="pic" o:title=""/></v:shape>'
        '<o:OLEObject Type="Embed" ProgID="Excel.Sheet.12" ShapeID="o1" DrawAspect="Content" ObjectID="_1" r:id="book"/></w:object></w:r>'),
    p('<w:r><w:drawing><wp:inline><wp:extent cx="1828800" cy="457200"/><wp:docPr id="4" name="Box"/>${_graphic(4, 'wordprocessingShape', '')}</wp:inline></w:drawing></w:r>').replaceAll(_graphic(4, 'wordprocessingShape', ''),
        '<a:graphic><a:graphicData uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><wps:wsp><wps:cNvSpPr txBox="1"/><wps:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="1828800" cy="457200"/></a:xfrm><a:prstGeom prst="rect"/></wps:spPr><wps:txbx><w:txbxContent>${p(r('Boxed words'))}</w:txbxContent></wps:txbx><wps:bodyPr/></wps:wsp></a:graphicData></a:graphic>'),
    '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/></w:tblPr><w:tblGrid><w:gridCol w:w="2000"/><w:gridCol w:w="2000"/></w:tblGrid><w:tr><w:tc>${p(r('Cell one'))}</w:tc><w:tc>${p(r('Cell two'))}</w:tc></w:tr></w:tbl>',
    '<w:p/><w:sectPr><w:headerReference w:type="default" r:id="head"/><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>',
  ].join();
  final main = macros ? 'application/vnd.ms-word.document.macroEnabled.main+xml' : '$_ct.wordprocessingml.document.main+xml';
  writeZip(path, {
    '[Content_Types].xml': _types({
      'word/document.xml': main,
      'word/webext.xml': _webextType,
      'word/styles.xml': '$_ct.wordprocessingml.styles+xml',
      'word/comments.xml': '$_ct.wordprocessingml.comments+xml',
      'word/footnotes.xml': '$_ct.wordprocessingml.footnotes+xml',
      'word/endnotes.xml': '$_ct.wordprocessingml.endnotes+xml',
      'word/header1.xml': '$_ct.wordprocessingml.header+xml',
      'word/charts/chart1.xml': _chartType,
      for (final e in _dgmTypes.entries) 'word/diagrams/${e.key}1.xml': e.value,
      'docProps/custom.xml': '$_ct.custom-properties+xml',
      'customXml/itemProps1.xml': '$_ct.customXmlProperties+xml',
    }),
    '_rels/.rels': _rels({'a': ('officeDocument', 'word/document.xml'), 'b': ('custom-properties', 'docProps/custom.xml')}),
    'docProps/custom.xml': '$_head<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"><property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="Project"><vt:lpwstr>Quay</vt:lpwstr></property></Properties>',
    'customXml/item1.xml': '<job xmlns="urn:example:job"><number>42</number></job>',
    'customXml/itemProps1.xml': '$_head<ds:datastoreItem ds:itemID="{11111111-2222-3333-4444-555555555555}" xmlns:ds="http://schemas.openxmlformats.org/officeDocument/2006/customXml"><ds:schemaRefs/></ds:datastoreItem>',
    'customXml/_rels/item1.xml.rels': _rels({'a': ('customXmlProps', 'itemProps1.xml')}),
    'word/_rels/document.xml.rels': _rels({
      'st': ('styles', 'styles.xml'),
      'wx': (_webext, 'webext.xml'),
      'cm': ('comments', 'comments.xml'),
      'fn': ('footnotes', 'footnotes.xml'),
      'en': ('endnotes', 'endnotes.xml'),
      'head': ('header', 'header1.xml'),
      'link': ('hyperlink', 'https://example.org/'),
      'pic': ('image', 'media/image1.png'),
      'chart': ('chart', 'charts/chart1.xml'),
      'dd': ('diagramData', 'diagrams/data1.xml'),
      'dl': ('diagramLayout', 'diagrams/layout1.xml'),
      'dq': ('diagramQuickStyle', 'diagrams/quickStyle1.xml'),
      'dc': ('diagramColors', 'diagrams/colors1.xml'),
      'book': ('package', 'embeddings/book1.xlsx'),
      'cx': ('customXml', '../customXml/item1.xml'),
      if (macros) 'vba': ('http://schemas.microsoft.com/office/2006/relationships/vbaProject', 'vbaProject.bin'),
    }),
    'word/webext.xml': _webextPart,
    'word/document.xml': '$_head<w:document $w><w:body>$body</w:body></w:document>',
    'word/styles.xml': '$_head<w:styles $w><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>'
        '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>'
        '<w:style w:type="paragraph" w:customStyle="1" w:styleId="SiteNote"><w:name w:val="Site Note"/><w:basedOn w:val="Normal"/><w:rPr><w:i/></w:rPr></w:style></w:styles>',
    'word/comments.xml': '$_head<w:comments $w><w:comment w:id="0" $by>${p(r('Please check'))}</w:comment></w:comments>',
    'word/footnotes.xml': '$_head<w:footnotes $w><w:footnote w:id="1">${p('<w:r><w:footnoteRef/></w:r>${r('Foot words')}')}</w:footnote></w:footnotes>',
    'word/endnotes.xml': '$_head<w:endnotes $w><w:endnote w:id="1">${p('<w:r><w:endnoteRef/></w:r>${r('End words')}')}</w:endnote></w:endnotes>',
    'word/header1.xml': '$_head<w:hdr $w>${p(r('Header words'))}</w:hdr>',
    'word/media/image1.png': _png,
    'word/charts/chart1.xml': _chartWithBook(),
    'word/charts/_rels/chart1.xml.rels': _rels({'book': ('package', '../embeddings/chart1.xlsx')}),
    'word/embeddings/chart1.xlsx': _smallBook(),
    ..._diagram('word/diagrams'),
    'word/embeddings/book1.xlsx': _smallBook(),
    if (macros) 'word/vbaProject.bin': _vba,
  });
}

/// Not a real project: enough to see whether the bytes are carried along.
final _vba = [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1, for (var i = 0; i < 504; i++) 0];

List<int> _smallBook() {
  final t = File('${Directory.systemTemp.path}/book-${DateTime.now().microsecondsSinceEpoch}.xlsx');
  const m = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="$_rt"';
  writeZip(t.path, {
    '[Content_Types].xml': _types({'xl/workbook.xml': '$_ct.spreadsheetml.sheet.main+xml', 'xl/worksheets/sheet1.xml': '$_ct.spreadsheetml.worksheet+xml'}),
    '_rels/.rels': _rels({'a': ('officeDocument', 'xl/workbook.xml')}),
    'xl/workbook.xml': '$_head<workbook $m><sheets><sheet name="Sheet1" sheetId="1" r:id="a"/></sheets></workbook>',
    'xl/_rels/workbook.xml.rels': _rels({'a': ('worksheet', 'worksheets/sheet1.xml')}),
    'xl/worksheets/sheet1.xml': '$_head<worksheet $m><sheetData><row r="1"><c r="A1"><v>7</v></c></row></sheetData></worksheet>',
  });
  final bytes = t.readAsBytesSync();
  t.deleteSync();
  return bytes;
}

void xlsx(String path, {bool macros = false}) {
  const m = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="$_rt"';
  String s(String ref, String t, [int style = 0]) => '<c r="$ref" t="inlineStr"${style == 0 ? '' : ' s="$style"'}><is><t>$t</t></is></c>';
  String n(String ref, num v) => '<c r="$ref"><v>$v</v></c>';
  final rows = [
    '<row r="1">${s('A1', 'Month', 1)}${s('B1', 'Sales', 1)}${s('C1', 'Area', 1)}</row>',
    for (final (i, (month, v, area)) in [('Jan', 3, 'North'), ('Feb', 5, 'South'), ('Mar', 4, 'North'), ('Apr', 6, 'South')].indexed)
      '<row r="${i + 2}">${s('A${i + 2}', month)}${n('B${i + 2}', v)}${s('C${i + 2}', area)}</row>',
    '<row r="6">${s('A6', 'Total')}<c r="B6"><f>SUM(B2:B5)</f><v>18</v></c></row>',
    '<row r="8">${s('A8', 'Merged words')}</row>',
    '<row r="9"><c r="A9"><f>[1]Other!A1</f><v>1</v></c></row>',
  ].join();
  String cf(String range, String rule) => '<conditionalFormatting sqref="$range">$rule</conditionalFormatting>';
  const vals = '<cfvo type="min"/><cfvo type="max"/>';
  final main = macros ? 'application/vnd.ms-excel.sheet.macroEnabled.main+xml' : '$_ct.spreadsheetml.sheet.main+xml';
  writeZip(path, {
    '[Content_Types].xml': _types({
      'xl/workbook.xml': main,
      'xl/worksheets/sheet1.xml': '$_ct.spreadsheetml.worksheet+xml',
      'xl/worksheets/sheet2.xml': '$_ct.spreadsheetml.worksheet+xml',
      'xl/worksheets/sheet3.xml': '$_ct.spreadsheetml.worksheet+xml',
      'xl/worksheets/sheet4.xml': '$_ct.spreadsheetml.worksheet+xml',
      'xl/metadata.xml': '$_ct.spreadsheetml.sheetMetadata+xml',
      'xl/webext.xml': _webextType,
      'xl/styles.xml': '$_ct.spreadsheetml.styles+xml',
      'xl/comments1.xml': '$_ct.spreadsheetml.comments+xml',
      'xl/tables/table1.xml': '$_ct.spreadsheetml.table+xml',
      'xl/drawings/drawing1.xml': '$_ct.drawing+xml',
      'xl/charts/chart1.xml': _chartType,
      'xl/pivotTables/pivotTable1.xml': '$_ct.spreadsheetml.pivotTable+xml',
      'xl/pivotCache/pivotCacheDefinition1.xml': '$_ct.spreadsheetml.pivotCacheDefinition+xml',
      for (final e in _dgmTypes.entries) 'xl/diagrams/${e.key}1.xml': e.value,
      'xl/threadedComments/threadedComment1.xml': 'application/vnd.ms-excel.threadedcomments+xml',
      'xl/persons/person.xml': 'application/vnd.ms-excel.person+xml',
      'xl/externalLinks/externalLink1.xml': '$_ct.spreadsheetml.externalLink+xml',
    }),
    '_rels/.rels': _rels({'a': ('officeDocument', 'xl/workbook.xml')}),
    'xl/workbook.xml': '$_head<workbook $m><sheets><sheet name="Sheet1" sheetId="1" r:id="s1"/><sheet name="Summary" sheetId="2" r:id="s2"/><sheet name="Functions" sheetId="3" r:id="s3"/><sheet name="Old" sheetId="4" state="hidden" r:id="s4"/></sheets>'
        '<definedNames><definedName name="SalesRange">Sheet1!\$B\$2:\$B\$5</definedName></definedNames><pivotCaches><pivotCache cacheId="1" r:id="pc"/></pivotCaches></workbook>',
    'xl/externalLinks/externalLink1.xml': '$_head<externalLink $m><externalBook r:id="a"><sheetNames><sheetName val="Other"/></sheetNames></externalBook></externalLink>',
    'xl/externalLinks/_rels/externalLink1.xml.rels': _rels({'a': ('externalLinkPath', 'https://example.org/other.xlsx')}),
    'xl/persons/person.xml': '$_head<personList xmlns="http://schemas.microsoft.com/office/spreadsheetml/2018/threadedcomments"><person displayName="Ann" id="{22222222-2222-2222-2222-222222222222}" providerId="None" userId="Ann"/></personList>',
    'xl/threadedComments/threadedComment1.xml': '$_head<ThreadedComments xmlns="http://schemas.microsoft.com/office/spreadsheetml/2018/threadedcomments"><threadedComment ref="B6" personId="{22222222-2222-2222-2222-222222222222}" id="{33333333-3333-3333-3333-333333333333}"><text>Check the total</text></threadedComment></ThreadedComments>',
    'xl/_rels/workbook.xml.rels': _rels({
      's1': ('worksheet', 'worksheets/sheet1.xml'),
      's2': ('worksheet', 'worksheets/sheet2.xml'),
      'st': ('styles', 'styles.xml'),
      's3': ('worksheet', 'worksheets/sheet3.xml'),
      's4': ('worksheet', 'worksheets/sheet4.xml'),
      'md': ('sheetMetadata', 'metadata.xml'),
      'wx': (_webext, 'webext.xml'),
      'pc': ('pivotCacheDefinition', 'pivotCache/pivotCacheDefinition1.xml'),
      'ext': ('externalLink', 'externalLinks/externalLink1.xml'),
      'pl': ('http://schemas.microsoft.com/office/2017/10/relationships/person', 'persons/person.xml'),
      if (macros) 'vba': ('http://schemas.microsoft.com/office/2006/relationships/vbaProject', 'vbaProject.bin'),
    }),
    'xl/styles.xml': '$_head<styleSheet $m><numFmts count="1"><numFmt numFmtId="164" formatCode="&quot;£&quot;#,##0.00;[Red]\\-&quot;£&quot;#,##0.00"/></numFmts><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Garamond Premier"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="8"><xf/><xf fontId="1" applyFont="1"/>${[for (final id in [4, 10, 14, 164, 20, 11]) '<xf numFmtId="$id" applyNumberFormat="1"/>'].join()}</cellXfs><dxfs count="1"><dxf><font><color rgb="FFFF0000"/></font></dxf></dxfs></styleSheet>',
    'xl/webext.xml': _webextPart,
    'xl/metadata.xml': '$_head<metadata $m xmlns:xda="http://schemas.microsoft.com/office/spreadsheetml/2017/dynamicarray"><metadataTypes count="1"><metadataType name="XLDAPR" minSupportedVersion="120000" cellMeta="1"/></metadataTypes><futureMetadata name="XLDAPR" count="1"><bk><extLst><ext uri="{bdbb8cdc-fa1e-496e-a857-3c3f30c029c3}"><xda:dynamicArrayProperties fDynamic="1" fCollapsed="0"/></ext></extLst></bk></futureMetadata><cellMetadata count="1"><bk><rc t="1" v="0"/></bk></cellMetadata></metadata>',
    'xl/worksheets/sheet3.xml': _functions(),
    'xl/worksheets/sheet4.xml': '$_head<worksheet $m><sheetData><row r="1">${s('A1', 'Old figures')}</row></sheetData></worksheet>',
    'xl/worksheets/sheet1.xml': '$_head<worksheet $m><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><sheetData>$rows</sheetData>'
        '<mergeCells count="1"><mergeCell ref="A8:C8"/></mergeCells>'
        '${cf('B2:B5', '<cfRule type="cellIs" dxfId="0" priority="1" operator="greaterThan"><formula>4</formula></cfRule>')}'
        '${cf('B2:B5', '<cfRule type="colorScale" priority="2"><colorScale>$vals<color rgb="FFFF0000"/><color rgb="FF00FF00"/></colorScale></cfRule>')}'
        '${cf('B2:B5', '<cfRule type="dataBar" priority="3"><dataBar>$vals<color rgb="FF638EC6"/></dataBar></cfRule>')}'
        '${cf('B2:B5', '<cfRule type="iconSet" priority="4"><iconSet iconSet="3TrafficLights1"><cfvo type="percent" val="0"/><cfvo type="percent" val="33"/><cfvo type="percent" val="67"/></iconSet></cfRule>')}'
        '<dataValidations count="1"><dataValidation type="list" allowBlank="1" sqref="C2:C5"><formula1>"North,South"</formula1></dataValidation></dataValidations>'
        '<hyperlinks><hyperlink ref="A6" r:id="link"/></hyperlinks><drawing r:id="dr"/><legacyDrawing r:id="vml"/><tableParts count="1"><tablePart r:id="tb"/></tableParts>'
        '<extLst><ext uri="{05C60535-1F16-4fd2-B633-F4F36F0B64E0}" xmlns:x14="http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"><x14:sparklineGroups xmlns:xm="http://schemas.microsoft.com/office/excel/2006/main"><x14:sparklineGroup><x14:sparklines><x14:sparkline><xm:f>Sheet1!B2:B5</xm:f><xm:sqref>D2</xm:sqref></x14:sparkline></x14:sparklines></x14:sparklineGroup></x14:sparklineGroups></ext></extLst></worksheet>',
    'xl/worksheets/_rels/sheet1.xml.rels': _rels({
      'link': ('hyperlink', 'https://example.org/'),
      'dr': ('drawing', '../drawings/drawing1.xml'),
      'vml': ('vmlDrawing', '../drawings/vmlDrawing1.vml'),
      'cm': ('comments', '../comments1.xml'),
      'tc': ('http://schemas.microsoft.com/office/2017/10/relationships/threadedComment', '../threadedComments/threadedComment1.xml'),
      'tb': ('table', '../tables/table1.xml'),
    }),
    'xl/worksheets/sheet2.xml': '$_head<worksheet $m><sheetData><row r="1">${s('A1', 'Summary sheet')}</row></sheetData><sheetProtection sheet="1" objects="1" scenarios="1"/></worksheet>',
    'xl/worksheets/_rels/sheet2.xml.rels': _rels({'pt': ('pivotTable', '../pivotTables/pivotTable1.xml')}),
    'xl/comments1.xml': '$_head<comments $m><authors><author>Ann</author></authors><commentList><comment ref="B6" authorId="0"><text><r><t>Check the total</t></r></text></comment></commentList></comments>',
    'xl/drawings/vmlDrawing1.vml': '<xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:x="urn:schemas-microsoft-com:office:excel"><v:shape id="s1" style="visibility:hidden"><x:ClientData ObjectType="Note"><x:Row>5</x:Row><x:Column>1</x:Column></x:ClientData></v:shape></xml>',
    'xl/tables/table1.xml': '$_head<table $m id="1" name="SalesTable" displayName="SalesTable" ref="A1:C5"><autoFilter ref="A1:C5"/><tableColumns count="3"><tableColumn id="1" name="Month"/><tableColumn id="2" name="Sales"/><tableColumn id="3" name="Area"/></tableColumns><tableStyleInfo name="TableStyleMedium2" showRowStripes="1"/></table>',
    'xl/drawings/drawing1.xml': '$_head<xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" $_ns>'
        '${_anchor(5, '<xdr:graphicFrame macro=""><xdr:nvGraphicFramePr><xdr:cNvPr id="2" name="Chart"/><xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr><xdr:xfrm/>${_graphic(2, 'chart', '<c:chart r:id="chart"/>')}</xdr:graphicFrame>')}'
        '${_anchor(20, '<xdr:pic><xdr:nvPicPr><xdr:cNvPr id="3" name="Picture"/><xdr:cNvPicPr/></xdr:nvPicPr><xdr:blipFill><a:blip r:embed="pic"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill><xdr:spPr><a:prstGeom prst="rect"/></xdr:spPr></xdr:pic>')}'
        '${_anchor(35, '<xdr:sp><xdr:nvSpPr><xdr:cNvPr id="4" name="Box"/><xdr:cNvSpPr/></xdr:nvSpPr><xdr:spPr><a:prstGeom prst="ellipse"/></xdr:spPr><xdr:txBody><a:bodyPr/><a:p><a:r><a:t>Shape words</a:t></a:r></a:p></xdr:txBody></xdr:sp>')}'
        '${_anchor(50, '<xdr:graphicFrame macro=""><xdr:nvGraphicFramePr><xdr:cNvPr id="5" name="Diagram"/><xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr><xdr:xfrm/>${_graphic(5, 'diagram', '<dgm:relIds r:dm="dd" r:lo="dl" r:qs="dq" r:cs="dc"/>')}</xdr:graphicFrame>')}'
        '</xdr:wsDr>',
    'xl/drawings/_rels/drawing1.xml.rels': _rels({
      'chart': ('chart', '../charts/chart1.xml'),
      'pic': ('image', '../media/image1.png'),
      'dd': ('diagramData', '../diagrams/data1.xml'),
      'dl': ('diagramLayout', '../diagrams/layout1.xml'),
      'dq': ('diagramQuickStyle', '../diagrams/quickStyle1.xml'),
      'dc': ('diagramColors', '../diagrams/colors1.xml'),
    }),
    'xl/media/image1.png': _png,
    'xl/charts/chart1.xml': _chart('Sheet1'),
    ..._diagram('xl/diagrams'),
    'xl/pivotCache/pivotCacheDefinition1.xml': '$_head<pivotCacheDefinition $m refreshOnLoad="1"><cacheSource type="worksheet"><worksheetSource ref="A1:C5" sheet="Sheet1"/></cacheSource><cacheFields count="3"><cacheField name="Month" numFmtId="0"><sharedItems/></cacheField><cacheField name="Sales" numFmtId="0"><sharedItems containsSemiMixedTypes="0" containsString="0" containsNumber="1" minValue="3" maxValue="6"/></cacheField><cacheField name="Area" numFmtId="0"><sharedItems count="2"><s v="North"/><s v="South"/></sharedItems></cacheField></cacheFields></pivotCacheDefinition>',
    'xl/pivotTables/pivotTable1.xml': '$_head<pivotTableDefinition $m name="ByArea" cacheId="1" dataCaption="Values"><location ref="A3:B6" firstHeaderRow="1" firstDataRow="1" firstDataCol="1"/><pivotFields count="3"><pivotField showAll="0"/><pivotField dataField="1" showAll="0"/><pivotField axis="axisRow" showAll="0"><items count="3"><item x="0"/><item x="1"/><item t="default"/></items></pivotField></pivotFields><rowFields count="1"><field x="2"/></rowFields><dataFields count="1"><dataField name="Sum of Sales" fld="1"/></dataFields></pivotTableDefinition>',
    'xl/pivotTables/_rels/pivotTable1.xml.rels': _rels({'a': ('pivotCacheDefinition', '../pivotCache/pivotCacheDefinition1.xml')}),
    if (macros) 'xl/vbaProject.bin': _vba,
  });
}

String _anchor(int row, String what) => '<xdr:twoCellAnchor><xdr:from><xdr:col>5</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>$row</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>'
    '<xdr:to><xdr:col>10</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>${row + 12}</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>$what<xdr:clientData/></xdr:twoCellAnchor>';

void pptx(String path, {bool macros = false}) {
  const pm = 'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" $_ns';
  const tree = '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>';
  String xfrm(int y, int h, [String tag = 'a']) => '<$tag:xfrm><a:off x="457200" y="$y"/><a:ext cx="8229600" cy="$h"/></$tag:xfrm>';
  String text(int id, String words, int y, {String ph = ''}) => '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="Text $id"/><p:cNvSpPr/><p:nvPr>$ph</p:nvPr></p:nvSpPr>'
      '<p:spPr>${xfrm(y, 685800)}<a:prstGeom prst="rect"/></p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:rPr><a:latin typeface="Garamond Premier"/></a:rPr><a:t>$words</a:t></a:r></a:p></p:txBody></p:sp>';
  String frame(int id, int y, String graphic) => '<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="$id" name="Frame $id"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>${xfrm(y, 1371600, 'p')}$graphic</p:graphicFrame>';
  String slide(String shapes, [String after = '', String attrs = '']) => '$_head<p:sld $pm $attrs><p:cSld><p:spTree>$tree$shapes</p:spTree></p:cSld>$after</p:sld>';
  const timing = '<p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" restart="never" nodeType="tmRoot"><p:childTnLst><p:seq concurrent="1" nextAc="seek"><p:cTn id="2" dur="indefinite" nodeType="mainSeq"><p:childTnLst>'
      '<p:par><p:cTn id="3" fill="hold"><p:stCondLst><p:cond delay="indefinite"/></p:stCondLst><p:childTnLst><p:par><p:cTn id="4" fill="hold"><p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst>'
      '<p:par><p:cTn id="5" presetID="10" presetClass="entr" presetSubtype="0" fill="hold" nodeType="clickEffect"><p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst>'
      '<p:set><p:cBhvr><p:cTn id="6" dur="1" fill="hold"><p:stCondLst><p:cond delay="0"/></p:stCondLst></p:cTn><p:tgtEl><p:spTgt spid="2"/></p:tgtEl><p:attrNameLst><p:attrName>style.visibility</p:attrName></p:attrNameLst></p:cBhvr><p:to><p:strVal val="visible"/></p:to></p:set>'
      '<p:animEffect transition="in" filter="fade"><p:cBhvr><p:cTn id="7" dur="500"/><p:tgtEl><p:spTgt spid="2"/></p:tgtEl></p:cBhvr></p:animEffect>'
      '</p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:seq></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>';
  const theme = '<a:clrScheme name="c"><a:dk1><a:srgbClr val="000000"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="1F497D"/></a:dk2><a:lt2><a:srgbClr val="EEECE1"/></a:lt2><a:accent1><a:srgbClr val="4F81BD"/></a:accent1><a:accent2><a:srgbClr val="C0504D"/></a:accent2><a:accent3><a:srgbClr val="9BBB59"/></a:accent3><a:accent4><a:srgbClr val="8064A2"/></a:accent4><a:accent5><a:srgbClr val="4BACC6"/></a:accent5><a:accent6><a:srgbClr val="F79646"/></a:accent6><a:hlink><a:srgbClr val="0000FF"/></a:hlink><a:folHlink><a:srgbClr val="800080"/></a:folHlink></a:clrScheme>'
      '<a:fontScheme name="f"><a:majorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme>';
  const fill = '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>';
  const line = '<a:ln>$fill</a:ln>';
  const effect = '<a:effectStyle><a:effectLst/></a:effectStyle>';
  final main = macros ? 'application/vnd.ms-powerpoint.presentation.macroEnabled.main+xml' : '$_ct.presentationml.presentation.main+xml';
  writeZip(path, {
    '[Content_Types].xml': _types({
      'ppt/presentation.xml': main,
      'ppt/webext.xml': _webextType,
      'ppt/slideMasters/slideMaster1.xml': '$_ct.presentationml.slideMaster+xml',
      'ppt/slideLayouts/slideLayout1.xml': '$_ct.presentationml.slideLayout+xml',
      'ppt/theme/theme1.xml': '$_ct.theme+xml',
      for (var i = 1; i <= 4; i++) 'ppt/slides/slide$i.xml': '$_ct.presentationml.slide+xml',
      'ppt/notesSlides/notesSlide1.xml': '$_ct.presentationml.notesSlide+xml',
      'ppt/comments/comment1.xml': '$_ct.presentationml.comments+xml',
      'ppt/commentAuthors.xml': '$_ct.presentationml.commentAuthors+xml',
      'ppt/charts/chart1.xml': _chartType,
      for (final e in _dgmTypes.entries) 'ppt/diagrams/${e.key}1.xml': e.value,
    }),
    '_rels/.rels': _rels({'a': ('officeDocument', 'ppt/presentation.xml')}),
    'ppt/webext.xml': _webextPart,
    'ppt/presentation.xml': '$_head<p:presentation $pm><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="m"/></p:sldMasterIdLst><p:sldIdLst>${[for (var i = 1; i <= 4; i++) '<p:sldId id="${255 + i}" r:id="s$i"/>'].join()}</p:sldIdLst><p:sldSz cx="9144000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/>'
        '<p:custShowLst><p:custShow name="Short" id="0"><p:sldLst><p:sld r:id="s1"/></p:sldLst></p:custShow></p:custShowLst>'
        '<p:extLst><p:ext uri="{521415D9-36F7-43E2-AB2F-B90AF26B5E84}"><p14:sectionLst xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main"><p14:section name="Opening" id="{11111111-1111-1111-1111-111111111111}"><p14:sldIdLst>${[for (var i = 1; i <= 4; i++) '<p14:sldId id="${255 + i}"/>'].join()}</p14:sldIdLst></p14:section></p14:sectionLst></p:ext></p:extLst></p:presentation>',
    'ppt/_rels/presentation.xml.rels': _rels({
      'wx': (_webext, 'webext.xml'),
      'm': ('slideMaster', 'slideMasters/slideMaster1.xml'),
      for (var i = 1; i <= 4; i++) 's$i': ('slide', 'slides/slide$i.xml'),
      'ca': ('commentAuthors', 'commentAuthors.xml'),
      't': ('theme', 'theme/theme1.xml'),
      if (macros) 'vba': ('http://schemas.microsoft.com/office/2006/relationships/vbaProject', 'vbaProject.bin'),
    }),
    'ppt/theme/theme1.xml': '$_head<a:theme $_ns name="Plain"><a:themeElements>$theme<a:fmtScheme name="s"><a:fillStyleLst>$fill$fill$fill</a:fillStyleLst><a:lnStyleLst>$line$line$line</a:lnStyleLst><a:effectStyleLst>$effect$effect$effect</a:effectStyleLst><a:bgFillStyleLst>$fill$fill$fill</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>',
    'ppt/slideMasters/slideMaster1.xml': '$_head<p:sldMaster $pm><p:cSld><p:spTree>$tree</p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="l"/></p:sldLayoutIdLst></p:sldMaster>',
    'ppt/slideMasters/_rels/slideMaster1.xml.rels': _rels({'l': ('slideLayout', '../slideLayouts/slideLayout1.xml'), 't': ('theme', '../theme/theme1.xml')}),
    'ppt/slideLayouts/slideLayout1.xml': '$_head<p:sldLayout $pm type="blank"><p:cSld name="Blank"><p:spTree>$tree</p:spTree></p:cSld></p:sldLayout>',
    'ppt/slideLayouts/_rels/slideLayout1.xml.rels': _rels({'m': ('slideMaster', '../slideMasters/slideMaster1.xml')}),
    'ppt/slides/slide1.xml': slide(
        '${text(2, 'Harbour slides', 457200, ph: '<p:ph type="title"/>')}${text(3, 'With a comment and notes', 1600200)}', '<p:transition spd="med"><p:fade/></p:transition>$timing'),
    'ppt/slides/_rels/slide1.xml.rels': _rels({'l': ('slideLayout', '../slideLayouts/slideLayout1.xml'), 'n': ('notesSlide', '../notesSlides/notesSlide1.xml'), 'c': ('comments', '../comments/comment1.xml')}),
    'ppt/slides/slide2.xml': slide(
        '<p:pic><p:nvPicPr><p:cNvPr id="2" name="Picture"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="pic"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>${xfrm(457200, 914400)}<a:prstGeom prst="rect"/></p:spPr></p:pic>'
        '${frame(3, 1600200, _graphic(3, 'chart', '<c:chart r:id="chart"/>'))}'
        '${frame(4, 3200400, _graphic(4, 'table', '<a:tbl><a:tblGrid><a:gridCol w="4114800"/><a:gridCol w="4114800"/></a:tblGrid><a:tr h="370840"><a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>Left</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc><a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>Right</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc></a:tr></a:tbl>'))}',
        '<p:transition spd="fast"><p:cut/></p:transition>'),
    'ppt/slides/_rels/slide2.xml.rels': _rels({'l': ('slideLayout', '../slideLayouts/slideLayout1.xml'), 'pic': ('image', '../media/image1.png'), 'chart': ('chart', '../charts/chart1.xml')}),
    'ppt/slides/slide3.xml': slide(frame(2, 1600200, _graphic(2, 'diagram', '<dgm:relIds r:dm="dd" r:lo="dl" r:qs="dq" r:cs="dc"/>')), '<p:transition><p:wipe dir="d"/></p:transition>'),
    'ppt/slides/_rels/slide3.xml.rels': _rels({
      'l': ('slideLayout', '../slideLayouts/slideLayout1.xml'),
      'dd': ('diagramData', '../diagrams/data1.xml'),
      'dl': ('diagramLayout', '../diagrams/layout1.xml'),
      'dq': ('diagramQuickStyle', '../diagrams/quickStyle1.xml'),
      'dc': ('diagramColors', '../diagrams/colors1.xml'),
    }),
    'ppt/slides/slide4.xml': slide(
        '${text(2, 'Hidden slide', 457200)}<p:pic><p:nvPicPr><p:cNvPr id="4" name="clip.mp4"/><p:cNvPicPr/><p:nvPr><a:videoFile r:link="video"/></p:nvPr></p:nvPicPr><p:blipFill><a:blip r:embed="pic"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>${xfrm(3000000, 914400)}<a:prstGeom prst="rect"/></p:spPr></p:pic><p:sp><p:nvSpPr><p:cNvPr id="3" name="Link"><a:hlinkClick r:id="link"/></p:cNvPr><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>${xfrm(2000000, 685800)}<a:prstGeom prst="rect"/></p:spPr></p:sp>', '', 'show="0"'),
    'ppt/slides/_rels/slide4.xml.rels': _rels({'l': ('slideLayout', '../slideLayouts/slideLayout1.xml'), 'link': ('hyperlink', 'https://example.org/'), 'video': ('video', '../media/clip.mp4'), 'pic': ('image', '../media/image1.png')}),
    'ppt/notesSlides/notesSlide1.xml': '$_head<p:notes $pm><p:cSld><p:spTree>$tree<p:sp><p:nvSpPr><p:cNvPr id="2" name="Notes"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:t>Say this aloud</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:notes>',
    'ppt/notesSlides/_rels/notesSlide1.xml.rels': _rels({'s': ('slide', '../slides/slide1.xml')}),
    'ppt/commentAuthors.xml': '$_head<p:cmAuthorLst $pm><p:cmAuthor id="0" name="Ann" initials="A" lastIdx="1" clrIdx="0"/></p:cmAuthorLst>',
    'ppt/comments/comment1.xml': '$_head<p:cmLst $pm><p:cm authorId="0" dt="2026-01-02T10:00:00.000" idx="1"><p:pos x="10" y="10"/><p:text>Shorter title?</p:text></p:cm></p:cmLst>',
    'ppt/media/image1.png': _png,
    'ppt/charts/chart1.xml': _chartWithBook(),
    'ppt/charts/_rels/chart1.xml.rels': _rels({'book': ('package', '../embeddings/chart1.xlsx')}),
    'ppt/embeddings/chart1.xlsx': _smallBook(),
    'ppt/media/clip.mp4': [0, 0, 0, 24, 102, 116, 121, 112, 109, 112, 52, 50, 0, 0, 0, 0, 109, 112, 52, 50, 105, 115, 111, 109],
    ..._diagram('ppt/diagrams'),
    if (macros) 'ppt/vbaProject.bin': _vba,
  });
}
