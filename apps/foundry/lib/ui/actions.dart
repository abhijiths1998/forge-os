// What the toolbar, the menus and the shortcuts do: one list of actions per
// kind of document, arranged by task. Most are LibreOffice commands; the
// common dialogs are ours, the rest are LibreOffice's own, drawn in a frame
// of ours (lo_window.dart).
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/arrange.dart';
import '../doc/deck_session.dart';
import '../doc/files.dart';
import '../doc/session.dart';
import '../doc/sheet_uno.dart';
import '../doc/smartart.dart';
import '../doc/themes.dart';
import '../engine/engine.dart';
import 'animation_tools.dart';
import 'author.dart';
import 'borders.dart';
import 'chart_tools.dart';
import 'dialogs.dart';
import 'master_panel.dart';
import 'notes_pane.dart';
import 'file_picker.dart';
import 'present.dart';
import 'headings.dart';
import 'pivot_tools.dart';
import 'print.dart';
import 'sheet_panels.dart';
import 'sheet_tools.dart';
import 'spelling.dart';
import 'writer_tools.dart';

/// A toolbar entry. [toggle] is the command whose state lights it.
class Act {
  const Act(this.label, this.icon, this.run, {this.toggle, this.key, this.value, this.text = false});
  final String label;
  final IconData icon;
  final void Function(Doer d) run;
  final String? toggle;
  final String? key;

  /// The command whose present value the button shows: the font's name, say.
  final String? value;

  /// Shown with its name, not only its icon.
  final bool text;
}

/// Where an action runs: the document, and a place to show dialogs.
class Doer {
  Doer(this.context, this.palette, this.session);
  final BuildContext context;
  final ForgePalette palette;
  final DocSession session;

  void run(String c, [Map<String, (String, Object)>? a]) {
    // Tracking is signed: the name is asked for before the first change.
    if (c == '.uno:TrackChanges') {
      named(context, palette).then((ok) {
        if (ok) session.run(c, a);
      });
    } else {
      session.run(c, a);
    }
  }

  Future<void> say(String title, String text) async {
    if (context.mounted) await ask(context, palette, title, text, ['Close']);
  }

  Future<void> style() async {
    final sheet = session.kind == DocKind.sheet;
    final family = sheet ? 'CellStyles' : 'ParagraphStyles';
    final styles = await session.styles(family);
    if (!context.mounted || styles.isEmpty) return;
    final s = await pickOne(context, palette, 'Style', styles, current: session.state('.uno:StyleApply'));
    if (s != null) run('.uno:StyleApply', {'Style': ('string', s), 'FamilyName': ('string', family)});
  }

  Future<void> font() async {
    final use = session.fontUse;
    // The document's own names too, so Calibri can be picked and stays Calibri.
    final names = {...await session.fonts(), ...use.matched.keys, ...use.missing.keys}.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (!context.mounted || names.isEmpty) return;
    final labels = {for (final n in names) use.label(n): n};
    final f = await pickOne(context, palette, 'Font', labels.keys.toList());
    if (f != null) run('.uno:CharFontName', {'CharFontName.FamilyName': ('string', labels[f]!)});
  }

  Future<void> fontSize() async {
    final s = await pickOne(context, palette, 'Size', ['8', '9', '10', '10.5', '11', '12', '14', '16', '18', '20', '24', '28', '32', '36', '40', '48', '60', '72', '96']);
    if (s != null) run('.uno:FontHeight', {'FontHeight.Height': ('float', s)});
  }

  Future<void> colour(String command, String arg, String title) async {
    final c = await pickColour(context, palette, title);
    if (c != null) run(command, {arg: ('long', c)});
  }

  /// PowerPoint's Arrange: for the shapes that are selected (Shift+click
  /// takes several), and the slide's own place.
  Future<void> arrange() async {
    final what = await pickOne(context, palette, 'Arrange', [...arrangements.keys, 'Move slide up', 'Move slide down']);
    if (what == null) return;
    final command = arrangements[what];
    if (command != null) {
      run(command);
    } else {
      await session.moveSlide(session.part, session.part + (what == 'Move slide up' ? -1 : 1));
    }
  }

  Future<void> table() async {
    final v = await prompt(context, palette, 'Insert table', ['Columns', 'Rows'], initial: ['3', '3'], ok: 'Insert');
    if (v == null) return;
    final c = int.tryParse(v[0]) ?? 0, r = int.tryParse(v[1]) ?? 0;
    if (c > 0 && r > 0 && c <= 64 && r <= 1000) {
      await session.insertPlaced(() => run('.uno:InsertTable', {'Columns': ('long', c), 'Rows': ('long', r)}), 'wide');
    }
  }

