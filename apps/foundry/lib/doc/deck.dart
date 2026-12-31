// What Showpiece keeps of a presentation that LibreOffice does not: each
// slide's transition, and its SmartArt (smartart.dart). It is read from the file before LibreOffice sees it and
// put back into the .pptx that LibreOffice writes.
//
// A slide is known by its page name, which moves with it and comes back with
// undo. A slide given a transition here gets a new name, so that LibreOffice's
// own undo takes the choice back with it. (The names are not written to
// .pptx.)
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'smartart.dart';
import 'table_theme.dart';
import 'themes.dart';
import 'transitions.dart';
import 'zip.dart';

/// The formats whose slides Foundry can read and write itself.
const deckFormats = {'pptx', 'pptm', 'potx', 'ppsx'};

class Deck {
  Deck({this.owns = false, this.fromFile});

  /// Every slide's transition is Foundry's to write: true for a .pptx or a new
  /// presentation, false where LibreOffice read something we did not.
  bool owns;

  /// The opened file's transitions, in its order; named once the slides are.
  List<Transition?>? fromFile;
  bool _bound = false;

  final byName = <String, Transition?>{};
  int _made = 0;

  /// LibreOffice's undo entries (by when they were made) that belong
  /// together.
  final compounds = <Set<String>>[];

  /// The opened file's SmartArt, by the name of the group that stands in for
  /// each.
  final diagrams = <String, KeptDiagram>{};

  /// The theme chosen here, for the saved file's theme part.
  String? theme;

  /// Themes put on and taken back, to be undone in their turn: LibreOffice
  /// keeps no undo for them.
  final themeUndo = <ThemeStep>[], themeRedo = <ThemeStep>[];

  String newName() => 'fnd-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_made++}';

  /// Reads the transitions of [copy] (the engine's own copy of the file) and
  /// names its unnamed slides. Null if it cannot be looked into.
  static Deck? prepare(File copy) {
    try {
      final zip = Zip.read(copy.readAsBytesSync());
      if (zip == null) return null;
      final found = <Transition?>[];
      final diagrams = <String, KeptDiagram>{};
      for (final (i, name) in zip.slides().indexed) {
        final xml = zip.text(name);
        if (xml == null) return null;
        found.add(transitionOf(xml));
        unwrapDiagrams(zip, name, diagrams);
        markThemedTables(zip, name);
        // Without a name of its own a slide is "Slide 3" wherever it is moved.
        zip.write(name, zip.text(name)!.replaceFirstMapped(RegExp(r'<p:cSld(?![^>]*\sname=)(?=[ />])'), (m) => '${m[0]} name="fnd-file-$i"'));
      }
      if (zip.changed) copy.writeAsBytesSync(zip.bytes(), flush: true);
      return Deck(owns: true, fromFile: found)..diagrams.addAll(diagrams);
    } catch (_) {
      return null;
    }
  }

  /// The first time the slides are told: which is which.
  void bind(List<String> parts) {
    final found = fromFile;
    if (_bound || parts.isEmpty) return;
    _bound = true;
    if (found == null) return;
    if (found.length != parts.length) {
      owns = false;
      return;
    }
    for (var i = 0; i < parts.length; i++) {
      byName[parts[i]] = found[i];
    }
  }

  Transition? of(List<String> parts, int i) => i < parts.length ? byName[parts[i]] : null;

  bool hasAny(List<String> parts) => parts.any((p) => byName[p] != null);

  /// [saved], a .pptx LibreOffice wrote of slides named [parts], with their
  /// transitions in it. Null if nothing needed to change.
  Uint8List? patch(Uint8List saved, List<String> parts) => _patch(saved, (i) => parts[i], parts.length);

  /// The same for the opened file written straight out again, by position.
  Uint8List? patchByPosition(Uint8List saved) {
    final found = fromFile;
    if (found == null) return null;
    return _patch(saved, (i) => '$i', found.length, {for (final (i, t) in found.indexed) '$i': t});
  }

  Uint8List? _patch(Uint8List saved, String Function(int) name, int count, [Map<String, Transition?>? from]) {
    final zip = Zip.read(saved);
    if (zip == null) return null;
    final slides = zip.slides();
    if (slides.length != count) return null;
    final map = from ?? byName;
    for (var i = 0; i < count; i++) {
      wrapDiagrams(zip, slides[i], diagrams);
      final xml = zip.text(slides[i]);
      if (xml == null || !(owns || map.containsKey(name(i)))) continue;
      zip.write(slides[i], withTransition(xml, map[name(i)]));
    }
    for (final part in zip.names.toList()) {
      if (theme != null && part.startsWith('ppt/theme/theme')) zip.write(part, themedXml(zip.text(part)!, theme!));
    }
    // By the theme as it now is.
    for (final slide in slides) {
      themeTableLines(zip, slide);
    }
    return zip.changed ? zip.bytes() : null;
  }

  String toJson() => jsonEncode({
        'owns': owns,
        'slides': {for (final e in byName.entries) e.key: e.value?.toJson()},
        'theme': ?theme,
        'diagrams': {for (final e in diagrams.entries) e.key: e.value.toJson()},
      });

  static Deck fromJson(String text) {
    final j = jsonDecode(text) as Map<String, dynamic>;
    final deck = Deck(owns: j['owns'] == true).._bound = true;
    for (final e in (j['slides'] as Map<String, dynamic>).entries) {
      deck.byName[e.key] = Transition.fromJson(e.value);
    }
    deck.theme = j['theme'] as String?;
    for (final e in (j['diagrams'] as Map<String, dynamic>? ?? const {}).entries) {
      deck.diagrams[e.key] = KeptDiagram.fromJson(e.value as Map<String, dynamic>);
    }
    return deck;
  }
}

/// A slide's title or text place: which slide, which shape, where, and its
/// words' colour and font.
typedef PlaceMoved = ({int slide, int shape, List<int> box, int colour, String font});

/// One change of the masters' look (a theme chosen, or the slide master
/// edited): what LibreOffice's undo list began with then, and the masters,
/// and the places on slides that went with them, before and after. A theme
/// chosen also has its entry in LibreOffice's undo list, if it changed any
/// colour, and the chart colours it changed, as chart.theme tells them.
class ThemeStep {
  ThemeStep(this.at, this.before, this.after, this.nameBefore, this.nameAfter, [this.slidesBefore = const [], this.slidesAfter = const []]);

  final String? at;
  /// The head of the list before, and whether [at] is an entry of the theme's.
  String? atBefore;
  bool colours = false;
  List<String> charts = const [];
  final String? nameBefore, nameAfter;
  final List<MasterLook> before, after;
  final List<PlaceMoved> slidesBefore, slidesAfter;
}
