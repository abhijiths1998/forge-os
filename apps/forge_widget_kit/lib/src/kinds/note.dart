// A small note, saved as it is typed.

import 'package:flutter/material.dart';

import '../content.dart';
import '../kit.dart';
import '../parts.dart';

final noteKind = WidgetKind(
  id: 'note',
  name: 'Quick note',
  description: 'A note on the desktop, saved as you type',
  icon: Icons.sticky_note_2_outlined,
  group: 'Productivity',
  small: const Size(230, 170),
  size: const Size(320, 240),
  large: const Size(420, 380),
  min: const Size(200, 120),
  options: const [
    WidgetOption.text('name', 'Note name', '', help: 'Widgets with the same name show the same note. Empty: your main note.'),
  ],
  build: (context, spec, place) => _Note(note: Note.of(spec.opt('name', '')), name: spec.opt('name', ''), place: place),
);

class _Note extends StatefulWidget {
  const _Note({required this.note, required this.name, required this.place});
  final Note note;
  final String name;
  final WidgetPlace place;

  @override
  State<_Note> createState() => _NoteState();
}

class _NoteState extends State<_Note> {
  late final _text = TextEditingController(text: widget.note.text);

  @override
  void initState() {
    super.initState();
    widget.note.addListener(_sync);
  }

  @override
  void didUpdateWidget(_Note old) {
    super.didUpdateWidget(old);
    if (old.note == widget.note) return;
    old.note
      ..removeListener(_sync)
      ..flush();
    widget.note.addListener(_sync);
    _sync();
  }

  /// The other widget showing this note, or the file, changed it.
  void _sync() {
    if (_text.text != widget.note.text) _text.text = widget.note.text;
    setState(() {});
  }

  @override
  void dispose() {
    widget.note
      ..removeListener(_sync)
      ..flush();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.name.trim();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      StillHeader(icon: Icons.sticky_note_2_outlined, title: name.isEmpty ? 'Note' : name),
      const SizedBox(height: 8),
      Expanded(
        child: WidgetField(
          controller: _text,
          place: widget.place,
          multiline: true,
          label: name.isEmpty ? 'Note' : 'Note: $name',
          hint: 'Write something down. It is saved as you type.',
          onChanged: widget.note.edit,
          onBlur: widget.note.flush,
        ),
      ),
    ]);
  }
}
