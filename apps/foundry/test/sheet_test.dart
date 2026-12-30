import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/sheet_ops.dart';

void main() {
  test('ranges of cells', () {
    expect(CellRange.parse('b3:\$A\$1').toString(), 'A1:B3');
    expect(CellRange.parse('AA10').toString(), 'AA10');
    expect(CellRange.parse('A1:B2')!.rows, 2);
    for (final bad in ['', 'A', '1', 'A0', 'ZZZZ1', 'A1:B', 'Sheet1.A1']) {
      expect(CellRange.parse(bad), isNull, reason: bad);
    }
  });

  test('text is cut at the marks, quotes keep a part whole', () {
    expect(splitText('a,b,,c', {','}), ['a', 'b', '', 'c']);
    expect(splitText('a,b,,c', {','}, merge: true), ['a', 'b', 'c']);
    expect(splitText('"Doe, J";7', {',', ';'}), ['Doe, J', '7']);
    expect(splitText('6" nails', {' '}), ['6"', 'nails']);
    expect(splitText('"a ""b"""', {' '}), ['a "b"']);
  });

  test('a part is never a formula, and is escaped', () {
    final html = htmlTable([
      ['=1+1', '<b>', '007', '-2.5'],
      ['x']
    ]);
    expect(html, contains('<td sdnum="1033;0;@">=1+1</td>'));
    expect(html, contains('<td>&lt;b&gt;</td>'));
    expect(html, contains('<td>007</td>'));
    expect(html, contains('<td sdval="-2.5" sdnum="1033;">-2.5</td>'));
    expect(html, contains('<tr><td>x</td><td></td><td></td><td></td></tr>'));
  });

  test('repeats are found without regard to case, the first kept', () {
    final rows = [
      ['Item', 'Price'],
      ['Pen', '4'],
      ['ink', '4'],
      ['PEN', '4'],
      ['pen', '5'],
    ];
    expect(duplicateRows(rows, [0, 1], skip: 1), [3]);
    expect(duplicateRows(rows, [1], skip: 1), [2, 3]);
    expect(duplicateRows(rows, [0]), [3, 4]);
  });
}
