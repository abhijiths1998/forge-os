// Around the page: find and replace, comments and changes, the formula bar
// and sheet tabs, the slide list, the status bar, and the frame for
// LibreOffice's own dialogs.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/deck_session.dart';
import '../doc/functions.dart';
import '../doc/keys.dart';
import '../doc/session.dart';
import '../doc/sheet_ops.dart';
import '../doc/sheet_uno.dart';
import '../engine/engine.dart';
import 'actions.dart';
import 'author.dart';
import 'dialogs.dart';
import '../doc/language.dart';
import 'doc_view.dart';

class FindBar extends StatefulWidget {
  const FindBar({super.key, required this.palette, required this.session, required this.replace, required this.onClose});

  final ForgePalette palette;
  final DocSession session;
  final bool replace;
  final VoidCallback onClose;

  @override
  State<FindBar> createState() => _FindBarState();
}

class _FindBarState extends State<FindBar> {
  final _find = TextEditingController();
  final _with = TextEditingController();
  final _focus = FocusNode();
  bool _case = false;

  @override
  void initState() {
    super.initState();
    // autofocus would leave the keyboard on the page, which has it already.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(FindBar old) {
    super.didUpdateWidget(old);
    if (old.replace != widget.replace) _focus.requestFocus();
  }

  void _search(int command, {bool back = false}) {
    if (_find.text.isEmpty) return;
    final s = widget.session..searchFailed = false;
    final args = <String, (String, Object)>{
      'SearchItem.SearchString': ('string', _find.text),
      'SearchItem.ReplaceString': ('string', _with.text),
      'SearchItem.Command': ('long', command),
      'SearchItem.Backward': ('boolean', back),
      // Ignore case unless asked otherwise.
      'SearchItem.TransliterateFlags': ('long', _case ? 0 : 256),
    };
    command >= 2 ? s.run('.uno:ExecuteSearch', args) : s.look('.uno:ExecuteSearch', args);
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    Widget field(TextEditingController c, String hint, {FocusNode? focus}) => SizedBox(
          width: 220,
          child: TextField(
            controller: c,
            focusNode: focus,
            onSubmitted: (_) => _search(0, back: HardwareKeyboard.instance.isShiftPressed),
            style: TextStyle(fontSize: 13, color: p.text),
            decoration: InputDecoration(hintText: hint, isDense: true),
          ),
        );
    return Escapes(
      onEscape: widget.onClose,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          field(_find, 'Find', focus: _focus),
          PillButton(palette: p, label: 'Next', onTap: () => _search(0)),
          PillButton(palette: p, label: 'Previous', onTap: () => _search(0, back: true)),
          if (widget.replace) ...[
            field(_with, 'Replace with'),
            PillButton(palette: p, label: 'Replace', onTap: () => _search(2)),
            PillButton(palette: p, label: 'Replace all', onTap: () => _search(3)),
          ],
          // Filled with a tick when on, plain when off.
          PillButton(palette: p, label: 'Match case', filled: _case, icon: _case ? Icons.check_rounded : null, onTap: () => setState(() => _case = !_case)),
          ListenableBuilder(
            listenable: widget.session,
            builder: (context, _) => Text(widget.session.searchFailed ? 'Not found' : '', style: TextStyle(fontSize: 12.5, color: p.dimText)),
          ),
          IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded, size: 16), onPressed: widget.onClose),
        ]),
      ),
    );
  }
}

/// Comments and tracked changes beside the page.
class ReviewPanel extends StatelessWidget {
  const ReviewPanel({super.key, required this.palette, required this.session, required this.page, required this.onClose});

  final ForgePalette palette;
  final DocSession session;
  final VoidCallback onClose;