  Future<void> picture() async {
    final path = await pickFile(context, palette, title: 'Insert picture', extensions: ['png', 'jpg', 'jpeg', 'gif', 'svg', 'webp', 'bmp', 'tif', 'tiff']);
    if (path == null) return;
    try {
      final url = await session.bring(path);
      await session.insertPlaced(() => run('.uno:InsertGraphic', {'FileName': ('string', url)}));
    } catch (e) {
      await say('The picture could not be added', '$e');
    }
  }

  Future<void> media() async {
    final path = await pickFile(context, palette, title: 'Insert video or sound', extensions: ['mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi', 'mp3', 'wav', 'ogg', 'm4a', 'flac']);
    if (path == null) return;
    try {
      final url = await session.bring(path);
      await session.insertPlaced(() => session.run('.uno:InsertAVMedia', {'URL': ('string', url), 'IsLink': ('boolean', false)}));
    } catch (e) {
      await say('It could not be added', '$e');
    }
  }

  Future<void> smartArt() async {
    final kind = await pickOne(context, palette, 'SmartArt', smartKinds.keys.toList());
    if (kind == null || !context.mounted) return;
    final typed = await prompt(context, palette, '$kind: the words', [kind == 'Hierarchy' ? 'One a line; indent what goes under' : 'One a line'],
        initial: [kind == 'Hierarchy' ? 'Lead\n  First\n  Second' : 'First\nSecond\nThird'], ok: 'Insert', lines: 8);
    final items = smartItems(typed?[0] ?? '');
    if (items.isEmpty || session.closed) return;
    // Out of any text first, or it is pasted into the words.
    session.engine.key(0, 0, 1281);
    session.engine.key(1, 0, 1281);
    session.engine.key(0, 0, 1281);
    session.engine.key(1, 0, 1281);
    // Twips to centimetres.
    const cm = 2.54 / 1440;
    final name = '$smartName${smartKinds[kind]}-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    await session.insertPlaced(() {
      session.engine.paste({'application/x-openoffice-drawing;windows_formatname="Drawing Format"': smartPaste(kind, items, session.width * cm * 0.6, session.height * cm * 0.6, name)});
      session.touched();
    }, 'box');
  }

  Future<void> themes() async {
    if (session.deck == null) return say('Themes', 'Themes are only kept in PowerPoint files (.pptx).');
    final name = await pickOne(context, palette, 'Themes', slideThemes.keys.toList(), current: session.deck!.theme);
    if (name == null || session.closed) return;
    try {
      await session.applyTheme(name);
    } on StepError catch (e) {
      await say('The theme could not be applied', e.message);
    }
  }

  Future<void> slideMaster() async {
    try {
      await editSlideMaster(context, palette, session);
    } on StepError catch (e) {
      await say('The slide master could not be changed', e.message);
    }
  }

  Future<void> link() async {
    final selected = (await session.engine.copy())['text/plain;charset=utf-8'] ?? '';
    session.held = null;
    if (!context.mounted) return;
    final v = await prompt(context, palette, 'Link', ['Text', 'Address'], initial: [session.kind == DocKind.sheet ? '' : selected, ''], ok: 'Insert');
    if (v == null || v[1].isEmpty) return;
    final outside = session.graphic == null && !session.cursorVisible;
    run('.uno:SetHyperlink', {'Hyperlink.Text': ('string', v[0].isEmpty ? v[1] : v[0]), 'Hyperlink.URL': ('string', v[1])});
    if (session.kind != DocKind.slides || !outside) return;
    // Outside a text box LibreOffice makes one for the link, a little too
    // narrow for it: its right side is pulled out.
    for (var i = 0; i < 20 && session.graphic == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final box = session.graphic;
    if (box == null || session.closed) return;
    final y = box.center.dy.round();
    session.engine.send(['gsel', 0, box.right.round(), y]);
    session.engine.send(['gsel', 1, (box.right + box.width * 0.35).round(), y]);
  }

  Future<void> comment() async {
    if (!await named(context, palette) || !context.mounted) return;
    final v = await prompt(context, palette, 'New comment', ['Comment'], ok: 'Add', lines: 4);
    if (v != null && v[0].trim().isNotEmpty) {
      final before = {...session.windows.keys};
      run('.uno:InsertAnnotation', {'Text': ('string', v[0])});
      // Impress puts its own box of the comment over the slide, drawn blank:
      // the words are in ours already, and the panel has them.
      if (session.kind == DocKind.slides) {
        for (var i = 0; i < 30 && !session.closed; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          final mine = session.windows.keys.where((id) => !before.contains(id)).toList();
          if (mine.isEmpty) continue;
          for (final id in mine) {
            session.engine.send(['wclose', id]);
            session.windows.remove(id);
          }
          break;
        }
      }
      // Writer leaves the keyboard inside the new comment: back to the text.
      if (session.kind == DocKind.text) session.leaveComment();
      await session.refreshComments();
    }
  }

  Future<void> renameSheet(int index) async {
    final v = await prompt(context, palette, 'Rename sheet', ['Name'], initial: [session.parts[index]], ok: 'Rename');
    if (v != null && v[0].trim().isNotEmpty) {
      run('.uno:RenameTable', {'Index': ('unsigned short', index + 1), 'Name': ('string', v[0].trim())});
      session.engine.send(['state']);
    }
  }

  /// Freezes what is above and left of [at], wherever the cursor is, and puts
  /// the cursor back. LibreOffice's own "first row" commands save nothing.
  void freezeAt(String at) {
    final back = session.cellAddress;
    void go(String cell) => session.look('.uno:GoToCell', {'ToPoint': ('string', cell)});
    if (session.isOn('.uno:FreezePanes')) run('.uno:FreezePanes');
    go(at);
    run('.uno:FreezePanes');
    if (back.isNotEmpty) go(back);
  }

  /// A column chart: of the selected cells in a sheet, of sample numbers
  /// elsewhere. LibreOffice starts its wizard, which a LibreOfficeKit window
  /// cannot show, and leaves the chart open for editing: Escape puts it down.
  Future<void> chart() async {
    // It opens for editing: once out of that it is picked, and is placed.
    await session.insertPlaced(() async {
      run('.uno:InsertObjectChart');
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      if (session.closed) return;
      session.engine.key(0, 0, 1281);
      session.engine.key(1, 0, 1281);
    }, 'box');
    await session.themeNewChart();
    if (session.kind != DocKind.sheet || session.closed) return;
    try {
      await placeChart(session.engine);
      session.engine.send(['repaint']);
    } on StepError {
      // It stays where LibreOffice put it.
    }
  }

  Future<void> insertSheet() async {
    var n = session.parts.length + 1;
    while (session.parts.contains('Sheet$n')) {
      n++;
    }
    run('.uno:Insert', {'Index': ('unsigned short', session.parts.length + 1), 'Name': ('string', 'Sheet$n')});
    session.engine.send(['state']);
  }

  Future<void> layout() async {
    // com.sun.star.presentation layouts, as Impress numbers them.
    const layouts = {
      'Blank': 20,
      'Title slide': 0,
      'Title and content': 1,
      'Title only': 19,
      'Two content': 3,
      'Content and two': 12,
      'Two and content': 15,
      'Content over content': 14,
      'Four content': 18,
      'Centred text': 32,
    };
    final l = await pickOne(context, palette, 'Slide layout', layouts.keys.toList());
    if (l != null) run('.uno:AssignLayout', {'WhatLayout': ('long', layouts[l]!)});
  }

  Future<void> background() async {
    final c = await pickColour(context, palette, 'Slide background');
    if (c != null && c >= 0) run('.uno:FillPageColor', {'FillColor': ('long', c)});
  }

  /// Paper, direction and margins, for the page style the cursor is in.
  Future<void> pageSetup() async {
    // In hundredths of a millimetre.
    const papers = {'A4': (21000, 29700), 'A5': (14800, 21000), 'A3': (29700, 42000), 'Letter': (21590, 27940), 'Legal': (21590, 35560)};
    final paper = await pickOne(context, palette, 'Paper size', [for (final p in papers.keys) ...['$p, portrait', '$p, landscape']]);
    if (paper == null || !context.mounted) return;
    final margin = await prompt(context, palette, 'Margins (cm)', ['Left and right', 'Top and bottom'], initial: ['2', '2']);
    if (margin == null) return;
    var (w, h) = papers[paper.split(',').first]!;
    if (paper.endsWith('landscape')) (w, h) = (h, w);
    run('.uno:AttributePageSize', {'AttributePageSize.Width': ('long', w), 'AttributePageSize.Height': ('long', h)});
    final lr = centimetres(margin[0]), tb = centimetres(margin[1]);
    if (lr != null) run('.uno:PageLRMargin', {'Page.Left': ('long', lr), 'Page.Right': ('long', lr)});
    if (tb != null) run('.uno:PageULMargin', {'Page.Upper': ('long', tb), 'Page.Lower': ('long', tb)});
  }

  Future<void> slideSize() async {
    const sizes = {'Widescreen 16:9': (28000, 15750), 'Standard 4:3': (25400, 19050)};
    final s = await pickOne(context, palette, 'Slide size', sizes.keys.toList());
    if (s != null) run('.uno:AttributePageSize', {'AttributePageSize.Width': ('long', sizes[s]!.$1), 'AttributePageSize.Height': ('long', sizes[s]!.$2)});
  }

  /// A new part of the text in columns.
  Future<void> columns() async {
    final n = await pickOne(context, palette, 'Columns from here', ['2', '3']);
    if (n == null) return;
    run('.uno:InsertSection', {'Name': ('string', 'Columns${DateTime.now().millisecondsSinceEpoch % 100000}'), 'Columns': ('short', int.parse(n))});
  }

  Future<void> spacing() async {
    const choices = {
      'Single lines': '.uno:SpacePara1',
      'One and a half lines': '.uno:SpacePara15',
      'Double lines': '.uno:SpacePara2',
      'More space around the paragraph': '.uno:ParaspaceIncrease',
      'Less space around the paragraph': '.uno:ParaspaceDecrease',
      'Hanging indent': '.uno:HangingIndent',
    };
    final c = await pickOne(context, palette, 'Spacing', choices.keys.toList());
    if (c != null) run(choices[c]!);
  }

  Future<void> symbol() async {
    const symbols = [
      '— em dash', '– en dash', '… ellipsis', '• bullet', '· middle dot', '© copyright', '® registered', '™ trademark', '° degree', '± plus or minus',
      '× multiply', '÷ divide', '≈ about', '≠ not equal', '≤ at most', '≥ at least', '√ root', '∑ sum', 'π pi', 'µ micro', 'Ω ohm', 'α alpha',
      'β beta', 'Δ delta', '€ euro', '£ pound', '₹ rupee', '¥ yen', '¢ cent', '§ section', '¶ paragraph', '→ right arrow', '← left arrow',
      '↑ up arrow', '↓ down arrow', '✓ tick', '✗ cross', '½ half', '¼ quarter', '¾ three quarters', '“ ” quotes',
    ];
    final s = await pickOne(context, palette, 'Symbol', symbols);
    if (s != null) run('.uno:InsertText', {'Text': ('string', s.substring(0, s.indexOf(' ')))});
  }

  Future<void> sort() async {
    final v = await prompt(context, palette, 'Sort the selection', ['By column number (1 is the first selected)'], initial: ['1'], ok: 'Next');
    final column = v == null ? null : int.tryParse(v[0].trim());
    if (column == null || column < 1 || !context.mounted) return;
    final how = await ask(context, palette, 'Order', 'The first row of the selection is kept as headings in the last two.', ['A to Z', 'Z to A', 'A to Z, headings', 'Z to A, headings']);
    if (how == null) return;
    run('.uno:DataSort', {
      'ByRows': ('boolean', true),
      'HasHeader': ('boolean', how.endsWith('headings')),
      'Col1': ('long', column),
      'Ascending1': ('boolean', how.startsWith('A')),
    });
  }

  /// Every cell of the selection boxed, its outline only, or nothing.
  Future<void> borders() async {
    final how = await chooseOne(context, palette, 'Borders', ['All', 'Outline', 'Bottom', 'None']);
    if (how != null) session.run('.uno:SetBorderStyle', null, borderArguments(how));
  }
}

