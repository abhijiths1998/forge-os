// The speaker's notes, under the slide: what is written here goes with the
// slide into the file, and the presenter view shows it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/files.dart';
import '../doc/session.dart';
import '../engine/engine.dart';

File get _kept => File('$configDir/notes.json');

/// Whether the notes are out and how tall, as they were left.
final notesShown = ValueNotifier(_read()['shown'] != false);
var _height = (_read()['height'] as num?)?.toDouble() ?? 90;

Map<String, dynamic> _read() {
  try {
    return jsonDecode(_kept.readAsStringSync()) as Map<String, dynamic>;
  } catch (_) {
    return const {};
  }
}

void _keep() {
  try {
    _kept.parent.createSync(recursive: true);
    _kept.writeAsStringSync(jsonEncode({'shown': notesShown.value, 'height': _height}));
  } catch (_) {
    // Then it is as before next time.
  }
}

void toggleNotes() {
  notesShown.value = !notesShown.value;
  _keep();
}

class NotesPane extends StatefulWidget {
  const NotesPane({super.key, required this.palette, required this.session, required this.focus, required this.page});

  final ForgePalette palette;
  final DocSession session;

  /// The notes' own, and the slide's, where Esc goes back to.
  final FocusNode focus, page;

  @override
  State<NotesPane> createState() => _NotesPaneState();
}

class _NotesPaneState extends State<NotesPane> {
  final _text = TextEditingController();

  /// The slide whose notes are in the field, and what it holds there.
  String? _name;
  int _at = 0, _epoch = 0;
  String _saved = '';
  Timer? _pause;
  Future<void> _work = Future.value();

  DocSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_changed);
    s.flushNotes = _commit;
    _changed();
  }

  @override
  void dispose() {
    _commit();
    s.removeListener(_changed);
    if (s.flushNotes == _commit) s.flushNotes = null;
    _pause?.cancel();
    _text.dispose();
    super.dispose();
  }

  /// Another slide, or an undo: what was being written goes to its own slide
  /// and the field is read again.
  void _changed() {
    if (s.closed || s.crashed || s.part >= s.parts.length) return;
    final name = s.parts[s.part];
    if (name == _name && s.part == _at && s.notesEpoch == _epoch) return;
    // Undone: the field's words are the ones taken back.
    if (s.notesEpoch == _epoch) {
      _commit();
    } else {
      _pause?.cancel();
      _saved = _text.text;
    }
    _name = name;
    _at = s.part;
    _epoch = s.notesEpoch;
    final at = s.part;
    _work = _work.then((_) async {
      try {
        final words = (await s.step('notes.get', [at], false)).single;
        if (!mounted || at != _at || _text.text != _saved) return;
        _saved = words;
        _text.text = words;
      } on StepError {
        // A slide with no place for them: the field stays empty.
      }
    });
  }

  Future<void> _commit() {
    _pause?.cancel();
    final words = _text.text;
    if (words == _saved || s.closed || s.crashed) return _work;
    _saved = words;
    // By its name, as the slide may have been moved meanwhile.
    final name = _name, was = _at;
    return _work = _work.then((_) async {
      final now = s.parts.indexOf(name ?? '');
      try {
        await s.step('notes.set', [now < 0 ? was : now, words]);
      } on StepError {
        // Kept in the field.
      }
    });
  }

  void _typed(String _) {
    s.touched();
    _pause?.cancel();
    _pause = Timer(const Duration(milliseconds: 800), _commit);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return ValueListenableBuilder(
      valueListenable: notesShown,
      builder: (context, shown, _) {
        if (!shown) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          MouseRegion(
            cursor: SystemMouseCursors.resizeUpDown,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: (d) => setState(() => _height = (_height - d.delta.dy).clamp(44, 400)),
              onVerticalDragEnd: (_) => _keep(),
              child: SizedBox(
                  height: 10,
                  child: Center(child: Container(width: 36, height: 3, decoration: BoxDecoration(color: p.dimText.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(2))))),
            ),
          ),
          SizedBox(
            height: _height,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): () {
                    _commit();
                    widget.page.requestFocus();
                  },
                },
                child: TextField(
                  controller: _text,
                  focusNode: widget.focus,
                  expands: true,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  onChanged: _typed,
                  onTapOutside: (_) => _commit(),
                  style: TextStyle(fontSize: 13.5, height: 1.4, color: p.text),
                  decoration: const InputDecoration(hintText: 'Click to add speaker notes', isDense: true),
                ),
              ),
            ),
          ),
        ]);
      },
    );
  }
}
