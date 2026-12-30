import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/sheet_ops.dart';
import 'package:foundry/doc/sheet_uno.dart';
import 'package:foundry/ui/sheet_panels.dart';

void main() {
  test('references and rows to repeat read as in Excel', () {
    expect(shownReference(r"$Sheet1.$A$1:$B$3"), 'Sheet1!A1:B3');
    expect(shownReference(r"$'My.sheet'.$C$2"), "'My.sheet'!C2");
    expect(repeatRows('2'), (2, 2));
    expect(repeatRows(r'$1:$3'), (1, 3));
    expect(repeatRows(''), (0, 0));
    expect(repeatRows('3:1'), null);
  });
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

  test('words that begin like a formula stay words', () {
    expect(asTyped('=1+1'), "'=1+1");
    expect(asTyped("-x"), "'-x");
    expect(asTyped("'quoted"), "''quoted");
    expect(asTyped(' -2.5 '), '-2.5');
    expect(asTyped('007'), '007');
  });

  test('a name is not a cell, and what it stands for is quoted', () {
    for (final ok in ['Prices', '_a.b', 'total_2026']) {
      expect(goodName(ok), isTrue, reason: ok);
    }
    for (final bad in ['A1', 'r1c2', 'R', '1st', 'two words', r'$x', '']) {
      expect(goodName(bad), isFalse, reason: bad);
    }
    expect(reference("Bo's", const CellRange(1, 1, 2, 3)), r"$'Bo''s'.$A$1:$B$3");
    expect(listFormula('a, b "c",'), '"a";"b ""c"""');
    expect(listEntries('"a";"b ""c"""'), 'a, b "c"');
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