/// "2", "2.5" or "2,5" centimetres as hundredths of a millimetre.
int? centimetres(String s) {
  final v = double.tryParse(s.trim().replaceAll(',', '.'));
  return v == null || v < 0 || v > 20 ? null : (v * 1000).round();
}

Act _u(String label, IconData icon, String command, {String? toggle, String? key, bool text = false}) =>
    Act(label, icon, (d) => d.run(command), toggle: toggle, key: key, text: text);

/// A shape put on the slide. The arrow is taken back up afterwards, or the
/// next click on the slide would draw another one.
Act _shape(String label, IconData icon, String command) => Act(label, icon, (d) {
      d.run(command);
      d.session.look('.uno:SelectObject');
    });

/// A command that only opens something or moves about.
Act _look(String label, IconData icon, String command, {String? toggle, String? key, bool text = false}) =>
    Act(label, icon, (d) => d.session.look(command), toggle: toggle, key: key, text: text);

const _gap = Act('', Icons.more_vert, _nothing);
void _nothing(Doer d) {}
bool isGap(Act a) => identical(a, _gap);

List<Act> _clipboard() => [
      Act('Undo', Icons.undo_rounded, (d) => d.run('.uno:Undo'), key: 'Ctrl+Z'),
      Act('Redo', Icons.redo_rounded, (d) => d.run('.uno:Redo'), key: 'Ctrl+Y'),
      _gap,
    ];

