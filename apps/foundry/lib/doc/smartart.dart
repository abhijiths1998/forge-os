// SmartArt. LibreOffice has none of its own: before it sees a presentation,
// each diagram is made the group of shapes PowerPoint drew of it, and when it
// has written the file again the group is made the diagram once more. A
// diagram left alone goes back exactly as it was; changed words are changed
// in it; one Foundry made is built anew from its shapes.
import 'dart:math';

import 'zip.dart';

/// What can be inserted, by PowerPoint's name for its layout.
const smartKinds = {
  'Basic list': 'default',
  'Basic process': 'process1',
  'Basic cycle': 'cycle2',
  'Hierarchy': 'hierarchy1',
};

/// The name a group made by [smartPaste] goes by.
const smartName = 'fndSmart-';
const _keptName = 'fndKeep-';

const _nsA = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const _nsDgm = 'http://schemas.openxmlformats.org/drawingml/2006/diagram';
const _nsDsp = 'http://schemas.microsoft.com/office/drawing/2008/diagram';
const _nsR = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

/// The five parts of a diagram: the reference's name, the file, what kind of
/// relationship and of content.
const _parts = [
  ('dm', 'data', '$_nsR/diagramData', 'application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml'),
  ('lo', 'layout', '$_nsR/diagramLayout', 'application/vnd.openxmlformats-officedocument.drawingml.diagramLayout+xml'),
  ('qs', 'quickStyle', '$_nsR/diagramQuickStyle', 'application/vnd.openxmlformats-officedocument.drawingml.diagramStyle+xml'),
  ('cs', 'colors', '$_nsR/diagramColors', 'application/vnd.openxmlformats-officedocument.drawingml.diagramColors+xml'),
  ('', 'drawing', 'http://schemas.microsoft.com/office/2007/relationships/diagramDrawing', 'application/vnd.ms-office.drawingml.diagramDrawing+xml'),
];

/// A diagram as it was in the opened file.
class KeptDiagram {
  KeptDiagram(this.frame, this.parts, this.words);

  /// The <p:graphicFrame> on the slide.
  final String frame;

  /// data, layout, quickStyle, colors and drawing, by those names.
  final Map<String, String> parts;

  /// Each shape's words, in the group's order.
  final List<String> words;

  Map<String, Object> toJson() => {'frame': frame, 'parts': parts, 'words': words};
  static KeptDiagram fromJson(Map<String, dynamic> j) =>
      KeptDiagram('${j['frame']}', (j['parts'] as Map).cast<String, String>(), (j['words'] as List).cast<String>());
}

