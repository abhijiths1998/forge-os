// The note editor: Markdown text with a small toolbar, list continuation,
// autosave, and a rendered preview.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:forge_ui/forge_ui.dart';

import 'store.dart';

class NoteEditor extends StatefulWidget {
  const NoteEditor(
      {super.key, required this.note, required this.palette, required this.onSaved, this.onSaveFailed, this.toolbarTrailing});
  final Note note;
  final ForgePalette palette;
  final VoidCallback onSaved;
  final void Function(String)? onSaveFailed;
  final List<Widget>? toolbarTrailing;

  @override
  State<NoteEditor> createState() => NoteEditorState();
}

class NoteEditorState extends State<NoteEditor> {
  late final TextEditingController _text;
  final _focus = FocusNode();
  final _scroll = ScrollController();
  Timer? _debounce;
  bool _preview = false;
  bool _dirty = false;
  DateTime? _diskTime;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController();
    _load(widget.note);
    _text.addListener(_changed);
  }

  /// Show [note]'s text. The previous note's edits must already be saved.
  void _load(Note note) {
    final s = note.file.existsSync() ? note.file.readAsStringSync() : '';
    _diskTime = note.file.existsSync() ? note.file.lastModifiedSync() : null;
    _last = s;
    _dirty = false;
    _text.value = TextEditingValue(text: s, selection: const TextSelection.collapsed(offset: 0));
    // A brand-new note: put the cursor on the title.
    if (s.trim() == '# Untitled') {
      _text.selection = const TextSelection(baseOffset: 2, extentOffset: 10);
      WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
    }
  }

  @override
  void didUpdateWidget(covariant NoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The same editor is reused for another note: save to the old one, then switch.
    if (oldWidget.note.dir != widget.note.dir) {
      _save(oldWidget.note.file);
      _load(widget.note);
    }
  }

  @override
  void dispose() {
    flush();
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _last = '';
  void _changed() {
    if (_text.text == _last) return;
    _last = _text.text;
    _dirty = true;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), flush);
  }

  /// Save now if there are unsaved edits.
  void flush() => _save(widget.note.file);

  void _save(File file) {
    _debounce?.cancel();
    if (!_dirty) return;
    try {
      file.writeAsStringSync(_text.text);
      _diskTime = file.lastModifiedSync();
      _dirty = false;
      _failed = false;
      widget.onSaved();
    } catch (e) {
      // Keep the edits marked unsaved and try again shortly.
      if (!_failed) widget.onSaveFailed?.call('Could not save the note: $e');
      _failed = true;
      if (mounted) _debounce = Timer(const Duration(seconds: 3), flush);
    }
  }

  bool _failed = false;

  /// Pick up an edit made outside (another editor), if we have none pending.
  void reloadIfChangedOnDisk() {
    if (_dirty || !widget.note.file.existsSync()) return;
    final m = widget.note.file.lastModifiedSync();
    if (_diskTime != null && m.isAfter(_diskTime!)) {
      _diskTime = m;
      final sel = _text.selection;
      _text.text = widget.note.file.readAsStringSync();
      _last = _text.text;
      if (sel.end <= _text.text.length) _text.selection = sel;
    }
  }

  /// Change the whole text (AI notes from a recording) and save. True if saved.
  bool edit(String Function(String) change) {
    final sel = _text.selection;
    _text.text = change(_text.text);
    if (sel.isValid && sel.end <= _text.text.length) _text.selection = sel;
    flush();
    return !_dirty;
  }

  // ---------- formatting ----------

  void _wrap(String left, [String? right]) {
    right ??= left;
    final v = _text.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    final inner = sel.textInside(v.text);
    final t = v.text.replaceRange(sel.start, sel.end, '$left$inner$right');
    _text.value = TextEditingValue(
      text: t,
      selection: inner.isEmpty
          ? TextSelection.collapsed(offset: sel.start + left.length)
          : TextSelection(baseOffset: sel.start + left.length, extentOffset: sel.start + left.length + inner.length),
    );
    _focus.requestFocus();
  }

  /// Toggle a prefix on every selected line ("- ", "## ", "> ").
  void _prefix(String pre) {
    final v = _text.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    final start = v.text.lastIndexOf('\n', sel.start == 0 ? 0 : sel.start - 1) + 1;
    var end = v.text.indexOf('\n', sel.end);
    if (end < 0) end = v.text.length;
    final lines = v.text.substring(start, end).split('\n');
    final all = lines.every((l) => l.startsWith(pre));
    final strip = RegExp(r'^(#{1,6} |[-*] \[[ xX]\] |[-*+] |\d+\. |> )');
    var n = 0;
    final out = lines.map((l) {
      if (all) return l.substring(pre.length);
      final base = l.replaceFirst(strip, '');
      return pre == '1. ' ? '${++n}. $base' : '$pre$base';
    }).join('\n');
    _text.value = TextEditingValue(
      text: v.text.replaceRange(start, end, out),
      selection: TextSelection.collapsed(offset: start + out.length),
    );
    _focus.requestFocus();
  }

  void _insert(String s) {
    final v = _text.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    _text.value = TextEditingValue(
      text: v.text.replaceRange(sel.start, sel.end, s),
      selection: TextSelection.collapsed(offset: sel.start + s.length),
    );
    _focus.requestFocus();
  }

  void _timestamp() {
    final n = DateTime.now();
    final h = n.hour % 12 == 0 ? 12 : n.hour % 12;
    _insert('**$h:${n.minute.toString().padLeft(2, '0')} ${n.hour < 12 ? 'AM' : 'PM'}** ');
  }

  void togglePreview() {
    flush();
    setState(() => _preview = !_preview);
    if (!_preview) _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    Widget tool(IconData icon, String tip, VoidCallback onTap) => IconButton(
          tooltip: tip,
          onPressed: _preview ? null : onTap,
          icon: Icon(icon, size: 19),
          color: p.dimText,
          disabledColor: p.dimText.withValues(alpha: 0.3),
          visualDensity: VisualDensity.compact,
        );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () => _wrap('**'),
        const SingleActivator(LogicalKeyboardKey.keyI, control: true): () => _wrap('_'),
        const SingleActivator(LogicalKeyboardKey.keyE, control: true): togglePreview,
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): flush,
        const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): _timestamp,
      },
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
          child: Row(children: [
            Segmented<bool>(
              palette: p,
              options: const {false: 'Write', true: 'Read'},
              value: _preview,
              onChanged: (v) {
                if (v != _preview) togglePreview();
              },
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  tool(Icons.title_rounded, 'Heading', () => _prefix('## ')),
                  tool(Icons.format_bold_rounded, 'Bold (Ctrl+B)', () => _wrap('**')),
                  tool(Icons.format_italic_rounded, 'Italic (Ctrl+I)', () => _wrap('_')),
                  tool(Icons.format_list_bulleted_rounded, 'Bullet list', () => _prefix('- ')),
                  tool(Icons.format_list_numbered_rounded, 'Numbered list', () => _prefix('1. ')),
                  tool(Icons.check_box_outlined, 'Checklist', () => _prefix('- [ ] ')),
                  tool(Icons.format_quote_rounded, 'Quote', () => _prefix('> ')),
                  tool(Icons.code_rounded, 'Code', () => _wrap('`')),
                  tool(Icons.horizontal_rule_rounded, 'Divider', () => _insert('\n---\n')),
                  tool(Icons.schedule_rounded, 'Insert the time (Ctrl+Shift+T)', _timestamp),
                ]),
              ),
            ),
            ...?widget.toolbarTrailing,
          ]),
        ),
        Divider(height: 1, color: p.rim),
        Expanded(child: _preview ? _previewView(p) : _editView(p)),
      ]),
    );
  }

  Widget _editView(ForgePalette p) => Scrollbar(
        controller: _scroll,
        child: TextField(
          controller: _text,
          focusNode: _focus,
          scrollController: _scroll,
          maxLines: null,
          expands: true,
          keyboardType: TextInputType.multiline,
          textAlignVertical: TextAlignVertical.top,
          inputFormatters: [ListContinuation()],
          style: TextStyle(color: p.text, fontSize: 15.5, height: 1.6),
          cursorColor: p.accent,
          decoration: InputDecoration(
            border: InputBorder.none,
            contentPadding: const EdgeInsets.fromLTRB(36, 22, 36, 80),
            hintText: 'Start writing…',
            hintStyle: TextStyle(color: p.dimText),
          ),
        ),
      );

  Widget _previewView(ForgePalette p) {
    final t = Theme.of(context).textTheme;
    final body = TextStyle(color: p.text, fontSize: 15.5, height: 1.6);
    return Markdown(
      data: _text.text,
      selectable: true,
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(36, 22, 36, 80),
      onTapLink: (text, href, title) {
        if (href != null) openPath(href);
      },
      styleSheet: MarkdownStyleSheet(
        p: body,
        listBullet: body,
        tableBody: body,
        h1: t.headlineMedium?.copyWith(color: p.text, fontWeight: FontWeight.w700),
        h2: t.titleLarge?.copyWith(color: p.accent, fontWeight: FontWeight.w600),
        h3: t.titleMedium?.copyWith(color: p.text, fontWeight: FontWeight.w700),
        h4: t.titleSmall?.copyWith(color: p.text, fontWeight: FontWeight.w700),
        strong: const TextStyle(fontWeight: FontWeight.w700),
        a: TextStyle(color: p.accent, decoration: TextDecoration.underline),
        code: TextStyle(fontFamily: 'monospace', color: p.text, backgroundColor: p.card),
        codeblockDecoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(8)),
        blockquoteDecoration: BoxDecoration(
          border: Border(left: BorderSide(color: p.accent, width: 3)),
        ),
        blockquotePadding: const EdgeInsets.only(left: 14),
        horizontalRuleDecoration: BoxDecoration(border: Border(top: BorderSide(color: p.rim))),
        blockSpacing: 12,
        h2Padding: const EdgeInsets.only(top: 12),
      ),
    );
  }
}

