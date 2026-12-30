import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/sheet_ops.dart';
import 'package:foundry/doc/sheet_paste.dart';
import 'package:foundry/doc/sheet_uno.dart';
import 'package:foundry/ui/sheet_panels.dart';

void main() {
  test('text from another program becomes rows and columns', () {
    expect(tableOfText('a\tb\r\n1\t2\n'), [['a', 'b'], ['1', '2']]);
    expect(tableOfText('"two\nlines"\t6" nails\t"say ""hi"""'), [['two\nlines', '6" nails', 'say "hi"']]);
    expect(tableOfText('a\t'), [['a', '']]);
    expect(tableOfText('a\n\nb'), [['a'], [''], ['b']]);
    expect(isTable('one line\n'), false);
    expect(isTable('two\nlines'), true);
  });

  test('an HTML table becomes rows and columns', () {
    const html = '<style>td{}</style><table><tr><th colspan=2>A &amp; B</th><th>C</th></tr>'
        '<tr><td rowspan="2"><b>x</b><br>y</td><td>&#8377;5</td><td> </td></tr><tr><td>2</td><td>3</td></tr></table>';
    expect(tableOfHtml(html), [['A & B', '', 'C'], ['x\ny', '\u20B95', ''], ['', '2', '3']]);
    expect(tableOfHtml('<p>no table</p>'), null);
  });

  test('pasted words are values as Excel reads them, never formulas', () {
    expect(cellValue('007'), (7, null));
    expect(cellValue('1,234.50'), (1234.5, '#,##0.00'));
    expect(cellValue('12%'), (0.12, '0%'));
    expect(cellValue(r'$5'), (5, r'$#,##0'));
    expect(cellValue('2026-03-04'), (46085, 'YYYY-MM-DD'));
    expect(cellValue('2026-02-30'), (null, null));
    expect(cellValue('1234567890123456'), (null, null));
    expect(cellValue('=1+1'), (null, null));
    final made = sylk([['=A1;B', 'x\r\nE\nC;Y9']], 2, 1);
    expect(made, contains('K"=A1;;B"\r\n'));
    expect(made, contains('K"x\x1b :E\x1b :C;;Y9"\r\n'));
    expect('\r\nE\r\n'.allMatches(made).length, 1);
  });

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
