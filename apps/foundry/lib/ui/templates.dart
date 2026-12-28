// Templates: a new document and what is put into it through the engine, so
// they need no files of their own and use LibreOffice's own styles.
import '../doc/session.dart';
import '../engine/engine.dart';

class Template {
  const Template(this.name, this.kind, [this.fill]);
  final String name;
  final DocKind kind;
  final Future<void> Function(DocSession)? fill;
}

/// Lines typed as paragraphs, each with its style.
Future<void> _write(DocSession s, List<(String, String)> lines) async {
  for (final (style, text) in lines) {
    s.engine.uno('.uno:StyleApply', {'Style': ('string', style), 'FamilyName': ('string', 'ParagraphStyles')});
    s.engine.uno('.uno:InsertText', {'Text': ('string', text)});
    s.engine.uno('.uno:InsertPara');
  }
}

Future<void> _cells(DocSession s, List<List<String>> rows) async {
  for (var r = 0; r < rows.length; r++) {
    for (var c = 0; c < rows[r].length; c++) {
      if (rows[r][c].isEmpty) continue;
      s.engine.uno('.uno:GoToCell', {'ToPoint': ('string', '${String.fromCharCode(65 + c)}${r + 1}')});
      s.engine.uno('.uno:EnterString', {'StringName': ('string', rows[r][c])});
    }
  }
  s.engine.uno('.uno:GoToCell', {'ToPoint': ('string', 'A1:${String.fromCharCode(64 + rows.first.length)}1')});
  s.engine.uno('.uno:Bold');
  s.engine.uno('.uno:GoToCell', {'ToPoint': ('string', 'A2')});
}

final templates = <Template>[
  const Template('Blank document', DocKind.text),
  Template('Letter', DocKind.text, (s) => _write(s, [
        ('Text body', 'Your name\nStreet, city'),
        ('Text body', 'Date'),
        ('Text body', 'Dear …,'),
        ('Text body', 'Write your letter here.'),
        ('Text body', 'Yours sincerely,'),
      ])),
  Template('Report', DocKind.text, (s) => _write(s, [
        ('Title', 'Report title'),
        ('Subtitle', 'Author · date'),
        ('Heading 1', 'Summary'),
        ('Text body', 'What this report found, in a few lines.'),
        ('Heading 1', 'Background'),
        ('Text body', 'Why the question came up.'),
        ('Heading 1', 'Findings'),
        ('Text body', 'What was learnt.'),
      ])),
  Template('Meeting notes', DocKind.text, (s) => _write(s, [
        ('Title', 'Meeting notes'),
        ('Heading 2', 'Present'),
        ('Text body', 'Names'),
        ('Heading 2', 'Decisions'),
        ('Text body', 'What was agreed'),
        ('Heading 2', 'Actions'),
        ('Text body', 'Who does what, by when'),
      ])),
  const Template('Blank sheet', DocKind.sheet),
  Template('Budget', DocKind.sheet, (s) => _cells(s, [
        ['Item', 'Planned', 'Spent', 'Left'],
        ['Rent', '0', '0', '=B2-C2'],
        ['Food', '0', '0', '=B3-C3'],
        ['Travel', '0', '0', '=B4-C4'],
        ['Total', '=SUM(B2:B4)', '=SUM(C2:C4)', '=SUM(D2:D4)'],
      ])),
  Template('Invoice', DocKind.sheet, (s) => _cells(s, [
        ['Description', 'Quantity', 'Price', 'Amount'],
        ['Work', '1', '0', '=B2*C2'],
        ['Materials', '1', '0', '=B3*C3'],
        ['', '', 'Total', '=SUM(D2:D3)'],
      ])),
  const Template('Blank presentation', DocKind.slides),
];
