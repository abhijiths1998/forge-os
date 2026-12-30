// How a slide comes on, as PowerPoint writes it (<p:transition> in the slide,
// and the newer kinds inside mc:AlternateContent). LibreOffice keeps only some
// of them, so Foundry reads them from the file itself and puts them back into
// what LibreOffice saved.

const _namespaces = {
  'p': 'http://schemas.openxmlformats.org/presentationml/2006/main',
  'r': 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
  'mc': 'http://schemas.openxmlformats.org/markup-compatibility/2006',
  'p14': 'http://schemas.microsoft.com/office/powerpoint/2010/main',
};

/// One kind that can be chosen: PowerPoint's name for it, ours, and what can be
/// said about it (the first of [choices] is what PowerPoint takes if unsaid).
class TransitionKind {
  const TransitionKind(this.effect, this.label, [this.choices = const {}]);
  final String effect, label;
  final Map<Map<String, String>, String> choices;
}

const _sides = {
  <String, String>{}: 'From right',
  {'dir': 'r'}: 'From left',
  {'dir': 'u'}: 'From bottom',
  {'dir': 'd'}: 'From top',
};
const _eight = {
  <String, String>{}: 'From right',
  {'dir': 'r'}: 'From left',
  {'dir': 'u'}: 'From bottom',
  {'dir': 'd'}: 'From top',
  {'dir': 'lu'}: 'From bottom right',
  {'dir': 'ru'}: 'From bottom left',
  {'dir': 'ld'}: 'From top right',
  {'dir': 'rd'}: 'From top left',
};
const _ways = {
  <String, String>{}: 'Horizontal',
  {'dir': 'vert'}: 'Vertical',
};
const _black = {
  <String, String>{}: 'Smoothly',
  {'thruBlk': '1'}: 'Through black',
};

const transitionKinds = [
  TransitionKind('cut', 'Cut', _black),
  TransitionKind('fade', 'Fade', _black),
  TransitionKind('push', 'Push', _sides),
  TransitionKind('wipe', 'Wipe', _sides),
  TransitionKind('split', 'Split', {
    <String, String>{}: 'Horizontal out',
    {'dir': 'in'}: 'Horizontal in',
    {'orient': 'vert'}: 'Vertical out',
    {'orient': 'vert', 'dir': 'in'}: 'Vertical in',
  }),
  TransitionKind('cover', 'Cover', _eight),
  TransitionKind('pull', 'Uncover', _eight),
  TransitionKind('randomBar', 'Random bars', _ways),
  TransitionKind('circle', 'Circle'),
  TransitionKind('diamond', 'Diamond'),
  TransitionKind('plus', 'Plus'),
  TransitionKind('wedge', 'Wedge'),
  TransitionKind('wheel', 'Wheel', {
    <String, String>{}: '4 spokes',
    {'spokes': '1'}: '1 spoke',
    {'spokes': '2'}: '2 spokes',
    {'spokes': '3'}: '3 spokes',
    {'spokes': '8'}: '8 spokes',
  }),
  TransitionKind('zoom', 'Box', {
    <String, String>{}: 'Outwards',
    {'dir': 'in'}: 'Inwards',
  }),
  TransitionKind('dissolve', 'Dissolve'),
  TransitionKind('blinds', 'Blinds', _ways),
  TransitionKind('checker', 'Checkerboard', _ways),
  TransitionKind('comb', 'Comb', _ways),
  TransitionKind('strips', 'Strips', {
    <String, String>{}: 'Left and up',
    {'dir': 'ru'}: 'Right and up',
    {'dir': 'ld'}: 'Left and down',
    {'dir': 'rd'}: 'Right and down',
  }),
  TransitionKind('newsflash', 'Newsflash'),
  TransitionKind('random', 'Any of these'),
];

class Transition {
  const Transition(this.effect, {this.options = const {}, this.milliseconds, this.speed, this.advanceAfter, this.onClick = true, this.raw, this.prefix = 'p'});

  /// PowerPoint's name of the effect: "fade", "wipe", "flip"…
  final String effect;

  /// "p" for the kinds PowerPoint has always had, else "p14", "p15"….
  final String prefix;
  final Map<String, String> options;

  /// p14:dur, else what [speed] stands for.
  final int? milliseconds;
  final String? speed;
  final int? advanceAfter;
  final bool onClick;

  /// As it stood in the file, to be written back untouched.
  final String? raw;

  Duration get time => Duration(milliseconds: (milliseconds ?? (speed == 'slow' ? 1000 : speed == 'med' ? 750 : 500)).clamp(0, 10000));

  String get label {
    for (final k in transitionKinds) {
      if (prefix == 'p' && k.effect == effect) return k.label;
    }
    return '${effect[0].toUpperCase()}${effect.substring(1)} (from the file)';
  }

  /// This one with its time changed; what the file said about advancing stays.
  Transition timed(int ms) => Transition(effect, prefix: prefix, options: options, milliseconds: ms, advanceAfter: advanceAfter, onClick: onClick, raw: null);

  Map<String, Object?> toJson() => {'effect': effect, 'prefix': prefix, 'options': options, 'ms': milliseconds, 'speed': speed, 'after': advanceAfter, 'click': onClick, 'raw': raw};

  static Transition? fromJson(Object? j) => j is! Map
      ? null
      : Transition('${j['effect']}',
          prefix: '${j['prefix']}',
          options: (j['options'] as Map).cast<String, String>(),
          milliseconds: j['ms'] as int?,
          speed: j['speed'] as String?,
          advanceAfter: j['after'] as int?,
          onClick: j['click'] != false,
          raw: j['raw'] as String?);

