// What an Office file holds, counted, so that a file written back can be
// compared with the one that was opened and nothing goes missing unsaid.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cells.dart';
import 'media.dart';

/// The formats that are a zip of XML, which is what can be looked into.
const ooxml = {'docx', 'docm', 'dotx', 'dotm', 'xlsx', 'xlsm', 'xltx', 'xltm', 'pptx', 'pptm', 'potx', 'ppsx'};

/// The parts of a zip by name; null if it is not one (a locked Office file is
/// not), or too large to be looked through.
Map<String, Uint8List>? unzip(Uint8List bytes) {
  try {
    final data = ByteData.sublistView(bytes);
    var end = bytes.length - 22;
    while (end >= 0 && data.getUint32(end, Endian.little) != 0x06054b50) {
      end--;
    }
    if (end < 0) return null;
    var at = data.getUint32(end + 16, Endian.little);
    final count = data.getUint16(end + 10, Endian.little);
    final out = <String, Uint8List>{};
    var total = 0;
    for (var i = 0; i < count; i++) {
      if (data.getUint32(at, Endian.little) != 0x02014b50) return null;
      final method = data.getUint16(at + 10, Endian.little);
      final packed = data.getUint32(at + 20, Endian.little);
      final size = data.getUint32(at + 24, Endian.little);
      final nameLength = data.getUint16(at + 28, Endian.little);
      final skip = data.getUint16(at + 30, Endian.little) + data.getUint16(at + 32, Endian.little);
      final local = data.getUint32(at + 42, Endian.little);
      final name = utf8.decode(bytes.sublist(at + 46, at + 46 + nameLength), allowMalformed: true);
      final start = local + 30 + data.getUint16(local + 26, Endian.little) + data.getUint16(local + 28, Endian.little);
      total += size;
      // A file made to fill memory, or one too big to compare: said to be
      // unchecked, never half checked.
      if (total > 1 << 30 || (size > 256 << 20 && name.endsWith('.xml'))) return null;
      final raw = Uint8List.sublistView(bytes, start, start + packed);
      out[name] = size > 256 << 20
          ? Uint8List(0) // A film or a picture; only its being there counts.
          : method == 0
              ? raw
              : Uint8List.fromList(ZLibDecoder(raw: true).convert(raw));
      at += 46 + nameLength + skip;
    }
    return out;
  } catch (_) {
    return null;
  }
}

/// How many of each thing a file holds, by the name the user is told, and the
/// words, styles and fonts in it.
class Inventory {
  final counts = <String, int>{};
  final words = <String>{};
  final styles = <String>{};
  final fonts = <String>{};

  /// The kinds of relationship between parts, for what has no name here.
  final kinds = <String>{};

  /// A workbook's sheets, cell by cell.
  List<Sheet> book = const [];

  void add(String what, int n) {
    if (n > 0) counts[what] = (counts[what] ?? 0) + n;
  }
}