List<Act> _character() => [
      Act('Font', Icons.font_download_outlined, (d) => d.font(), value: '.uno:CharFontName', text: true),
      Act('Font size', Icons.format_size_rounded, (d) => d.fontSize(), value: '.uno:FontHeight', text: true),
      _u('Bold', Icons.format_bold_rounded, '.uno:Bold', toggle: '.uno:Bold', key: 'Ctrl+B'),
      _u('Italic', Icons.format_italic_rounded, '.uno:Italic', toggle: '.uno:Italic', key: 'Ctrl+I'),
      _u('Underline', Icons.format_underlined_rounded, '.uno:Underline', toggle: '.uno:Underline', key: 'Ctrl+U'),
      _u('Strikethrough', Icons.strikethrough_s_rounded, '.uno:Strikeout', toggle: '.uno:Strikeout'),
      Act('Text colour', Icons.format_color_text_rounded, (d) => d.colour('.uno:Color', 'Color', 'Text colour')),
    ];

List<Act> _align() => [
      _u('Align left', Icons.format_align_left_rounded, '.uno:LeftPara', toggle: '.uno:LeftPara', key: 'Ctrl+L'),
      _u('Centre', Icons.format_align_center_rounded, '.uno:CenterPara', toggle: '.uno:CenterPara', key: 'Ctrl+E'),
      _u('Align right', Icons.format_align_right_rounded, '.uno:RightPara', toggle: '.uno:RightPara', key: 'Ctrl+R'),
      _u('Justify', Icons.format_align_justify_rounded, '.uno:JustifyPara', toggle: '.uno:JustifyPara', key: 'Ctrl+J'),
    ];

