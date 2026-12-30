// Changing the selected picture or shape: LibreOffice's own properties, set
// through the api step so that each change is one Undo.
import '../engine/engine.dart';
import 'session.dart';

enum Side { left, centre, right }

/// Word's four, as LibreOffice's anchor (1 as a character, 4 at one), wrap
/// (1 through, 2 parallel) and whether it hides the words.
enum Wrapping {
  inline('In line', 1, 0, true),
  square('Square', 4, 2, true),
  behind('Behind', 4, 1, false),
  front('In front', 4, 1, true);

  const Wrapping(this.label, this.anchor, this.surround, this.opaque);
  final String label;
  final int anchor, surround;
  final bool opaque;
}

/// Runs [ops] on the selected object, called "o": a text document's picture is
/// the selection itself, a shape is the first of a collection.
Future<List<Object?>?> _object(DocSession s, List<Map<String, Object?>> ops, {String? undo}) async {
  for (final first in [
    [
      {'call': ['controller', 'getSelection'], 'let': 'all'},
      {'call': ['all', 'getByIndex', 0], 'let': 'o'},
    ],
    [
      {'call': ['controller', 'getSelection'], 'let': 'o'},
    ],
  ]) {
    try {
      return await s.api([...first, ...ops], undo: undo);
    } on StepError {
      // The other kind of selection, or nothing that can be changed.
    }
  }
  return null;
}

Map<String, Object?> _set(String property, Object? value) => {'set': ['o', property, value]};

Future<void> wrapObject(DocSession s, Wrapping w) async {
  await _object(s, [
    _set('AnchorType', w.anchor),
    if (w != Wrapping.inline) ...[_set('Surround', w.surround), _set('Opaque', w.opaque)],
    // Changing the anchor lets go of the picture: take it again, so its tools stay.
    {'call': ['controller', 'select', {'\$ref': 'o'}]},
  ], undo: 'Wrap');
}

Future<void> alignObject(DocSession s, Side side) async {
  if (s.kind != DocKind.text) {
    s.run(switch (side) { Side.left => '.uno:ObjectAlignLeft', Side.centre => '.uno:AlignCenter', Side.right => '.uno:ObjectAlignRight' });
    return;
  }
  // Against the text's own edges; a picture in line moves with its paragraph.
  final how = await _object(s, [
    {'get': ['o', 'AnchorType'], 'let': 'a'},
    {'out': {'\$ref': 'a'}},
  ]);
  if (how == null) return;
  if ('${how.first}' == '1' || '${how.first}' == 'AS_CHARACTER') {
    s.run(switch (side) { Side.left => '.uno:LeftPara', Side.centre => '.uno:CenterPara', Side.right => '.uno:RightPara' });
  } else {
    await _object(s, [
      _set('HoriOrient', switch (side) { Side.left => 3, Side.centre => 2, Side.right => 1 }),
      _set('HoriOrientRelation', 7),
    ], undo: 'Align');
  }
}

/// Width and height, in hundredths of a millimetre.
Future<(int, int)?> objectSize(DocSession s) async {
  final out = await _object(s, [
    {'get': ['o', 'Size'], 'let': 'z'},
    {'get': ['z', 'Width'], 'let': 'w'},
    {'get': ['z', 'Height'], 'let': 'h'},
    {'out': {'\$ref': 'w'}},
    {'out': {'\$ref': 'h'}},
  ]);
  return out == null ? null : ((out[0] as num).toInt(), (out[1] as num).toInt());
}

Future<void> resizeObject(DocSession s, int width, int height) async {
  await _object(s, [
    _set('Size', {'\$struct': 'com.sun.star.awt.Size', 'Width': width, 'Height': height}),
  ], undo: 'Size');
}

/// The object's description, which Word calls its alt text.
Future<String?> objectText(DocSession s) async {
  final out = await _object(s, [
    {'get': ['o', 'Description'], 'let': 'd'},
    {'out': {'\$ref': 'd'}},
  ]);
  return out == null ? null : '${out.first ?? ''}';
}

Future<void> describeObject(DocSession s, String text) async {
  await _object(s, [_set('Description', text)], undo: 'Alt text');
}
