// The master slides' look, and themes: a set of colours and fonts for the
// whole presentation. They are put
// on the master slides through LibreOffice, so every slide that has not been
// given its own follows, and into the saved file's theme part. These are the
// colours of documents, not of Foundry's window.
class SlideTheme {
  const SlideTheme(this.background, this.title, this.body, this.headingFont, this.bodyFont, this.accents);
  final int background, title, body;
  final String headingFont, bodyFont;
  final List<int> accents;
}

const slideThemes = {
  'Office': SlideTheme(0xffffff, 0x1f1f1f, 0x262626, 'Carlito', 'Carlito', [0x4472c4, 0xed7d31, 0xa5a5a5, 0xffc000, 0x5b9bd5, 0x70ad47]),
  'Midnight': SlideTheme(0x14213d, 0xffffff, 0xdce3f0, 'Carlito', 'Carlito', [0x6ea8fe, 0xf4a261, 0x8ecae6, 0xffd166, 0xb388eb, 0x80ed99]),
  'Paper': SlideTheme(0xf7f1e3, 0x6b2d14, 0x3a3128, 'Caladea', 'Caladea', [0x9c4a2f, 0x6b8f71, 0xc99846, 0x57708a, 0x8d5a7b, 0x7a6a53]),
  'Forest': SlideTheme(0x10301f, 0xf2f7e8, 0xd7e6cf, 'Caladea', 'Carlito', [0x7bc47f, 0xe9c46a, 0x4fb0a5, 0xf4a261, 0xa3b18a, 0xbde0fe]),
  'Harbour': SlideTheme(0xeaf4f8, 0x0b4f6c, 0x1d3540, 'DejaVu Sans', 'DejaVu Sans', [0x01baef, 0x0b4f6c, 0x20bf55, 0xfbb13c, 0xd7263d, 0x757575]),
};

/// What one master slide looks like: enough to put it back.
class MasterLook {
  const MasterLook(this.fill, this.background, this.title, this.body, this.headingFont, this.bodyFont, {this.titleBox, this.bodyBox});

  /// Where the title's and the text's places are: left, top, width and height
  /// in hundredths of a millimetre. Null leaves them.
  final List<int>? titleBox, bodyBox;

  /// LibreOffice's FillStyle: 0 none, 1 one colour.
  final int fill, background, title, body;
  final String headingFont, bodyFont;

  MasterLook.of(SlideTheme t) : this(1, t.background, t.title, t.body, t.headingFont, t.bodyFont);
}

String _hex(int c) => c.toRadixString(16).padLeft(6, '0').toUpperCase();

/// A theme part of the saved file, with [name]'s colours and fonts.
String themedXml(String xml, String name) {
  final t = slideThemes[name];
  if (t == null) return xml;
  final dark = t.background.computeDark;
  String colour(String tag, int c) => '<a:$tag><a:srgbClr val="${_hex(c)}"/></a:$tag>';
  // "1" is the text's colour and "0" the page's, whichever of them is dark.
  final scheme = '<a:clrScheme name="$name">${colour('dk1', dark ? t.background : t.body)}${colour('lt1', dark ? t.body : t.background)}'
      '${colour('dk2', dark ? t.background : t.title)}${colour('lt2', dark ? t.title : t.background)}'
      '${[for (var i = 0; i < 6; i++) colour('accent${i + 1}', t.accents[i])].join()}'
      '${colour('hlink', t.accents[0])}${colour('folHlink', t.accents[4])}</a:clrScheme>';
  String font(String tag, String face) => '<a:$tag><a:latin typeface="$face"/><a:ea typeface=""/><a:cs typeface=""/></a:$tag>';
  return xml
      .replaceFirst(RegExp(r'<a:clrScheme[ >].*?</a:clrScheme>', dotAll: true), scheme)
      .replaceFirst(RegExp(r'<a:fontScheme[ >].*?</a:fontScheme>', dotAll: true),
          '<a:fontScheme name="$name">${font('majorFont', t.headingFont)}${font('minorFont', t.bodyFont)}</a:fontScheme>');
}

extension on int {
  bool get computeDark => ((this >> 16 & 255) * 3 + (this >> 8 & 255) * 6 + (this & 255)) < 1280;
}
