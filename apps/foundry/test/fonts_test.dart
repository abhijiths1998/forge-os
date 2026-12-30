import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/fonts.dart';

import 'apart.dart';

Map<String, Uint8List> parts(Map<String, String> p) => {for (final e in p.entries) e.key: utf8.encode(e.value)};

const theme = '<a:fontScheme><a:majorFont><a:latin typeface="Aptos Display"/></a:majorFont>'
    '<a:minorFont><a:latin typeface="Aptos"/></a:minorFont></a:fontScheme>';

void main() {
  apart();
  test('a document: its text, the styles it uses and the theme they point at', () {
    final found = documentFonts(parts({
      'word/document.xml': '<w:p><w:pPr><w:pStyle w:val="H"/></w:pPr><w:r><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/></w:rPr></w:r>'
          '<w:r><w:rPr><w:rFonts w:ascii="Georgia"/></w:rPr></w:r><w:r><w:rPr><w:rFonts w:ascii="Wingdings"/></w:rPr></w:r></w:p>',
      'word/styles.xml': '<w:docDefaults><w:rFonts w:asciiTheme="minorHAnsi" w:ascii="Old Name"/></w:docDefaults>'
          '<w:style w:styleId="H"><w:basedOn w:val="B"/></w:style><w:style w:styleId="B"><w:rPr><w:rFonts w:ascii="Cambria"/></w:rPr></w:style>'
          '<w:style w:styleId="Unused"><w:rPr><w:rFonts w:ascii="Papyrus"/></w:rPr></w:style>',
      'word/theme/theme1.xml': theme,
      'word/fontTable.xml': '<w:font w:name="Georgia"><w:family w:val="roman"/></w:font>',
    }));
    expect(found.keys, unorderedEquals(['Calibri', 'Georgia', 'Cambria', 'Aptos']));
    expect(found['Georgia'], FontClass.serif);
  });

  test('a workbook and a presentation', () {
    final book = documentFonts(parts({
      'xl/workbook.xml': '',
      'xl/styles.xml': '<font><sz val="11"/><name val="Consolas"/><family val="3"/></font>',
    }));
    expect(book, {'Consolas': FontClass.mono});
    final deck = documentFonts(parts({
      'ppt/presentation.xml': '',
      'ppt/theme/theme1.xml': theme,
      'ppt/slides/slide1.xml': '<a:latin typeface="Arial" pitchFamily="34"/><a:latin typeface="+mn-lt"/>',
    }));
    expect(deck.keys, unorderedEquals(['Aptos Display', 'Aptos', 'Arial']));
  });

  test('only what is not installed is told of', () {
    const generic = {FontClass.serif: 'S', FontClass.sans: 'N', FontClass.mono: 'M'};
    final use = FontUse.of({'Calibri': null, 'Aptos': null, 'Georgia': FontClass.serif, 'Arial': null}, {'Carlito', 'Arial'}, generic);
    expect(use.matched, {'Calibri': 'Carlito'});
    expect(use.missing, {'Aptos': 'N', 'Georgia': 'S'});
    expect(use.label('Calibri'), 'Calibri, shown with Carlito');
    expect(use.label('Arial'), 'Arial');
    expect(FontUse.of({'Calibri': null}, {'Carlito'}, generic).note, isNull);
    final near = FontUse.of({'Calibri Light': null, 'Cambria Math': null}, {'Carlito', 'DejaVu Math TeX Gyre'}, generic);
    expect(near.note, isNull);
    expect(near.label('Calibri Light'), 'Calibri Light, shown with Carlito, widths nearly the same');
    expect(near.label('Cambria Math'), 'Cambria Math, shown with DejaVu Math TeX Gyre');
    // Without the open font, Calibri is as missing as any other.
    expect(FontUse.of({'Calibri': null}, {}, generic).missing, {'Calibri': 'N'});
  });
}