  String toXml() {
    final kept = raw;
    if (kept != null) return kept;
    final ms = time.inMilliseconds;
    final speedName = ms <= 600 ? 'fast' : ms <= 850 ? 'med' : 'slow';
    String element(String p, String name, Map<String, String> o, {bool dur = false}) => '<p:transition spd="$speedName"'
        '${dur ? ' p14:dur="$ms"' : ''}${onClick ? '' : ' advClick="0"'}${advanceAfter == null ? '' : ' advTm="$advanceAfter"'}>'
        '<$p:$name${o.entries.map((e) => ' ${e.key}="${e.value}"').join()}/></p:transition>';
    // Every kind has a length of its own, which only PowerPoint 2010 and later
    // know; an older one is given the nearest speed, and a fade for what it
    // has never heard of.
    final uri = prefix == 'p14' ? '' : ' xmlns:$prefix="${_prefixUri(prefix)}"';
    return '<mc:AlternateContent xmlns:mc="${_namespaces['mc']}">'
        '<mc:Choice xmlns:p14="${_namespaces['p14']}"$uri Requires="${prefix == 'p' ? 'p14' : prefix}">${element(prefix, effect, options, dur: true)}</mc:Choice>'
        '<mc:Fallback>${prefix == 'p' ? element('p', effect, options) : element('p', 'fade', const {})}</mc:Fallback></mc:AlternateContent>';
  }

  static String _prefixUri(String prefix) => switch (prefix) {
        'p15' => 'http://schemas.microsoft.com/office/powerpoint/2012/main',
        'p159' => 'http://schemas.microsoft.com/office/powerpoint/2015/09/main',
        _ => _namespaces[prefix] ?? _namespaces['p14']!,
      };
}

/// Where the transition stands in what follows the slide's content.
final _block = RegExp(
    r'<mc:AlternateContent\b[^>]*>(?:(?!</mc:AlternateContent>).)*?<p:transition\b.*?</mc:AlternateContent>|<p:transition\b[^>]*?/>|<p:transition\b[^>]*>.*?</p:transition>',
    dotAll: true);

String? _attribute(String tag, String name) => RegExp('(?:^|\\s)$name="([^"]*)"').firstMatch(tag)?[1];

/// The transition of a slide's XML; null if it has none that does anything.
Transition? transitionOf(String slide) {
  final end = slide.lastIndexOf('</p:cSld>');
  if (end < 0) return null;
  var raw = _block.firstMatch(slide.substring(end))?[0];
  if (raw == null) return null;
  // A sound points at a file of the package that would not be there any more.
  raw = raw.replaceAll(RegExp(r'<p:sndAc\b[^>]*?/>|<p:sndAc\b.*?</p:sndAc>', dotAll: true), '');
  final open = RegExp(r'<p:transition\b([^>]*?)(/?)>').firstMatch(raw);
  if (open == null) return null;
  final head = open[1]!;
  final child = open[2] == '/' ? null : RegExp(r'^\s*<(p\d*):(?!extLst)([A-Za-z]+)([^>]*?)/?>').firstMatch(raw.substring(open.end));
  final after = int.tryParse(_attribute(head, 'advTm') ?? '');
  final click = !const {'0', 'false'}.contains(_attribute(head, 'advClick'));
  // Nothing to play and nothing to wait for: LibreOffice writes such on
  // every slide.
  if (child == null && after == null && click) return null;
  // What it needs declared, taken from the slide it came from.
  final root = RegExp(r'<p:sld\b[^>]*>').firstMatch(slide)?[0] ?? '';
  final used = {for (final m in RegExp(r'(?:<|\s|Requires=")(mc|r|p\d+)(?=[:"])').allMatches(raw)) m[1]!};
  final missing = StringBuffer();
  for (final p in used) {
    if (raw.contains('xmlns:$p=')) continue;
    final uri = _attribute(root, 'xmlns:$p') ?? _namespaces[p];
    if (uri != null) missing.write(' xmlns:$p="$uri"');
  }
  if (missing.isNotEmpty) raw = raw.replaceFirstMapped(RegExp(r'^<[\w:]+'), (m) => '${m[0]}$missing');
  return Transition(
    child?[2] ?? 'cut',
    prefix: child?[1] ?? 'p',
    options: {for (final m in RegExp(r'([A-Za-z]+)="([^"]*)"').allMatches(child?[3] ?? '')) m[1]!: m[2]!},
    milliseconds: int.tryParse(_attribute(head, 'p14:dur') ?? ''),
    speed: _attribute(head, 'spd'),
    advanceAfter: after,
    onClick: click,
    raw: raw,
  );
}

/// [slide] with [t] as its transition (none if null), at the place the schema
/// gives it: after the content and the colour map, before timing.
String withTransition(String slide, Transition? t) {
  var end = slide.lastIndexOf('</p:cSld>');
  if (end < 0) return slide;
  end += '</p:cSld>'.length;
  final tail = slide.substring(end).replaceAll(_block, '');
  if (t == null) return slide.substring(0, end) + tail;
  var at = RegExp(r'<mc:AlternateContent\b|<p:timing\b|<p:extLst\b').firstMatch(tail)?.start ?? tail.lastIndexOf('</p:sld>');
  if (at < 0) return slide;
  return slide.substring(0, end) + tail.substring(0, at) + t.toXml() + tail.substring(at);
}