/// Enter on a list line starts the next item; Enter on an empty item ends the list.
class ListContinuation extends TextInputFormatter {
  static final _item = RegExp(r'^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d+)\. |> )');

  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue now) {
    final s = now.selection;
    if (!s.isCollapsed || now.text.length != old.text.length + 1 || s.start == 0) return now;
    if (now.text[s.start - 1] != '\n') return now;
    final lineStart = s.start < 2 ? 0 : now.text.lastIndexOf('\n', s.start - 2) + 1;
    final line = now.text.substring(lineStart, s.start - 1);
    final m = _item.firstMatch(line);
    if (m == null) return now;
    // Enter in the middle of an item ("- |text"): an ordinary new line.
    var restEnd = now.text.indexOf('\n', s.start);
    if (restEnd < 0) restEnd = now.text.length;
    final rest = now.text.substring(s.start, restEnd);
    if (line.trim() == m.group(0)!.trim() && rest.trim().isNotEmpty) return now;
    if (line.trim() == m.group(0)!.trim()) {
      // Empty item: drop the marker and the new line.
      final t = now.text.replaceRange(lineStart, s.start, '');
      return TextEditingValue(text: t, selection: TextSelection.collapsed(offset: lineStart));
    }
    var marker = m.group(2)!;
    final number = int.tryParse(m.group(3) ?? '');
    if (number != null) marker = '${number + 1}. ';
    if (marker.contains('[')) marker = '${marker.substring(0, 1)} [ ] ';
    final ins = '${m.group(1)}$marker';
    return TextEditingValue(
      text: now.text.replaceRange(s.start, s.start, ins),
      selection: TextSelection.collapsed(offset: s.start + ins.length),
    );
  }
}