Inventory? inventory(Uint8List bytes) {
  final parts = unzip(bytes);
  if (parts == null) return null;
  final inv = Inventory();
  final styleNames = <String, String>{};
  final usedStyles = <String>{};

  int count(String text, String pattern) => RegExp(pattern).allMatches(text).length;

  if (parts.containsKey('xl/workbook.xml')) inv.book = sheets(parts);

  for (final MapEntry(key: name, value: body) in parts.entries) {
    void part(String what, String pattern) {
      if (RegExp(pattern).hasMatch(name)) inv.add(what, 1);
    }

    // Charts, diagrams and objects are counted where a page points at them: a
    // part left behind in the zip that nothing shows is as good as gone.
    part('newer kinds of chart', r'/charts/chartEx\d*\.xml$');
    part('pivot tables', r'/pivotTables/[^/]*\.xml$');
    part('tables that Excel formats and filters', r'^xl/tables/[^/]*\.xml$');
    part('macros', r'vbaProject\.bin$');
    part('fonts carried inside the file', r'/fonts/[^/]*\.(odttf|ttf|fntdata)$');
    part('form controls', r'/(activeX|ctrlProps)/[^/]*\.xml$');
    part('links to other workbooks', r'^xl/externalLinks/[^/]*\.xml$');
    part('data connections', r'^xl/connections\.xml$');
    part('a digital signature', r'^_xmlsignatures/sig\d*\.xml$');
    part('slicers or timelines', r'/(slicers|timelines)/[^/]*\.xml$');
    part('threaded comments', r'/threadedComments/');
    part('data kept for other programs', r'^customXml/item\d+\.xml$');
    part('slide masters', r'^ppt/slideMasters/[^/]*\.xml$');

    if (name.endsWith('.rels')) {
      for (final m in RegExp(r'<Relationship [^>]*?Type="[^"]*/([^"/]+)"').allMatches(utf8.decode(body, allowMalformed: true))) {
        inv.kinds.add(m[1]!);
      }
    }
    if (!name.endsWith('.xml') && !name.endsWith('.vml')) continue;
    // What an older program would be shown in its place is not a second one.
    final xml = utf8.decode(body, allowMalformed: true).replaceAll(RegExp(r'<mc:Fallback[ >].*?</mc:Fallback>', dotAll: true), '');

    for (final (what, pattern) in const [
      ('charts', r'<c:chart [^>]*r:id='),
      ('SmartArt diagrams', r'<dgm:relIds '),
      ('embedded files or objects', r'<o:OLEObject |<p:oleObj |<oleObject '),
      ('chart data series', r'<c:ser>'),
      ('the data sheets inside charts', r'<c:externalData '),
      ('videos or sounds on slides', r'<a:(videoFile|audioFile) '),
    ]) {
      inv.add(what, count(xml, pattern));
    }
    for (final m in RegExp(r'<c:(area|bar|line|pie|doughnut|scatter|radar|bubble|stock|surface)(?:3D)?Chart>').allMatches(xml)) {
      inv.add('${m[1]} charts', 1);
    }

    // LibreOffice writes "Footer" into the empty footer place of the layouts
    // it makes, and leaves it out the next time: a stand-in, nobody's words.
    final standsIn = name.startsWith('ppt/slideLayouts/') || name.startsWith('ppt/slideMasters/');
    final footless = name.startsWith('ppt/slideLayouts/')
        ? xml.replaceAllMapped(RegExp(r'<p:sp>(?:(?!</p:sp>).)*?<p:ph type="ftr"(?:(?!</p:sp>).)*?</p:sp>', dotAll: true), (m) => m[0]!.replaceAll('<a:t>Footer</a:t>', ''))
        : xml;
    // Nor are the lines a master or layout shows where words will come.
    final theirs = standsIn ? footless.replaceAll(RegExp(r'<a:t>(Click to edit the (title|outline) text format|(Second|Third|Fourth|Fifth|Sixth|Seventh) Outline Level)</a:t>'), '') : footless;

    // What a field shows is worked out again (today's date, a page number):
    // the field itself is counted below.
    final shown = theirs
        .replaceAll(RegExp(r'<w:fldChar w:fldCharType="separate"\s*/>.*?<w:fldChar w:fldCharType="end"', dotAll: true), '')
        .replaceAll(RegExp(r'<w:fldSimple .*?</w:fldSimple>|<a:fld .*?</a:fld>', dotAll: true), '');

    for (final m in RegExp(r'<(?:w:t|w:delText|a:t|t)(?: [^>]*)?>([^<]*)<').allMatches(shown)) {
      // "<header>" and the like are a page's stand-ins, not its words.
      inv.words.addAll(unescape(m[1]!).split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !(w.startsWith('<') && w.endsWith('>'))));
    }
    // Not the font noted at the end of a paragraph for words still to come:
    // nothing is written in it, and LibreOffice notes another the next time.
    final written = xml.replaceAll(RegExp(r'<a:endParaRPr\b[^>]*?(?:/>|>.*?</a:endParaRPr>)', dotAll: true), '');
    for (final m in RegExp(r'<(?:w:rFonts [^>]*?w:ascii|a:latin [^>]*?typeface|rFont [^>]*?val)="([^"+][^"]*)"').allMatches(written)) {
      if (!name.contains('theme') && !name.endsWith('styles.xml') && !name.contains('Master') && !name.contains('slideLayout')) inv.fonts.add(m[1]!);
    }
    inv.add('pictures', count(xml, r'<a:blip [^>]*r:(embed|link)=|<v:imagedata '));
    inv.add('links', count(xml, r'<w:hyperlink |<a:hlinkClick [^>]*r:id="[^"]|<hyperlink [^>]*ref='));

    if (name.startsWith('word/')) {
      if (name == 'word/styles.xml') {
        for (final m in RegExp(r'<w:style [^>]*w:styleId="([^"]*)"[^>]*>\s*<w:name w:val="([^"]*)"').allMatches(xml)) {
          styleNames[m[1]!] = m[2]!;
        }
        continue;
      }
      for (final m in RegExp(r'<w:(?:pStyle|rStyle|tblStyle) w:val="([^"]*)"').allMatches(xml)) {
        usedStyles.add(m[1]!);
      }
      inv.add('comments', count(xml, r'<w:comment '));
      inv.add('tracked changes', trackedChanges(xml));
      inv.add('footnotes', count(xml, r'<w:footnoteReference '));
      inv.add('endnotes', count(xml, r'<w:endnoteReference '));
      for (final m in RegExp(r'<w:instrText[^>]*>\s*([A-Za-z]+)|<w:fldSimple [^>]*w:instr="\s*([A-Za-z]+)').allMatches(xml)) {
        final field = (m[1] ?? m[2]!).toUpperCase();
        if (field != 'HYPERLINK') inv.add('$field fields', 1);
      }
      inv.add('content controls (form boxes)', count(xml, r'<w:sdt>'));
      inv.add('bookmarks', count(xml, r'<w:bookmarkStart (?![^>]*w:name="_)'));
      inv.add('equations', count(xml, r'<m:oMath>'));
      inv.add('text boxes', count(xml, r'<wps:txbx>|<v:textbox[ >]'));
      inv.add('tables', count(xml, r'<w:tbl>'));
    } else if (name.startsWith('xl/')) {
      if (name.startsWith('xl/comments')) inv.add('comments', count(xml, r'<comment '));
      if (name == 'xl/workbook.xml') {
        inv.add('sheets', count(xml, r'<sheet '));
        inv.add('named ranges', count(xml, r'<definedName (?![^>]*name="_xlnm)'));
        inv.add('workbook protection', count(xml, r'<workbookProtection [^>]*(Password|HashValue|lockStructure="(1|true)")'));
      }
      if (name.startsWith('xl/worksheets/')) {
        for (final m in RegExp(r'<(?:x14:)?cfRule [^>]*type="([A-Za-z]+)"').allMatches(xml)) {
          inv.add('conditional formats', 1);
          if (const {'colorScale', 'dataBar', 'iconSet'}.contains(m[1])) inv.add('${m[1]} formats', 1);
        }
        inv.add('data validation rules', count(xml, r'<(x14:)?dataValidation '));
        inv.add('formulas', count(xml, r'<f[ >/]'));
        inv.add('merged cells', count(xml, r'<mergeCell '));
        inv.add('frozen panes', count(xml, r'state="frozen'));
        inv.add('filters', count(xml, r'<autoFilter '));
        inv.add('sparklines', count(xml, r'<x14:sparkline>'));
        inv.add('sheet protection', count(xml, r'<sheetProtection [^>]*sheet="(1|true)"'));
      }
      if (name.startsWith('xl/drawings/')) inv.add('shapes', count(xml, r'<xdr:sp[ >]'));
    } else if (name.startsWith('ppt/')) {
      if (RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(name)) {
        inv.add('slides', 1);
        for (final m in RegExp(r'<p:transition\b[^>]*?(?<!/)>\s*<p\d*:(?!sndAc|extLst)([A-Za-z]+)').allMatches(xml)) {
          inv.add('${m[1]} transitions', 1);
        }
        inv.add('transition sounds', count(xml, r'<p:sndAc>'));
        inv.add('animations', count(xml, r'<p:(anim|animEffect|animMotion|animRot|animScale|animClr|set)[ >]'));
        inv.add('tables', count(xml, r'<a:tbl>'));
        inv.add('hidden slides', count(xml, r'<p:sld [^>]*show="(0|false)"'));
      }
      if (name.startsWith('ppt/notesSlides/')) {
        inv.add('speaker notes', RegExp(r'type="body".*?<a:t>[^<]', dotAll: true).hasMatch(xml) ? 1 : 0);
      }
      if (name.startsWith('ppt/comments/')) inv.add('comments', count(xml, r'<(p|p188):cm '));
      if (name == 'ppt/presentation.xml') {
        inv.add('slide sections', count(xml, r'<p14:section '));
        inv.add('custom shows', count(xml, r'<p:custShow '));
      }
    }
    if (name == 'docProps/custom.xml') inv.add('custom document properties', count(xml, r'<property '));
  }
  for (final id in usedStyles) {
    final named = styleNames[id];
    if (named != null) inv.styles.add(named.toLowerCase());
  }
  return inv;
}