String _escape(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

String? _attr(String tag, String name) => RegExp('\\s$name="([^"]*)"').firstMatch(tag)?[1];

/// The items of what was typed: a line each, indented ones under the line
/// above.
List<(int, String)> smartItems(String typed) {
  final out = <(int, String)>[];
  for (final line in typed.split('\n')) {
    if (line.trim().isEmpty) continue;
    final indent = RegExp(r'^[ \t]*').firstMatch(line)![0]!.replaceAll('\t', '  ').length;
    // No deeper than one under the line above.
    final level = out.isEmpty ? 0 : min(indent ~/ 2 + (indent == 1 ? 1 : 0), out.last.$1 + 1);
    out.add((level, line.trim()));
  }
  return out;
}

/// A drawing LibreOffice can paste: a group of shapes laid out as [kind], to
/// fill [width] by [height] centimetres.
String smartPaste(String kind, List<(int, String)> items, double width, double height, String name) {
  final shapes = StringBuffer();
  String cm(double v) => '${v.toStringAsFixed(3)}cm';
  void box(double x, double y, double w, double h, String type, String words, [double turn = 0]) {
    final (style, path) = switch (type) {
      'ellipse' => ('node', 'U 10800 10800 10800 10800 0 360 Z N'),
      'right-arrow' => ('arrow', 'M 0 5400 L 12600 5400 12600 0 21600 10800 12600 21600 12600 16200 0 16200 Z N'),
      _ => ('node', 'M 0 0 L 21600 0 21600 21600 0 21600 Z N'),
    };
    // Turned about its middle: LibreOffice turns about the corner, then moves.
    final at = turn == 0
        ? 'svg:x="${cm(x)}" svg:y="${cm(y)}"'
        : 'draw:transform="rotate(${(-turn).toStringAsFixed(4)}) translate(${cm(x + w / 2 - (w / 2 * cos(turn) - h / 2 * sin(turn)))} ${cm(y + h / 2 - (w / 2 * sin(turn) + h / 2 * cos(turn)))})"';
    shapes.write('<draw:custom-shape draw:style-name="$style" svg:width="${cm(w)}" svg:height="${cm(h)}" $at>'
        '<text:p text:style-name="middle">${_escape(words)}</text:p><draw:enhanced-geometry svg:viewBox="0 0 21600 21600" draw:type="$type" draw:enhanced-path="$path"/></draw:custom-shape>');
  }

  final n = items.length;
  switch (smartKinds[kind]) {
    case 'process1':
      final w = width / (n + (n - 1) * 0.45), h = min(height, w * 0.6);
      for (var i = 0; i < n; i++) {
        final x = i * w * 1.45;
        box(x, (height - h) / 2, w, h, 'round-rectangle', items[i].$2);
        if (i < n - 1) box(x + w * 1.07, height / 2 - w * 0.15, w * 0.31, w * 0.3, 'right-arrow', '');
      }
    case 'cycle2':
      final size = min(height, width) / (n > 4 ? 4 : 3.2), radius = (min(height, width) - size) / 2;
      (double, double) at(double angle) => (width / 2 + radius * cos(angle), height / 2 + radius * sin(angle));
      for (var i = 0; i < n; i++) {
        final angle = -pi / 2 + i * 2 * pi / n;
        final (x, y) = at(angle);
        box(x - size / 2, y - size / 2, size, size, 'ellipse', items[i].$2);
        if (n > 1) {
          final (ax, ay) = at(angle + pi / n);
          box(ax - size * 0.16, ay - size * 0.14, size * 0.32, size * 0.28, 'right-arrow', '', angle + pi / n + pi / 2);
        }
      }
    case 'hierarchy1':
      // Leaves side by side; each parent over the middle of its own.
      final parent = List<int>.filled(n, -1);
      for (var i = 1; i < n; i++) {
        for (var j = i - 1; j >= 0; j--) {
          if (items[j].$1 < items[i].$1) {
            parent[i] = j;
            break;
          }
        }
      }
      final x = List<double>.filled(n, 0);
      var leaves = 0;
      double place(int i) {
        final children = [for (var j = 0; j < n; j++) if (parent[j] == i) j];
        if (children.isEmpty) return x[i] = leaves++ + 0.0;
        final spots = [for (final c in children) place(c)];
        return x[i] = (spots.first + spots.last) / 2;
      }
      for (var i = 0; i < n; i++) {
        if (parent[i] < 0) place(i);
      }
      final levels = items.map((i) => i.$1).reduce(max) + 1;
      final w = width / (max(1, leaves) * 1.15), h = min(height / (levels * 1.6), w * 0.6);
      double left(int i) => x[i] * w * 1.15 + (width - (max(1, leaves) * 1.15 - 0.15) * w) / 2;
      double top(int i) => items[i].$1 * h * 1.6 + (height - (levels * 1.6 - 0.6) * h) / 2;
      for (var i = 0; i < n; i++) {
        box(left(i), top(i), w, h, 'rectangle', items[i].$2);
      }
      for (var i = 0; i < n; i++) {
        final p = parent[i];
        if (p < 0) continue;
        shapes.write('<draw:line draw:style-name="line" svg:x1="${cm(left(p) + w / 2)}" svg:y1="${cm(top(p) + h)}" svg:x2="${cm(left(i) + w / 2)}" svg:y2="${cm(top(i))}"/>');
      }
    default:
      final cols = sqrt(n).ceil(), rows = (n / cols).ceil();
      final w = width / (cols * 1.1 - 0.1), h = min(height / (rows * 1.1 - 0.1), w * 0.6);
      final top = (height - (rows * 1.1 - 0.1) * h) / 2;
      for (var i = 0; i < n; i++) {
        final inRow = i ~/ cols == rows - 1 ? n - (rows - 1) * cols : cols;
        final left = (width - (inRow * 1.1 - 0.1) * w) / 2;
        box(left + (i % cols) * w * 1.1, top + (i ~/ cols) * h * 1.1, w, h, 'rectangle', items[i].$2);
      }
  }
  final size = max(12, min(24, 40 - n * 3));
  String style(String id, String graphic, [String text = '']) => '<style:style style:name="$id" style:family="graphic"><style:graphic-properties $graphic/>$text</style:style>';
  const still = 'draw:auto-grow-height="false" draw:auto-grow-width="false" fo:wrap-option="wrap" draw:textarea-vertical-align="middle"';
  return '<?xml version="1.0" encoding="UTF-8"?><office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
      'xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" '
      'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" '
      'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" office:version="1.3"><office:automatic-styles>'
      '${style('node', 'draw:fill="solid" draw:fill-color="#4472c4" draw:stroke="none" $still', '<style:paragraph-properties fo:text-align="center"/><style:text-properties fo:color="#ffffff" fo:font-size="${size}pt"/>')}'
      '${style('arrow', 'draw:fill="solid" draw:fill-color="#a5b6dd" draw:stroke="none" $still')}'
      '${style('line', 'draw:fill="none" draw:stroke="solid" svg:stroke-color="#4472c4" svg:stroke-width="0.06cm"')}'
      '<style:style style:name="middle" style:family="paragraph"><style:paragraph-properties fo:text-align="center"/><style:text-properties fo:color="#ffffff" fo:font-size="${size}pt"/></style:style>'
      '</office:automatic-styles><office:body><office:drawing><draw:page draw:name="p"><draw:g draw:name="$name">$shapes</draw:g></draw:page></office:drawing></office:body></office:document-content>';
}

/// The <p:sp> of a group that carry words: its boxes, not its arrows or lines.
List<String> _nodes(String group) => [
      for (final m in RegExp(r'<p:sp>.*?</p:sp>', dotAll: true).allMatches(group))
        if (!RegExp(r'<a:prstGeom prst="(line|\w*[Aa]rrow\w*|\w*[Cc]onnector\w*)"').hasMatch(m[0]!)) m[0]!,
    ];

String _words(String shape) => [
      for (final p in RegExp(r'<a:p>.*?</a:p>|<a:p/>', dotAll: true).allMatches(shape))
        RegExp(r'<a:t>([^<]*)</a:t>').allMatches(p[0]!).map((m) => m[1]).join(),
    ].join('\n').trim();

/// Each element [tag] of [xml] that is not inside another of its kind.
Iterable<(int, int)> _outer(String xml, String tag) sync* {
  var depth = 0, start = 0;
  for (final m in RegExp('<$tag[ >]|</$tag>').allMatches(xml)) {
    if (m[0]!.startsWith('</')) {
      if (--depth == 0) yield (start, m.end);
    } else if (depth++ == 0) {
      start = m.start;
    }
  }
}

String _rels(String part) => part.replaceFirst('slides/', 'slides/_rels/') + '.rels';

/// In the file LibreOffice is about to read: every diagram of [slide] that has
/// a drawing becomes that drawing's shapes, and is remembered in [kept].
void unwrapDiagrams(Zip zip, String slide, Map<String, KeptDiagram> kept) {
  var xml = zip.text(slide);
  if (xml == null || !xml.contains('<dgm:relIds')) return;
  final rels = zip.text(_rels(slide)) ?? '';
  final targets = {
    for (final m in RegExp(r'<Relationship [^>]*>').allMatches(rels))
      _attr(m[0]!, 'Id'): 'ppt/${_attr(m[0]!, 'Target')!.replaceFirst(RegExp(r'^(\.\./|/ppt/)'), '')}',
  };
  for (final (start, end) in _outer(xml, 'p:graphicFrame').toList().reversed) {
    final frame = xml!.substring(start, end);
    final ids = RegExp(r'<dgm:relIds [^>]*>').firstMatch(frame)?[0];
    if (ids == null) continue;
    final parts = <String, String>{};
    for (final (ref, file, _, _) in _parts.take(4)) {
      final text = zip.text(targets[_attr(ids, 'r:$ref')] ?? '');
      if (text != null) parts[file] = text;
    }
    final drawingId = RegExp(r'<dsp:dataModelExt [^>]*relId="([^"]*)"').firstMatch(parts['data'] ?? '')?[1];
    final drawing = zip.text(targets[drawingId] ?? '');
    final off = RegExp(r'<a:off x="(-?\d+)" y="(-?\d+)"').firstMatch(frame);
    final ext = RegExp(r'<a:ext cx="(\d+)" cy="(\d+)"').firstMatch(frame);
    if (drawing == null || parts.length != 4 || off == null || ext == null) continue;
    parts['drawing'] = drawing;
    final x = int.parse(off[1]!), y = int.parse(off[2]!);
    final shapes = [
      for (final m in RegExp(r'<dsp:sp[ >].*?</dsp:sp>', dotAll: true).allMatches(drawing))
        m[0]!
            .replaceFirst(RegExp(r'<dsp:sp[^>]*>'), '<p:sp>')
            .replaceAll(RegExp(r'<dsp:txXfrm.*?</dsp:txXfrm>', dotAll: true), '')
            .replaceAll('</dsp:cNvSpPr></dsp:nvSpPr>', '</dsp:cNvSpPr><p:nvPr/></dsp:nvSpPr>')
            .replaceAll(RegExp(r'(<dsp:cNvSpPr[^>]*/>)</dsp:nvSpPr>'), r'$1<p:nvPr/></dsp:nvSpPr>')
            .replaceAll(RegExp(r'<dsp:cNvSpPr[^>]*/>(?=<p:nvPr/>)'), '<p:cNvSpPr/>')
            .replaceAll('<dsp:', '<p:')
            .replaceAll('</dsp:', '</p:')
            // Its place is within the diagram's frame.
            .replaceFirstMapped(RegExp(r'<a:off x="(-?\d+)" y="(-?\d+)"'), (o) => '<a:off x="${int.parse(o[1]!) + x}" y="${int.parse(o[2]!) + y}"'),
    ];
    if (shapes.isEmpty) continue;
    final old = RegExp(r'<p:cNvPr [^>]*name="([^"]*)"').firstMatch(frame)?[1] ?? '';
    final name = old.startsWith(smartName) && !kept.containsKey(old) ? old : '$_keptName${kept.length}-${slide.split('/').last.split('.').first}';
    var next = 1000 + kept.length * 100;
    final children = [for (final s in shapes) s.replaceFirst(RegExp(r'<p:cNvPr id="\d+"'), '<p:cNvPr id="${next++}"')];
    final size = 'cx="${ext[1]}" cy="${ext[2]}"';
    final group = '<p:grpSp><p:nvGrpSpPr><p:cNvPr id="${next++}" name="$name"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        '<p:grpSpPr><a:xfrm><a:off x="$x" y="$y"/><a:ext $size/><a:chOff x="$x" y="$y"/><a:chExt $size/></a:xfrm></p:grpSpPr>${children.join()}</p:grpSp>';
    kept[name] = KeptDiagram(frame, parts, [for (final s in _nodes(group)) _words(s)]);
    xml = xml.replaceRange(start, end, group);
  }
  zip.write(slide, xml!);
}

/// In the file LibreOffice wrote: the groups that are diagrams are diagrams
/// again.
void wrapDiagrams(Zip zip, String slide, Map<String, KeptDiagram> kept) {
  var xml = zip.text(slide);
  if (xml == null || !(xml.contains(smartName) || xml.contains(_keptName))) return;
  for (final (start, end) in _outer(xml, 'p:grpSp').toList().reversed) {
    final group = xml!.substring(start, end);
    final name = RegExp(r'<p:cNvPr [^>]*name="([^"]*)"').firstMatch(group)?[1] ?? '';
    if (!name.startsWith(smartName) && !name.startsWith(_keptName)) continue;
    final nodes = _nodes(group);
    if (nodes.isEmpty) continue;
    final words = [for (final s in nodes) _words(s)];
    final id = RegExp(r'<p:cNvPr id="(\d+)"').firstMatch(group)![1]!;
    final old = kept[name];
    final made = (old == null ? null : _reworded(old, words)) ?? (name.startsWith(smartName) ? _build(name, group, nodes, words) : null);
    // Somebody else's diagram with shapes added or taken stays a group.
    if (made == null) continue;
    final (frame, parts) = made;
    var n = 1;
    while (zip.has('ppt/diagrams/data$n.xml')) {
      n++;
    }
    var rels = zip.text(_rels(slide)) ?? '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"></Relationships>';
    var types = zip.text('[Content_Types].xml')!;
    var free = 1;
    String relation() {
      while (rels.contains('Id="rId$free"')) {
        free++;
      }
      return 'rId${free++}';
    }

    final ids = <String, String>{};
    final drawingId = relation();
    for (final (ref, file, type, content) in _parts) {
      final rel = file == 'drawing' ? drawingId : relation();
      ids[ref] = rel;
      rels = rels.replaceFirst('</Relationships>', '<Relationship Id="$rel" Type="$type" Target="../diagrams/$file$n.xml"/></Relationships>');
      types = types.replaceFirst('</Types>', '<Override PartName="/ppt/diagrams/$file$n.xml" ContentType="$content"/></Types>');
      var part = parts[file]!;
      if (file == 'data') part = part.replaceFirstMapped(RegExp(r'(<dsp:dataModelExt [^>]*relId=")[^"]*'), (m) => '${m[1]}$drawingId');
      zip.write('ppt/diagrams/$file$n.xml', part);
    }
    zip.write(_rels(slide), rels);
    zip.write('[Content_Types].xml', types);
    xml = xml.replaceRange(
        start,
        end,
        frame
            .replaceFirst(RegExp(r'<p:cNvPr id="\d+"'), '<p:cNvPr id="$id"')
            .replaceFirstMapped(RegExp(r'<dgm:relIds [^>]*>'), (m) => '<dgm:relIds xmlns:dgm="$_nsDgm" xmlns:r="$_nsR" r:dm="${ids['dm']}" r:lo="${ids['lo']}" r:qs="${ids['qs']}" r:cs="${ids['cs']}"/>')
            // Where the group has been moved to.
            .replaceFirst(RegExp(r'<p:xfrm>.*?</p:xfrm>', dotAll: true), _place(group)));
  }
  zip.write(slide, xml!);
}

String _place(String group) {
  final off = RegExp(r'<a:off x="-?\d+" y="-?\d+"/>').firstMatch(group)![0]!;
  final ext = RegExp(r'<a:ext cx="\d+" cy="\d+"/>').firstMatch(group)![0]!;
  return '<p:xfrm>$off$ext</p:xfrm>';
}

/// A remembered diagram with the words as they are now; null if its shapes are
/// not the ones it had.
(String, Map<String, String>)? _reworded(KeptDiagram old, List<String> words) {
  if (words.length != old.words.length) return null;
  final parts = Map.of(old.parts);
  for (var i = 0; i < words.length; i++) {
    final was = old.words[i], now = words[i];
    if (was == now) continue;
    // Words of one paragraph are changed where they are.
    if (was.contains('\n') || now.contains('\n') || !parts['data']!.contains('<a:t>$was</a:t>')) return null;
    for (final file in ['data', 'drawing']) {
      parts[file] = parts[file]!.replaceFirst('<a:t>$was</a:t>', '<a:t>$now</a:t>');
    }
  }
  return (old.frame, parts);
}

/// The diagram of a group Foundry made.
(String, Map<String, String>) _build(String name, String group, List<String> nodes, List<String> words) {
  final kind = name.substring(smartName.length).split('-').first;
  final urn = 'urn:microsoft.com/office/officeart/2005/8';
  const head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  // Hierarchy: a box is under the nearest one in the row above.
  (int, int) spot(String s) {
    final m = RegExp(r'<a:off x="(-?\d+)" y="(-?\d+)"').firstMatch(s)!;
    return (int.parse(m[1]!), int.parse(m[2]!));
  }

  final at = [for (final s in nodes) spot(s)];
  final parents = List<int>.filled(nodes.length, -1);
  if (kind == 'hierarchy1') {
    for (var i = 0; i < nodes.length; i++) {
      var best = -1;
      for (var j = 0; j < nodes.length; j++) {
        if (at[j].$2 >= at[i].$2 - 1000) continue;
        if (best < 0 || at[j].$2 > at[best].$2 + 1000 || ((at[j].$2 - at[best].$2).abs() <= 1000 && (at[j].$1 - at[i].$1).abs() < (at[best].$1 - at[i].$1).abs())) best = j;
      }
      parents[i] = best;
    }
  }
  String text(String words) =>
      '<dgm:t><a:bodyPr/><a:lstStyle/>${[for (final line in words.split('\n')) line.isEmpty ? '<a:p><a:endParaRPr/></a:p>' : '<a:p><a:r><a:t>$line</a:t></a:r></a:p>'].join()}</dgm:t>';
  final points = StringBuffer('<dgm:pt modelId="0" type="doc"><dgm:prSet loTypeId="$urn/layout/$kind" loCatId="list" qsTypeId="$urn/quickstyle/simple1" qsCatId="simple" csTypeId="$urn/colors/accent1_2" csCatId="accent1"/><dgm:spPr/>${text('')}</dgm:pt>');
  final links = StringBuffer();
  final order = <int, int>{};
  for (var i = 0; i < nodes.length; i++) {
    points.write('<dgm:pt modelId="${i + 1}"><dgm:prSet/><dgm:spPr/>${text(words[i])}</dgm:pt>');
    for (final (type, base) in [('parTrans', 1000), ('sibTrans', 2000)]) {
      points.write('<dgm:pt modelId="${base + i}" type="$type" cxnId="${3000 + i}"><dgm:prSet/><dgm:spPr/>${text('')}</dgm:pt>');
    }
    final parent = parents[i] + 1;
    final ord = order[parent] = (order[parent] ?? -1) + 1;
    links.write('<dgm:cxn modelId="${3000 + i}" srcId="$parent" destId="${i + 1}" srcOrd="$ord" destOrd="0" parTransId="${1000 + i}" sibTransId="${2000 + i}"/>');
  }
  final data = '$head<dgm:dataModel xmlns:dgm="$_nsDgm" xmlns:a="$_nsA"><dgm:ptLst>$points</dgm:ptLst><dgm:cxnLst>$links</dgm:cxnLst><dgm:bg/><dgm:whole/>'
      '<dgm:extLst><a:ext uri="http://schemas.microsoft.com/office/drawing/2008/diagram"><dsp:dataModelExt xmlns:dsp="$_nsDsp" relId="" minVer="$_nsDgm"/></a:ext></dgm:extLst></dgm:dataModel>';
  final alg = switch (kind) { 'process1' => 'lin', 'cycle2' => 'cycle', 'hierarchy1' => 'hierChild', _ => 'snake' };
  final layout = '$head<dgm:layoutDef xmlns:dgm="$_nsDgm" xmlns:a="$_nsA" uniqueId="$urn/layout/$kind"><dgm:title val=""/><dgm:desc val=""/>'
      '<dgm:layoutNode name="diagram"><dgm:alg type="$alg"/><dgm:shape/><dgm:presOf/><dgm:forEach name="each" axis="ch" ptType="node">'
      '<dgm:layoutNode name="node"><dgm:alg type="tx"/><dgm:shape type="rect"/><dgm:presOf axis="desOrSelf" ptType="node"/></dgm:layoutNode></dgm:forEach></dgm:layoutNode></dgm:layoutDef>';
  const colour = '<a:scrgbClr r="0" g="0" b="0"/>';
  final style = '$head<dgm:styleDef xmlns:dgm="$_nsDgm" xmlns:a="$_nsA" uniqueId="$urn/quickstyle/simple1"><dgm:title val=""/><dgm:desc val=""/>'
      '<dgm:styleLbl name="node1"><dgm:scene3d><a:camera prst="orthographicFront"/><a:lightRig rig="threePt" dir="t"/></dgm:scene3d><dgm:sp3d/><dgm:txPr/>'
      '<dgm:style><a:lnRef idx="2">$colour</a:lnRef><a:fillRef idx="1">$colour</a:fillRef><a:effectRef idx="0">$colour</a:effectRef><a:fontRef idx="minor"><a:schemeClr val="lt1"/></a:fontRef></dgm:style></dgm:styleLbl></dgm:styleDef>';
  final colors = '$head<dgm:colorsDef xmlns:dgm="$_nsDgm" xmlns:a="$_nsA" uniqueId="$urn/colors/accent1_2"><dgm:title val=""/><dgm:desc val=""/>'
      '<dgm:styleLbl name="node1"><dgm:fillClrLst meth="repeat"><a:schemeClr val="accent1"/></dgm:fillClrLst><dgm:linClrLst meth="repeat"><a:schemeClr val="lt1"/></dgm:linClrLst>'
      '<dgm:effectClrLst/><dgm:txLinClrLst/><dgm:txFillClrLst meth="repeat"><a:schemeClr val="lt1"/></dgm:txFillClrLst><dgm:txEffectClrLst/></dgm:styleLbl></dgm:colorsDef>';
  // The drawing: the shapes as they are, within the frame.
  final (x, y) = spot(group);
  var node = 0;
  final drawn = [
    for (final m in RegExp(r'<p:sp>.*?</p:sp>|<p:cxnSp>.*?</p:cxnSp>', dotAll: true).allMatches(group))
      () {
        var s = m[0]!;
        // A connector is a shape like any other here.
        s = s.replaceAll('p:nvCxnSpPr', 'p:nvSpPr').replaceAll('p:cxnSp>', 'p:sp>').replaceAll(RegExp(r'<p:cNvCxnSpPr\s*/>|<p:cNvCxnSpPr>.*?</p:cNvCxnSpPr>', dotAll: true), '<p:cNvSpPr/>');
        final isNode = nodes.contains(m[0]!);
        return s
            .replaceFirst('<p:sp>', '<p:sp modelId="${isNode ? ++node : 4000 + m.start}">')
            .replaceAll(RegExp(r'<p:nvPr\s*/>|<p:nvPr>.*?</p:nvPr>', dotAll: true), '')
            .replaceFirstMapped(RegExp(r'<a:off x="(-?\d+)" y="(-?\d+)"'), (o) => '<a:off x="${int.parse(o[1]!) - x}" y="${int.parse(o[2]!) - y}"')
            .replaceAll('<p:', '<dsp:')
            .replaceAll('</p:', '</dsp:');
      }(),
  ];
  final drawing = '$head<dsp:drawing xmlns:dgm="$_nsDgm" xmlns:dsp="$_nsDsp" xmlns:a="$_nsA" xmlns:r="$_nsR"><dsp:spTree>'
      '<dsp:nvGrpSpPr><dsp:cNvPr id="0" name=""/><dsp:cNvGrpSpPr/></dsp:nvGrpSpPr><dsp:grpSpPr/>${drawn.join()}</dsp:spTree></dsp:drawing>';
  final frame = '<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="0" name="$name"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr><p:xfrm></p:xfrm>'
      '<a:graphic><a:graphicData uri="$_nsDgm"><dgm:relIds xmlns:dgm="$_nsDgm"/></a:graphicData></a:graphic></p:graphicFrame>';
  return (frame, {'data': data, 'layout': layout, 'quickStyle': style, 'colors': colors, 'drawing': drawing});
}