  /// The page's keyboard focus, given back after an action so that typing
  /// goes on into the document and not onto the button.
  final FocusNode page;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final s = session;
    Widget card(String who, String text, List<Widget> actions) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: GlassCard(
            palette: p,
            padding: const EdgeInsets.all(10),
            radius: 12,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(who, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: p.dimText)),
              const SizedBox(height: 4),
              Text(text, style: TextStyle(fontSize: 13, color: p.text)),
              if (actions.isNotEmpty) Wrap(children: actions),
            ]),
          ),
        );
    Widget small(String label, Future<void> Function() onTap) => TextButton(
        onPressed: () async {
          await onTap();
          page.requestFocus();
        },
        child: Text(label, style: TextStyle(fontSize: 12, color: p.accent)));

    return SizedBox(
      width: 280,
      child: Column(children: [
        Row(children: [
          const SizedBox(width: 12),
          Expanded(child: Text('Review', style: TextStyle(fontWeight: FontWeight.w700, color: p.text))),
          IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded, size: 16), onPressed: onClose),
        ]),
        Expanded(
          child: ListView(padding: const EdgeInsets.symmetric(horizontal: 8), children: [
            if (s.comments.isEmpty && s.changes.isEmpty)
              Padding(padding: const EdgeInsets.all(8), child: Text('No comments or tracked changes.', style: TextStyle(fontSize: 12.5, color: p.dimText))),
            for (final c in s.comments)
              card('${c['author'] ?? ''}${_when(c['dateTime'])}${c['resolved'] == 'true' ? '  · resolved' : ''}', _plain('${c['text'] ?? c['html'] ?? ''}'), [
                // LibreOfficeKit has no reply to a sheet's or a slide's comment.
                if (s.kind == DocKind.text) small('Reply', () async {
                  if (!await named(context, p) || !context.mounted) return;
                  final v = await prompt(context, p, 'Reply', ['Reply'], ok: 'Reply', lines: 3);
                  if (v != null && v[0].isNotEmpty) {
                    final before = {for (final x in s.comments) '${x['id']}'};
                    s.run('.uno:ReplyComment', {'Id': ('string', c['id']!), 'Text': ('string', v[0])});
                    await s.refreshComments();
                    s.engine.key(0, 0, 1281);
                    s.engine.key(1, 0, 1281);
                    // LibreOffice puts a line quoting the comment after the
                    // reply: the new one is written again as typed.
                    final made = s.comments.where((x) => !before.contains('${x['id']}'));
                    if (made.isNotEmpty) {
                      s.run('.uno:EditAnnotation', {'Id': ('string', '${made.last['id']}'), 'Text': ('string', v[0])});
                    }
                    s.leaveComment();
                    await s.refreshComments();
                  }
                }),
                // Only a text's comment can be marked resolved.
                if (s.kind == DocKind.text) small('Resolve', () async {
                  s.run('.uno:ResolveComment', {'Id': ('string', c['id']!)});
                  await s.refreshComments();
                }),
                small('Delete', () async {
                  final delete = switch (s.kind) { DocKind.sheet => '.uno:DeleteNote', DocKind.slides => '.uno:DeleteAnnotation', _ => '.uno:DeleteComment' };
                  s.run(delete, {'Id': ('string', c['id']!)});
                  await s.refreshComments();
                }),
              ]),
            for (final c in s.changes)
              card('${c['author'] ?? ''}${_when(c['dateTime'])}', '${c['description'] ?? c['type'] ?? 'Change'}${c['comment'] == null || c['comment'] == '' ? '' : '\n${c['comment']}'}', [
                small('Accept', () async {
                  s.run('.uno:AcceptTrackedChange', {'AcceptTrackedChange': ('unsigned short', c['index']!)});
                  await s.refreshChanges();
                }),
                small('Reject', () async {
                  s.run('.uno:RejectTrackedChange', {'RejectTrackedChange': ('unsigned short', c['index']!)});
                  await s.refreshChanges();
                }),
              ]),
          ]),
        ),
      ]),
    );
  }

  /// "  · 30 Dec 13:32", as the engine wrote it: in this computer's time.
  static String _when(Object? stamp) {
    final t = DateTime.tryParse('${stamp ?? ''}'.split(RegExp(r'[,.]')).first);
    if (t == null || t.year < 1990) return '';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    String two(int n) => '$n'.padLeft(2, '0');
    return '  · ${t.day} ${months[t.month - 1]} ${two(t.hour)}:${two(t.minute)}';
  }

  static String _plain(String s) => s
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&')
      .trim();
}