/// The tracked changes of a page of a Word file, as a reader counts them:
/// insertions or removals by one person with no untouched words between are
/// one, in however many pieces a program writes them. (LibreOffice joins the
/// pieces of one writing, which loses nothing.)
int trackedChanges(String xml) {
  var n = 0, inside = 0;
  String? last;
  for (final m in RegExp(r'<w:(ins|del|moveFrom|moveTo|rPrChange|pPrChange)\b([^>]*?)(/?)>|</w:(ins|del|moveFrom|moveTo)>|<w:(?:t|delText)(?: [^>]*)?>[^<]').allMatches(xml)) {
    if (m[4] != null) {
      inside--;
    } else if (m[1] == null) {
      if (inside == 0) last = null;
    } else {
      final author = RegExp(r'w:author="([^"]*)"').firstMatch(m[2]!)?[1];
      final format = m[1]!.endsWith('Change');
      if (!format && m[3]!.isEmpty) inside++;
      if (author == null) continue;
      // A change of how something looks is each its own.
      final who = '${m[1]} $author';
      if (format || who != last) n++;
      if (!format) last = who;
    }
  }
  return n;
}

/// Kinds of part that are either counted by name above, or written anew by
/// every program that saves (indexes, settings, thumbnails): their going says
/// nothing. Any other kind that is gone is told of.
const _knownKinds = {
  'officeDocument', 'core-properties', 'extended-properties', 'custom-properties', 'thumbnail', //
  'styles', 'stylesWithEffects', 'theme', 'themeOverride', 'settings', 'webSettings', 'fontTable', 'numbering', //
  'sharedStrings', 'calcChain', 'printerSettings', 'volatileDependencies', 'sheetMetadata', //
  'presProps', 'viewProps', 'tableStyles', 'notesMaster', 'notesSlide', 'handoutMaster', 'commentAuthors', 'authors', //
  'worksheet', 'slide', 'slideLayout', 'slideMaster', 'drawing', 'vmlDrawing', 'header', 'footer', //
  'chartStyle', 'chartColorStyle', 'chartUserShapes', //
  'chart', 'comments', 'commentsExtended', 'commentsIds', 'commentsExtensible', 'people', 'footnotes', 'endnotes', //
  'table', 'pivotTable', 'pivotCacheDefinition', 'pivotCacheRecords', 'externalLink', 'externalLinkPath', 'hyperlink', //
  'vbaProject', 'diagramData', 'diagramLayout', 'diagramQuickStyle', 'diagramColors', 'diagramDrawing', //
  'package', 'oleObject', 'image', 'video', 'audio', 'media', 'font', 'control', 'ctrlProp', 'activeXControlBinary', //
  'slicer', 'slicerCache', 'timeline', 'timelineCacheDefinition', 'threadedComment', 'person', //
  'customXml', 'customXmlProps', 'connections', 'queryTable', 'origin', 'signature',
};