List<Act> _lists() => [
      _u('Bullets', Icons.format_list_bulleted_rounded, '.uno:DefaultBullet', toggle: '.uno:DefaultBullet'),
      _u('Numbering', Icons.format_list_numbered_rounded, '.uno:DefaultNumbering', toggle: '.uno:DefaultNumbering'),
      _u('Indent', Icons.format_indent_increase_rounded, '.uno:IncrementIndent'),
      _u('Outdent', Icons.format_indent_decrease_rounded, '.uno:DecrementIndent'),
    ];

List<Act> _spacing() => [Act('Spacing', Icons.format_line_spacing_rounded, (d) => d.spacing(), text: true)];

Map<String, List<Act>> toolbarFor(DocKind kind) => switch (kind) {
      DocKind.text => {
          'Home': [
            ..._clipboard(),
            Act('Style', Icons.style_outlined, (d) => d.style(), value: '.uno:StyleApply', text: true),
            ..._character(),
            Act('Highlight', Icons.border_color_rounded, (d) => d.colour('.uno:CharBackColor', 'CharBackColor', 'Highlight')),
            _u('Superscript', Icons.superscript_rounded, '.uno:SuperScript', toggle: '.uno:SuperScript'),
            _u('Subscript', Icons.subscript_rounded, '.uno:SubScript', toggle: '.uno:SubScript'),
            _u('Clear formatting', Icons.format_clear_rounded, '.uno:ResetAttributes'),
            _look('Format painter', Icons.format_paint_outlined, '.uno:FormatPaintbrush', toggle: '.uno:FormatPaintbrush'),
            _gap,
            ..._align(),
            ..._lists(),
            ..._spacing(),
          ],
          'Insert': [
            Act('Table', Icons.table_chart_outlined, (d) => d.table(), text: true),
            Act('Text box or shape', Icons.category_outlined, (d) => d.shapeOrBox(), text: true),
            Act('Equation', Icons.calculate_outlined, (d) => d.equation(), text: true),
            Act('Picture', Icons.image_outlined, (d) => d.picture(), text: true),
            Act('Chart', Icons.bar_chart_rounded, (d) => d.chart(), text: true),
            Act('Change chart', Icons.edit_note_rounded, (d) => d.changeChart(), text: true),
            Act('Link', Icons.link_rounded, (d) => d.link(), key: 'Ctrl+K', text: true),
            Act('Comment', Icons.add_comment_outlined, (d) => d.comment(), key: 'Ctrl+Alt+M', text: true),
            _gap,
            _u('Page break', Icons.insert_page_break_outlined, '.uno:InsertPagebreak', key: 'Ctrl+Enter', text: true),
            Act('Header', Icons.vertical_align_top_rounded, (d) => d.run('.uno:InsertPageHeader', {'PageStyle': ('string', d.session.state('.uno:PageStyleName').isEmpty ? 'Default Page Style' : d.session.state('.uno:PageStyleName')), 'On': ('boolean', true)}), text: true),
            Act('Footer', Icons.vertical_align_bottom_rounded, (d) => d.run('.uno:InsertPageFooter', {'PageStyle': ('string', d.session.state('.uno:PageStyleName').isEmpty ? 'Default Page Style' : d.session.state('.uno:PageStyleName')), 'On': ('boolean', true)}), text: true),
            Act('Page number', Icons.pin_outlined, (d) => insertPageNumber(d.session), text: true),
            Act('Symbol', Icons.emoji_symbols_rounded, (d) => d.symbol()),
          ],
          'Layout': [
            Act('Page setup', Icons.description_outlined, (d) => d.pageSetup(), text: true),
            Act('Page colour', Icons.format_color_fill_rounded, (d) => d.pageColour(), text: true),
            Act('Watermark', Icons.water_drop_outlined, (d) => d.watermark(), text: true),
            Act('Columns', Icons.view_column_outlined, (d) => d.columns(), text: true),
            ..._spacing(),
            _gap,
            _u('Row above', Icons.table_rows_rounded, '.uno:InsertRowsBefore', text: true),
            _u('Row below', Icons.table_rows_rounded, '.uno:InsertRowsAfter', text: true),
            _u('Column left', Icons.view_column_rounded, '.uno:InsertColumnsBefore', text: true),
            _u('Column right', Icons.view_column_rounded, '.uno:InsertColumnsAfter', text: true),
            _u('Delete row', Icons.delete_sweep_outlined, '.uno:DeleteRows'),
            _u('Delete column', Icons.delete_outline_rounded, '.uno:DeleteColumns'),
            _u('Merge cells', Icons.merge_type_rounded, '.uno:MergeCells'),
            Act('Table borders', Icons.border_all_rounded, (d) => d.borders()),
            Act('Cell shading', Icons.format_color_fill_rounded, (d) => d.cellShading()),
          ],
          'References': [
            Act('Table of contents', Icons.toc_rounded, (d) => d.tableOfContents(), text: true),
            _u('Footnote', Icons.notes_rounded, '.uno:InsertFootnote', text: true),
            Act('Caption', Icons.label_outline_rounded, (d) => d.caption(), text: true),
            Act('Cross-reference', Icons.south_east_rounded, (d) => d.crossReference(), text: true),
            Act('Mail merge', Icons.mail_outline_rounded, (d) => d.mailMergePanel(), text: true),
          ],
          'Review': _review(tracked: true),
          'View': [Act('Headings', Icons.segment_rounded, (d) => headingsShown.value = !headingsShown.value, text: true), ..._view()],
        },
      DocKind.sheet => {
          'Home': [
            ..._clipboard(),
            Act('Paste values', Icons.content_paste_go_rounded, pasteValues, key: 'Ctrl+Shift+V'),
            _gap,
            ..._character(),
            Act('Fill colour', Icons.format_color_fill_rounded, (d) => d.colour('.uno:BackgroundColor', 'BackgroundColor', 'Fill colour')),
            Act('Borders', Icons.border_all_rounded, (d) => d.borders()),
            _gap,
            _u('Align left', Icons.format_align_left_rounded, '.uno:AlignLeft', toggle: '.uno:AlignLeft'),
            _u('Centre', Icons.format_align_center_rounded, '.uno:AlignHorizontalCenter', toggle: '.uno:AlignHorizontalCenter'),
            _u('Align right', Icons.format_align_right_rounded, '.uno:AlignRight', toggle: '.uno:AlignRight'),
            _u('Wrap text', Icons.wrap_text_rounded, '.uno:WrapText', toggle: '.uno:WrapText'),
            _u('Merge', Icons.merge_type_rounded, '.uno:ToggleMergeCells', toggle: '.uno:ToggleMergeCells'),
            _gap,
            Act('Number format', Icons.pin_rounded, numberFormatPanel, key: 'Ctrl+1'),
            _u('Currency', Icons.attach_money_rounded, '.uno:NumberFormatCurrency'),
            _u('Percent', Icons.percent_rounded, '.uno:NumberFormatPercent'),
            _u('Date', Icons.calendar_today_rounded, '.uno:NumberFormatDate'),
            _u('Plain number', Icons.numbers_rounded, '.uno:NumberFormatStandard'),
            _u('More decimals', Icons.exposure_plus_1_rounded, '.uno:NumberFormatIncDecimals'),
            _u('Fewer decimals', Icons.exposure_neg_1_rounded, '.uno:NumberFormatDecDecimals'),
            Act('Conditional formatting', Icons.gradient_rounded, conditionPanel),
            Act('Cell style', Icons.style_outlined, (d) => d.style()),
            Act('Hide or show', Icons.visibility_off_outlined, hideOrShow, text: true),
          ],
          'Insert': [
            Act('Pivot table', Icons.pivot_table_chart_rounded, (d) => d.pivotTable(), text: true),
            Act('Picture', Icons.image_outlined, (d) => d.picture(), text: true),
            Act('Chart', Icons.bar_chart_rounded, (d) => d.chart(), text: true),
            Act('Change chart', Icons.edit_note_rounded, (d) => d.changeChart(), text: true),
            Act('Link', Icons.link_rounded, (d) => d.link(), key: 'Ctrl+K', text: true),
            Act('Comment', Icons.add_comment_outlined, (d) => d.comment(), text: true),
            _gap,
            _u('Row above', Icons.table_rows_rounded, '.uno:InsertRowsBefore', text: true),
            _u('Column left', Icons.view_column_rounded, '.uno:InsertColumnsBefore', text: true),
            _u('Delete row', Icons.delete_sweep_outlined, '.uno:DeleteRows', text: true),
            _u('Delete column', Icons.delete_outline_rounded, '.uno:DeleteColumns', text: true),
            Act('New sheet', Icons.add_box_outlined, (d) => d.insertSheet(), text: true),
          ],
          'Data': [
            _u('Sort A to Z', Icons.arrow_downward_rounded, '.uno:SortAscending', text: true),
            _u('Sort Z to A', Icons.arrow_upward_rounded, '.uno:SortDescending', text: true),
            Act('Sort…', Icons.sort_rounded, (d) => d.sort(), text: true),
            _u('Filter', Icons.filter_alt_outlined, '.uno:DataFilterAutoFilter', toggle: '.uno:DataFilterAutoFilter', key: 'Ctrl+Shift+L', text: true),
            _u('Sum', Icons.functions_rounded, '.uno:AutoSum', key: 'Alt+=', text: true),
            _u('Fill down', Icons.vertical_align_bottom_rounded, '.uno:FillDown', key: 'Ctrl+D', text: true),
            // Without the argument LibreOffice asks "rows or columns?" in a
            // dialog that never reaches the app. Calc's outline marks are not
            // drawn either, so folding has buttons of its own.
            Act('Group rows', Icons.unfold_less_rounded, (d) => d.run('.uno:Group', {'RowOrCol': ('string', 'R')}), text: true),
            Act('Ungroup rows', Icons.unfold_more_rounded, (d) => d.run('.uno:Ungroup', {'RowOrCol': ('string', 'R')}), text: true),
            _u('Hide group', Icons.visibility_off_outlined, '.uno:HideDetail', text: true),
            _u('Show group', Icons.visibility_outlined, '.uno:ShowDetail', text: true),
            _gap,
            Act('Text to columns', Icons.view_week_outlined, textToColumns, text: true),
            Act('Remove duplicates', Icons.playlist_remove_rounded, removeDuplicatesPanel, text: true),
            Act('Validation', Icons.rule_rounded, validationPanel, text: true),
            Act('Names', Icons.label_outline_rounded, namesPanel, text: true),
          ],
          'Page layout': [
            Act('Page setup', Icons.description_outlined, pageSetupPanel, text: true),
            Act('Print area', Icons.crop_free_rounded, printAreaMenu, text: true),
            Act('Print', Icons.print_outlined, (d) => printDocument(d.context, d.palette, d.session), key: 'Ctrl+P', text: true),
          ],
          'Review': [
            ..._review(),
            _gap,
            Act('Protect sheet', Icons.lock_outline_rounded, protectPanel, text: true),
          ],
          'View': [
            _u('Freeze panes', Icons.grid_on_rounded, '.uno:FreezePanes', toggle: '.uno:FreezePanes', text: true),
            Act('Freeze first row', Icons.horizontal_rule_rounded, (d) => d.freezeAt('A2'), text: true),
            Act('Freeze first column', Icons.more_vert_rounded, (d) => d.freezeAt('B1'), text: true),
          ],
        },
      DocKind.slides || DocKind.drawing => {
          'Home': [
            ..._clipboard(),
            _u('New slide', Icons.add_to_photos_outlined, '.uno:InsertPage', key: 'Ctrl+M', text: true),
            Act('Duplicate', Icons.copy_rounded, (d) => d.session.duplicateSlide(), text: true),
            _u('Delete slide', Icons.delete_outline_rounded, '.uno:DeletePage'),
            Act('Layout', Icons.dashboard_outlined, (d) => d.layout(), text: true),
            Act('Arrange', Icons.align_horizontal_left_rounded, (d) => d.arrange(), text: true),
            _gap,
            ..._character(),
            ..._align(),
            ..._lists(),
          ],
          'Insert': [
            _u('Text box', Icons.text_fields_rounded, '.uno:Text?CreateDirectly:bool=true', text: true),
            Act('Picture', Icons.image_outlined, (d) => d.picture(), text: true),
            Act('Video or sound', Icons.movie_outlined, (d) => d.media(), text: true),
            Act('SmartArt', Icons.account_tree_outlined, (d) => d.smartArt(), text: true),
            Act('Chart', Icons.bar_chart_rounded, (d) => d.chart(), text: true),
            Act('Change chart', Icons.edit_note_rounded, (d) => d.changeChart(), text: true),
            _shape('Rectangle', Icons.rectangle_outlined, '.uno:BasicShapes.rectangle'),
            _shape('Ellipse', Icons.circle_outlined, '.uno:BasicShapes.ellipse'),
            _shape('Line', Icons.horizontal_rule_rounded, '.uno:Line'),
            _shape('Arrow', Icons.arrow_right_alt_rounded, '.uno:ArrowShapes.right-arrow'),
            _shape('Star', Icons.star_outline_rounded, '.uno:StarShapes.star5'),
            Act('Table', Icons.table_chart_outlined, (d) => d.table(), text: true),
            Act('Link', Icons.link_rounded, (d) => d.link(), key: 'Ctrl+K'),
            Act('Comment', Icons.add_comment_outlined, (d) => d.comment()),
            Act('Fill colour', Icons.format_color_fill_rounded, (d) => d.colour('.uno:FillColor', 'FillColor', 'Fill colour')),
            Act('Line colour', Icons.border_color_rounded, (d) => d.colour('.uno:XLineColor', 'XLineColor', 'Line colour')),
            _u('Bring forward', Icons.flip_to_front_rounded, '.uno:Forward'),
            _u('Send back', Icons.flip_to_back_rounded, '.uno:Backward'),
          ],
          'Slide show': [
            Act('From the start', Icons.play_arrow_rounded, (d) => present(d.context, d.session), key: 'F5', text: true),
            Act('From this slide', Icons.play_circle_outline_rounded, (d) => present(d.context, d.session, from: d.session.part), key: 'Shift+F5', text: true),
            Act('Presenter view', Icons.co_present_rounded, (d) => present(d.context, d.session, from: d.session.part, presenter: true), key: 'Alt+F5', text: true),
            Act('Notes', Icons.speaker_notes_outlined, (d) => toggleNotes(), text: true),
          ],
          // Its toolbar and gallery are in transition_panel.dart.
          'Transitions': [],
          // No master slide view (the engine paints the ordinary slides there).
          'Design': [
            Act('Themes', Icons.palette_outlined, (d) => d.themes(), text: true),
            Act('Slide master', Icons.auto_awesome_mosaic_outlined, (d) => d.slideMaster(), text: true),
            Act('Slide size', Icons.aspect_ratio_rounded, (d) => d.slideSize(), text: true),
            Act('Background', Icons.wallpaper_rounded, (d) => d.background(), text: true),
          ],
          'Animations': [Act('Animations', Icons.animation_rounded, (d) => d.animations(), text: true)],
          'Review': _review(),
        },
    };