/// The cell's name and what is in it, with the functions offered as one types.
class FormulaBar extends StatefulWidget {
  const FormulaBar({super.key, required this.palette, required this.session, required this.page, this.dense = false});

  /// Less tall, for a small window.
  final bool dense;

  final ForgePalette palette;
  final DocSession session;

  /// Where the keyboard goes back to.
  final FocusNode page;

  @override
  State<FormulaBar> createState() => _FormulaBarState();
}

class _FormulaBarState extends State<FormulaBar> {
  final _text = TextEditingController();
  final _address = TextEditingController();
  final _focus = FocusNode();
  final _addressFocus = FocusNode();
  List<(String, String)> _suggestions = [];
  int _chosen = 0;

  DocSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_sync);
    _focus.addListener(_sync);
    _focus.addListener(_returned);
    _text.addListener(() {
      if (_focus.hasFocus && _had) _at = _text.selection;
    });
    s.barEntry = () => _dirty ? _text.text : null;
    _sync();
  }

  @override
  void dispose() {
    s.removeListener(_sync);
    s.barEntry = null;
    _text.dispose();
    _address.dispose();
    _focus.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    // A dialog takes the focus and gives it back: the words stay. Going to
    // the page gives them up.
    if (!_focus.hasFocus && (!_dirty || widget.page.hasFocus)) {
      _dirty = false;
      if (_text.text != s.cellFormula) _text.text = s.cellFormula;
      _suggestions = [];
    }
    if (!_addressFocus.hasFocus && _address.text != s.cellAddress) _address.text = s.cellAddress;
    setState(() {});
  }

  /// The bar has words the sheet has not been given.
  bool _dirty = false;

  /// Where its cursor was, last it had the keyboard.
  TextSelection? _at;
  bool _had = false;

  /// A field given the keyboard back picks all of its words, to be typed
  /// over: an entry goes on where it was.
  void _returned() {
    final back = _focus.hasFocus && !_had;
    _had = _focus.hasFocus;
    final at = _at;
    if (!back || !_dirty || at == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _dirty) _text.selection = at;
    });
  }

  void _typed(String value) {
    _dirty = true;
    setState(() {
      _suggestions = suggest(value, _text.selection.baseOffset);
      _chosen = 0;
    });
  }

  void _take(String name) {
    final done = complete(_text.text, _text.selection.baseOffset, name);
    _text.value = TextEditingValue(text: done.$1, selection: TextSelection.collapsed(offset: done.$2));
    _dirty = true;
    setState(() => _suggestions = []);
    _focus.requestFocus();
  }

  void _enter({bool down = true}) {
    _dirty = false;
    s.run('.uno:EnterString', {'StringName': ('string', _text.text)});
    widget.page.requestFocus();
    if (down) {
      s.engine.key(0, 0, 1024);
      s.engine.key(1, 0, 1024);
    }
  }

  EdgeInsets? get _padding => widget.dense ? const EdgeInsets.symmetric(horizontal: 12, vertical: 6) : null;

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (_suggestions.isNotEmpty) {
      if (k == LogicalKeyboardKey.arrowDown) {
        setState(() => _chosen = (_chosen + 1) % _suggestions.length);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowUp) {
        setState(() => _chosen = (_chosen - 1) % _suggestions.length);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.tab || k == LogicalKeyboardKey.enter) {
        _take(_suggestions[_chosen].$1);
        return KeyEventResult.handled;
      }
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _enter();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape) {
      s.cancelEntry();
      _dirty = false;
      _text.text = s.cellFormula;
      widget.page.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return Padding(
      padding: widget.dense ? const EdgeInsets.fromLTRB(10, 0, 10, 2) : const EdgeInsets.fromLTRB(10, 2, 10, 4),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          SizedBox(
            // Room for a range: "AA1000:XFD1048576".
            width: 150,
            child: TextField(
              controller: _address,
              focusNode: _addressFocus,
              onSubmitted: (v) {
                nameOrGo(s, v.trim());
                widget.page.requestFocus();
              },
              style: TextStyle(fontSize: 13, color: p.text),
              decoration: InputDecoration(isDense: true, hintText: 'Cell', contentPadding: _padding),
            ),
          ),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('fx', style: TextStyle(fontStyle: FontStyle.italic, color: p.dimText))),
          Expanded(
            child: Focus(
              onKeyEvent: _key,
              child: TextField(
                key: const ValueKey('formula'),
                controller: _text,
                focusNode: _focus,
                onChanged: _typed,
                style: TextStyle(fontSize: 13, color: p.text),
                decoration: InputDecoration(isDense: true, contentPadding: _padding),
              ),
            ),
          ),
        ]),
        if (_suggestions.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              margin: const EdgeInsets.only(left: 180, top: 2),
              constraints: const BoxConstraints(maxWidth: 460, maxHeight: 200),
              decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(10)),
              child: ListView(shrinkWrap: true, children: [
                for (final (i, f) in _suggestions.indexed)
                  InkWell(
                    onTap: () => _take(f.$1),
                    child: Container(
                      color: i == _chosen ? p.selected : null,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      child: Text('${f.$1}${f.$2}', style: TextStyle(fontSize: 12.5, color: p.text)),
                    ),
                  ),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// What the cell box does with [text]: a cell or a name there is is gone to,
/// a new name is given to what is selected.
Future<void> nameOrGo(DocSession s, String text) async {
  final range = CellRange.parse(s.cellAddress);
  if (range != null && goodName(text)) {
    try {
      final names = await namedRanges(s.engine);
      if (!names.keys.any((n) => n.toLowerCase() == text.toLowerCase())) {
        await defineName(s.engine, text, range);
        s.touched();
        return;
      }
    } on StepError {
      return;
    }
  }
  s.look('.uno:GoToCell', {'ToPoint': ('string', text)});
}

class SheetTabs extends StatelessWidget {
  const SheetTabs({super.key, required this.doer});

  final Doer doer;

  @override
  Widget build(BuildContext context) {
    final p = doer.palette, s = doer.session;
    return SizedBox(
      height: 34,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
        IconButton(tooltip: 'New sheet', icon: const Icon(Icons.add_rounded, size: 17), onPressed: doer.insertSheet),
        for (final (i, name) in s.parts.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
            child: GestureDetector(
              onSecondaryTapDown: (d) async {
                final choice = await showMenu<String>(
                  context: context,
                  color: p.surface,
                  position: RelativeRect.fromLTRB(d.globalPosition.dx, d.globalPosition.dy - 90, d.globalPosition.dx, 0),
                  items: const [
                    PopupMenuItem(value: 'rename', child: Text('Rename')),
                    PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                );
                if (!context.mounted) return;
                if (choice == 'rename') await doer.renameSheet(i);
                if (choice == 'delete' && context.mounted && await ask(context, p, 'Delete "$name"?', 'Its cells go with it.', ['Cancel', 'Delete']) == 'Delete') {
                  s.run('.uno:Remove', {'Index': ('unsigned short', i + 1)});
                  s.engine.send(['state']);
                }
              },
              onDoubleTap: () => doer.renameSheet(i),
              child: Material(
                color: i == s.part ? p.selected : p.hover,
                borderRadius: BorderRadius.circular(9),
                child: InkWell(
                  borderRadius: BorderRadius.circular(9),
                  onTap: () => s.setPart(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    child: Text(name, style: TextStyle(fontSize: 12.5, color: p.text)),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

class SlideList extends StatelessWidget {
  const SlideList({super.key, required this.palette, required this.session});

  final ForgePalette palette;
  final DocSession session;

  @override
  Widget build(BuildContext context) {
    final p = palette, s = session;
    final aspect = s.height > 0 ? s.width / s.height : 16 / 9;
    return SizedBox(
      width: 170,
      // Dragged, as in PowerPoint; "Arrange" moves them from the keyboard.
      child: ReorderableListView.builder(
        padding: const EdgeInsets.all(8),
        buildDefaultDragHandles: false,
        itemCount: s.parts.length,
        onReorderItem: s.moveSlide,
        itemBuilder: (context, i) {
          final picture = s.thumbnails[i];
          return ReorderableDragStartListener(
            key: ValueKey(i),
            index: i,
            child: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: InkWell(
              onTap: () => s.setPart(i),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 20,
                  child: Column(children: [
                    Text('${i + 1}', style: TextStyle(fontSize: 11.5, color: p.dimText)),
                    // As PowerPoint's star: this one has a transition.
                    if (s.transitionAt(i) != null)
                      Padding(padding: const EdgeInsets.only(top: 4), child: Icon(Icons.auto_awesome_motion_rounded, size: 13, color: p.accent, semanticLabel: 'Has a transition')),
                  ]),
                ),
                Expanded(
                  child: AspectRatio(
                    aspectRatio: aspect,
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(border: Border.all(color: i == s.part ? p.accent : Colors.transparent, width: 2)),
                      child: picture != null ? RawImage(image: picture, fit: BoxFit.fill) : const ColoredBox(color: Colors.white),
                    ),
                  ),
                ),
              ]),
            ),
          ));
        },
      ),
    );
  }
}

class StatusBar extends StatelessWidget {
  const StatusBar({super.key, required this.palette, required this.session, required this.view, required this.onLanguage});

  final VoidCallback onLanguage;

  final ForgePalette palette;
  final DocSession session;
  final ViewState view;

  @override
  Widget build(BuildContext context) {
    final p = palette, s = session;
    final style = TextStyle(fontSize: 12, color: p.dimText);
    final where = switch (s.kind) {
      DocKind.text => [s.state('.uno:StatePageNumber'), s.state('.uno:StateWordCount'), s.state('.uno:StyleApply')],
      DocKind.sheet => [s.state('.uno:StatusDocPos'), s.state('.uno:StateTableCell'), s.state('.uno:RowColSelCount')],
      _ => ['Slide ${s.part + 1} of ${s.parts.length}'],
    };
    return SizedBox(
      height: 28,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(children: [
          Expanded(
              child: s.note.isNotEmpty
                  ? Text(s.note, overflow: TextOverflow.ellipsis, style: style.copyWith(color: p.text))
                  : Text(where.where((w) => w.isNotEmpty && w != 'Average: ; Sum: 0').join('    '), overflow: TextOverflow.ellipsis, style: style)),
          if (s.language.isNotEmpty) ...[
            Tooltip(
              message: _languageTip(s.language),
              child: InkWell(
                onTap: onLanguage,
                child: Text(dictionaries().contains(s.language) ? languageName(s.language) : '${languageName(s.language)} · no dictionary installed', style: style),
              ),
            ),
            const SizedBox(width: 14),
          ],
          Text(s.modified ? 'Not saved' : (s.path == null ? '' : 'Saved'), style: style),
          const SizedBox(width: 14),
          ListenableBuilder(
            listenable: view,
            builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(tooltip: 'Zoom out', padding: EdgeInsets.zero, icon: const Icon(Icons.remove_rounded, size: 15), onPressed: () => view.setZoom(view.zoom / 1.2)),
              InkWell(onTap: () => view.setZoom(1), child: SizedBox(width: 44, child: Text('${(view.zoom * 100).round()}%', textAlign: TextAlign.center, style: style))),
              IconButton(tooltip: 'Zoom in', padding: EdgeInsets.zero, icon: const Icon(Icons.add_rounded, size: 15), onPressed: () => view.setZoom(view.zoom * 1.2)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// What the language in the status bar says when pointed at.
String _languageTip(String language) {
  final system = systemLanguage(), have = dictionaries();
  return [
    'Spelling language (click to change)',
    if (!have.contains(language)) 'No dictionary for ${languageName(language)} is installed, so its words are not checked',
    if (system != language && !have.contains(system)) 'No dictionary for ${languageName(system)} is installed',
  ].join('\n');
}

/// LibreOffice's own dialogs, drawn inside the window in a frame of ours, for
/// what Foundry has no dialog of its own for yet.
class LoWindows extends StatelessWidget {
  const LoWindows({super.key, required this.palette, required this.session});

  final ForgePalette palette;
  final DocSession session;

  @override
  Widget build(BuildContext context) {
    final open = [for (final w in session.windows.values) if (w.width > 0) w];
    if (open.isEmpty) return const SizedBox.shrink();
    return Stack(children: [
      const ModalBarrier(color: Color(0x55000000), dismissible: false),
      // LibreOffice sizes its own dialogs: one taller than the window is
      // shown smaller, so its buttons stay within reach.
      for (final w in open)
        Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: FittedBox(fit: BoxFit.scaleDown, child: _LoDialog(key: ValueKey(w.id), palette: palette, session: session, window: w)),
          ),
        ),
    ]);
  }
}

class _LoDialog extends StatefulWidget {
  const _LoDialog({super.key, required this.palette, required this.session, required this.window});

  final ForgePalette palette;
  final DocSession session;
  final LoWindow window;

  @override
  State<_LoDialog> createState() => _LoDialogState();
}

class _LoDialogState extends State<_LoDialog> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // The page holds the keyboard already, so autofocus would not take it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette, s = widget.session, w = widget.window;
    void mouse(int type, Offset at, int buttons) =>
        s.engine.send(['wmouse', w.id, type, at.dx.round(), at.dy.round(), 1, buttons, 0]);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: max(200, w.width.toDouble()),
          child: Row(children: [
            Expanded(child: Text(w.title, style: TextStyle(fontWeight: FontWeight.w700, color: p.text))),
            IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded, size: 16),
                onPressed: () {
                  s.engine.send(['wclose', w.id]);
                  s.windows.remove(w.id);
                  (context as Element).markNeedsBuild();
                }),
          ]),
        ),
        Focus(
          focusNode: _focus,
          onKeyEvent: (node, e) {
            final k = HardwareKeyboard.instance;
            final key = loKey(e, shift: k.isShiftPressed, ctrl: k.isControlPressed, alt: k.isAltPressed);
            if (key == null) return KeyEventResult.ignored;
            s.engine.send(['wkey', w.id, e is KeyUpEvent ? 1 : 0, key.$1, key.$2]);
            return KeyEventResult.handled;
          },
          child: Listener(
            onPointerDown: (e) {
              _focus.requestFocus();
              mouse(0, e.localPosition, 1);
            },
            onPointerMove: (e) => mouse(2, e.localPosition, 1),
            onPointerUp: (e) {
              mouse(1, e.localPosition, 1);
              widget.session.askIfChanged();
            },
            child: SizedBox(
              width: w.width.toDouble(),
              height: w.height.toDouble(),
              child: s.windowPictures[w.id] != null ? RawImage(image: s.windowPictures[w.id], fit: BoxFit.none) : const Center(child: CircularProgressIndicator()),
            ),
          ),
        ),
      ]),
    );
  }
}