/// What [before] held that [after] does not, in words for the user.
List<String> losses(Inventory before, Inventory after) {
  // A changed number is worse than anything lost beside it: first.
  final out = <String>[...cellChanges(before.book, after.book)];
  for (final MapEntry(key: what, value: n) in before.counts.entries) {
    final left = after.counts[what] ?? 0;
    if (left < n) out.add(left == 0 ? what : 'some $what (${n - left} of $n)');
  }
  String some(Iterable<String> all) => all.take(3).join(', ') + (all.length > 3 ? '…' : '');
  final words = before.words.difference(after.words);
  if (words.isNotEmpty) out.add('some text (${some(words)})');
  // LibreOffice's own name for what a text box holds, not one the user chose.
  final styles = before.styles.difference(after.styles)..remove('frame contents');
  if (styles.isNotEmpty) out.add('styles (${some(styles)})');
  final fonts = before.fonts.difference(after.fonts);
  if (fonts.isNotEmpty) out.add('the font choice ${some(fonts)}');
  final gone = before.kinds.difference(after.kinds).difference(_knownKinds);
  if (gone.isNotEmpty) out.add('something Foundry does not recognise (${some(gone)})');
  return out;
}

/// [made], written from [original] with nothing changed, compared with it.
/// Null if [original] cannot be looked into.
List<String>? compareFiles(String original, String made) {
  final before = inventory(File(original).readAsBytesSync());
  if (before == null) return null;
  final after = inventory(File(made).readAsBytesSync());
  return after == null ? null : losses(before, after);
}