/// Tracked changes are Writer's alone here: Calc's are not kept in .xlsx and
/// Impress has none.
List<Act> _review({bool tracked = false}) => [
      Act('Spelling', Icons.spellcheck_rounded, (d) => d.spellingPanel(), key: 'F7', text: true),
      _look('Mark misspellings', Icons.abc_rounded, '.uno:SpellOnline', toggle: '.uno:SpellOnline', text: true),
      Act('New comment', Icons.add_comment_outlined, (d) => d.comment(), text: true),
      if (tracked) ...[
      _gap,
      _u('Track changes', Icons.edit_note_rounded, '.uno:TrackChanges', toggle: '.uno:TrackChanges', key: 'Ctrl+Shift+E', text: true),
      _look('Show changes', Icons.visibility_outlined, '.uno:ShowTrackedChanges', toggle: '.uno:ShowTrackedChanges', text: true),
      _u('Accept all', Icons.done_all_rounded, '.uno:AcceptAllTrackedChanges', text: true),
      _u('Reject all', Icons.remove_done_rounded, '.uno:RejectAllTrackedChanges', text: true),
      ],
    ];

List<Act> _view() => [
      _look('Formatting marks', Icons.format_textdirection_l_to_r_rounded, '.uno:ControlCodes', toggle: '.uno:ControlCodes', key: 'Ctrl+Shift+8', text: true),
    ];

