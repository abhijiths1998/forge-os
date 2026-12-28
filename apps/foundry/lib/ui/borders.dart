import 'dart:convert';

/// `.uno:SetBorderStyle`'s own shape: the four outer lines, then the two
/// inner ones, as LibreOffice's JSON spells a list of structures.
String borderArguments(String how) {
  Map<String, Object> line(bool on) => {
        'type': 'com.sun.star.table.BorderLine2',
        'value': {
          'OuterLineWidth': {'type': 'short', 'value': on ? '26' : '0'},
          'LineWidth': {'type': 'unsigned long', 'value': on ? '26' : '0'},
        },
      };
  const zero = {'type': 'long', 'value': 0};
  final all = how == 'All', box = all || how == 'Outline';
  // Left, right, bottom, top.
  return jsonEncode({
    'OuterBorder': {
      'type': '[]any',
      'value': [line(box), line(box), line(box || how == 'Bottom'), line(box), zero, zero, zero, zero, zero],
    },
    'InnerBorder': {
      'type': '[]any',
      'value': [line(all), line(all), {'type': 'short', 'value': all || how == 'None' ? 3 : 0}, {'type': 'short', 'value': 127}, zero],
    },
  });
}