/// How one slide comes on in the show: [transition] is PowerPoint's name for
/// it ("fade", "cut", "wipe"…), null when it has none.
class SlideInfo {
  const SlideInfo({this.hidden = false, this.notes = '', this.media = const []});
  final bool hidden;
  final List<SlideMedia> media;

  /// The speaker's notes, a line to each paragraph.
  final String notes;
}

/// The words of a notes page: its body's paragraphs.
String notesText(String xml) {
  for (final shape in RegExp(r'<p:sp>.*?</p:sp>', dotAll: true).allMatches(xml)) {
    if (!RegExp(r'<p:ph\b[^>]*type="body"').hasMatch(shape[0]!)) continue;
    return [
      for (final p in RegExp(r'<a:p>.*?</a:p>|<a:p/>', dotAll: true).allMatches(shape[0]!))
        unescape(RegExp(r'<a:t>([^<]*)</a:t>|<a:br\b').allMatches(p[0]!).map((m) => m[1] ?? '\n').join()),
    ].join('\n').trim();
  }
  return '';
}

/// The slides of a .pptx in the order they are shown.
List<SlideInfo> slideShow(Uint8List pptx) {
  final parts = unzip(pptx);
  if (parts == null) return const [];
  String text(String name) => utf8.decode(parts[name] ?? Uint8List(0), allowMalformed: true);
  String? attribute(String tag, String name) => RegExp('\\s$name="([^"]*)"').firstMatch(tag)?[1];
  final targets = {
    for (final m in RegExp(r'<Relationship [^>]*>').allMatches(text('ppt/_rels/presentation.xml.rels')))
      attribute(m[0]!, 'Id'): attribute(m[0]!, 'Target')?.replaceFirst('/ppt/', ''),
  };
  final page = RegExp(r'<p:sldSz [^>]*>').firstMatch(text('ppt/presentation.xml'))?[0] ?? '';
  final wide = int.tryParse(attribute(page, 'cx') ?? '') ?? 0, high = int.tryParse(attribute(page, 'cy') ?? '') ?? 0;
  return [
    for (final m in RegExp(r'<p:sldId [^>]*>').allMatches(text('ppt/presentation.xml')))
      () {
        final slide = targets[attribute(m[0]!, 'r:id')] ?? '';
        final xml = text('ppt/$slide');
        final rels = text('ppt/${slide.replaceFirst('slides/', 'slides/_rels/')}.rels');
        final notes = RegExp(r'Target="(?:\.\./|/ppt/)(notesSlides/[^"]+)"').firstMatch(rels)?[1];
        final media = <SlideMedia>[];
        for (final pic in RegExp(r'<p:pic>.*?</p:pic>', dotAll: true).allMatches(xml)) {
          final file = RegExp(r'<a:(video|audio)File [^>]*r:link="([^"]*)"').firstMatch(pic[0]!);
          final off = RegExp(r'<a:off x="(-?\d+)" y="(-?\d+)"').firstMatch(pic[0]!);
          final ext = RegExp(r'<a:ext cx="(\d+)" cy="(\d+)"').firstMatch(pic[0]!);
          if (file == null || off == null || ext == null || wide <= 0 || high <= 0) continue;
          final target = RegExp('Id="${RegExp.escape(file[2]!)}"[^>]*Target="(?:\\.\\./|/ppt/)(media/[^"]+)"').firstMatch(rels)?[1];
          final bytes = parts['ppt/$target'];
          if (bytes == null) continue;
          media.add(SlideMedia(int.parse(off[1]!) / wide, int.parse(off[2]!) / high, int.parse(ext[1]!) / wide, int.parse(ext[2]!) / high, file[1] == 'video', bytes));
        }
        return SlideInfo(hidden: RegExp(r'<p:sld [^>]*show="(0|false)"').hasMatch(xml), notes: notes == null ? '' : notesText(text('ppt/$notes')), media: media);
      }(),
  ];
}
