// A cell's entry rule turned a value down: its own title and words, in our
// look. The engine has already refused (stop) or kept (information) the value;
// after a warning the person says which.
import 'package:flutter/widgets.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/session.dart';
import 'dialogs.dart';

Future<void> entryBox(BuildContext context, ForgePalette p, DocSession s, Map<String, Object?> box) async {
  if (box['style'] == 'lost') {
    await ask(context, p, 'Look at that cell', 'LibreOffice did not take your answer. Check what the cell holds now.', ['Close']);
    return;
  }
  final warning = box['style'] == 'warning';
  String or(Object? given, String ours) => '${given ?? ''}'.isEmpty ? ours : '$given';
  final title = or(box['title'], box['style'] == 'information' ? 'Note' : 'That value is not allowed here');
  final text = or(box['text'], 'This cell only takes certain values.');
  final answer = await ask(context, p, title, warning ? '$text\n\nKeep what you typed?' : text, warning ? ['Change it back', 'Keep it'] : ['Close']);
  if (warning) s.answerBox(box['window']! as int, answer == 'Keep it');
}
