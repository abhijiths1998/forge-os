// flutter_svg ignores <style> blocks, so an icon coloured by one is drawn
// black. The simple rules icons use (.class, #id, tag, tag.class) are written
// into their elements' style attributes instead.

final _style = RegExp(r'<style[^>]*?(?:/>|>(.*?)</style>)', dotAll: true);
final _rule = RegExp(r'([^{}]+)\{([^{}]*)\}');
final _simple = RegExp(r'^([A-Za-z][\w-]*)?([.#][\w-]+)?$');
final _element = RegExp(r'<([A-Za-z][\w:-]*)((?:\s+[\w:.-]+\s*=\s*(?:"[^"]*"|' "'[^']*'" r'))*)(\s*/?>)');

/// [svg] as it is if it has no style block; with the block's rules on the
/// elements they name; null if it needs more of CSS than this (such an icon
/// is better not drawn than drawn black).
String? inlineSvgStyles(String svg) {
  if (!svg.contains('<style')) return svg;
  final rules = <(String?, String?, String)>[];
  for (final block in _style.allMatches(svg)) {
    final css = (block[1] ?? '').replaceAll('<![CDATA[', '').replaceAll(']]>', '').replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
    if (css.contains('@')) return null;
    for (final rule in _rule.allMatches(css)) {
      final declarations = rule[2]!.trim().replaceAll(RegExp(r'\s+'), ' ').replaceAll('"', "'");
      for (final selector in rule[1]!.split(',')) {
        final m = _simple.firstMatch(selector.trim());
        if (m == null || (m[1] == null && m[2] == null)) return null;
        rules.add((m[1], m[2], declarations.endsWith(';') || declarations.isEmpty ? declarations : '$declarations;'));
      }
    }
  }
  String? attribute(String attributes, String name) {
    final m = RegExp('\\s$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')').firstMatch(attributes);
    return m == null ? null : m[1] ?? m[2];
  }

  return svg.replaceAll(_style, '').replaceAllMapped(_element, (m) {
    final tag = m[1]!;
    var attributes = m[2]!;
    final classes = (attribute(attributes, 'class') ?? '').split(RegExp(r'\s+'));
    final id = attribute(attributes, 'id');
    // Tag rules first, then classes, then ids: the later one wins.
    int weight(String? s) => s == null ? 0 : (s.startsWith('#') ? 2 : 1);
    final hits = [
      for (var i = 0; i <= 2; i++)
        for (final (t, s, d) in rules)
          if (weight(s) == i &&
              (t == null || t == tag) &&
              (s == null || (s.startsWith('#') ? id == s.substring(1) : classes.contains(s.substring(1)))))
            d,
    ];
    if (hits.isEmpty) return m[0]!;
    // Its own style attribute still beats the sheet.
    final own = attribute(attributes, 'style') ?? '';
    attributes = attributes.replaceFirst(RegExp('\\sstyle\\s*=\\s*(?:"[^"]*"|\'[^\']*\')'), '');
    return '<$tag$attributes style="${hits.join()}$own"${m[3]}';
  });
}