/// A page number: where the cursor is in a header or footer, and otherwise at
/// the end of the page's footer (made if there is none), not into the words.
Future<void> insertPageNumber(DocSession s) async {
  Map<String, Object?> ref(String name) => {r'$ref': name};
  final at = await s.engine.api([
    {'call': ['controller', 'getViewCursor'], 'let': 'cursor'},
    {'call': ['cursor', 'getText'], 'let': 'text'},
    {'call': ['text', 'getImplementationName'], 'let': 'kind'},
    {'get': ['cursor', 'PageStyleName'], 'let': 'style'},
    {'out': ref('kind')},
    {'out': ref('style')},
  ]);
  if (at.first == 'SwXHeadFootText') {
    s.run('.uno:InsertPageNumberField');
    return;
  }
  await s.api([
    {'call': ['doc', 'getStyleFamilies'], 'let': 'families'},
    {'call': ['families', 'getByName', 'PageStyles'], 'let': 'pages'},
    {'call': ['pages', 'getByName', at[1]], 'let': 'page'},
    {'set': ['page', 'FooterIsOn', true]},
    {'get': ['page', 'FooterText'], 'let': 'footer'},
    {'new': 'com.sun.star.text.textfield.PageNumber', 'let': 'number'},
    {'set': ['number', 'NumberingType', 4]}, // 1, 2, 3
    {'set': ['number', 'SubType', 1]}, // of this page
    {'call': ['footer', 'getEnd'], 'let': 'end'},
    {'call': ['footer', 'insertTextContent', ref('end'), ref('number'), false]},
  ], undo: 'Page number');
  s.tell('Page number added at the foot of the page');
}

/// The file name offered for a copy.
String suggestedName(DocSession s, String ext) {
  final t = s.title;
  final dot = t.lastIndexOf('.');
  final base = dot > 0 && saveFormats(s.kind).containsKey(t.substring(dot + 1).toLowerCase()) ? t.substring(0, dot) : t;
  return '$base.$ext';
}
