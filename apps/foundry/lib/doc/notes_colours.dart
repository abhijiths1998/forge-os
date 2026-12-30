// LibreOffice saves automatic colour as black or white according to the last
// slide's background: after a dark theme the speaker notes are saved white,
// and print as nothing on their white page. Words that have no colour of their
// own are written without one again.
import 'zip.dart';

/// One paragraph as the engine's notes.auto tells of it.
typedef NotesParagraph = ({String text, String mask, bool end});

/// The engine's answers, by page: a slide's number, or "m" for the master.
Map<String, List<NotesParagraph>> notesParagraphs(List<String> answers) {
  final out = <String, List<NotesParagraph>>{};
  for (var i = 0; i + 3 < answers.length; i += 4) {
    (out[answers[i]] ??= []).add((text: answers[i + 1], mask: answers[i + 2], end: answers[i + 3] == '1'));
  }
  return out;
}

final _baked = RegExp(r'<a:solidFill><a:srgbClr val="(?:FFFFFF|000000)"\s*/></a:solidFill>', caseSensitive: false);
final _paragraph = RegExp(r'<a:p>.*?</a:p>', dotAll: true);
final _piece = RegExp(r'<a:(r|fld)\b[^>]*>.*?</a:\1>|<a:br\b[^>]*?(?:/>|>.*?</a:br>)|<a:endParaRPr\b[^>]*?(?:/>|>.*?</a:endParaRPr>)', dotAll: true);

String _words(String xml) => (RegExp(r'<a:t>([^<]*)</a:t>').firstMatch(xml)?[1] ?? '')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

String _plain(String xml, List<NotesParagraph> of) => xml.replaceAllMapped(_paragraph, (m) {
      final p = m[0]!;
      final text = [
        for (final piece in _piece.allMatches(p)) piece[0]!.startsWith('<a:br') ? '\n' : _words(piece[0]!),
      ].join();
      // Paragraphs of the same words: only where all of them have no colour.
      final same = of.where((o) => o.text == text).toList();
      if (same.isEmpty) return p;
      var at = 0;
      return p.replaceAllMapped(_piece, (m) {
        final piece = m[0]!;
        if (piece.startsWith('<a:br')) {
          at++;
          return piece;
        }
        if (piece.startsWith('<a:endParaRPr')) {
          return same.every((o) => o.end) ? piece.replaceFirst(_baked, '') : piece;
        }
        final from = at;
        at += _words(piece).length;
        return same.every((o) => from < o.mask.length && o.mask[from] == '1') ? piece.replaceFirst(_baked, '') : piece;
      });
    });

/// Takes the colours LibreOffice made up out of [zip]'s notes.
void plainNotes(Zip zip, Map<String, List<NotesParagraph>> pages) {
  for (final (i, slide) in zip.slides().indexed) {
    final rels = zip.text(slide.replaceFirst('slides/', 'slides/_rels/') + '.rels') ?? '';
    final notes = RegExp(r'Target="\.\./(notesSlides/[^"]+)"').firstMatch(rels)?[1];
    final xml = notes == null ? null : zip.text('ppt/$notes');
    if (xml != null) zip.write('ppt/$notes', _plain(xml, pages['$i'] ?? const []));
  }
  for (final part in zip.names.toList()) {
    if (!part.startsWith('ppt/notesMasters/') || !part.endsWith('.xml')) continue;
    // The slide's picture has words of LibreOffice's own that nothing shows,
    // coloured with the slides' titles: without.
    final xml = zip.text(part)!.replaceAllMapped(
        RegExp(r'<p:sp>(?:(?!</p:sp>).)*?<p:ph type="sldImg".*?</p:sp>', dotAll: true), (m) => m[0]!.replaceAll(RegExp(r'<a:solidFill><a:srgbClr val="\w+"\s*/></a:solidFill>'), ''));
    zip.write(part, _plain(xml, pages['m'] ?? const []));
  }
  _paleThemes(zip);
}

/// The notes' and handouts' own themes: LibreOffice gives them the slides'
/// colours, and PowerPoint would then draw light words on a dark notes page.
/// Black on white.
void _paleThemes(Zip zip) {
  for (final part in zip.names.toList()) {
    if (!RegExp(r'^ppt/(notes|handout)Masters/_rels/.+\.rels$').hasMatch(part)) continue;
    final theme = RegExp(r'Target="\.\./(theme/[^"]+)"').firstMatch(zip.text(part)!)?[1];
    final xml = theme == null ? null : zip.text('ppt/$theme');
    if (xml == null) continue;
    zip.write(
        'ppt/$theme',
        xml.replaceFirst(RegExp(r'<a:dk1>.*?</a:dk1>', dotAll: true), '<a:dk1><a:srgbClr val="000000"/></a:dk1>')
            .replaceFirst(RegExp(r'<a:lt1>.*?</a:lt1>', dotAll: true), '<a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>'));
  }
}
