// The slide master: the fonts, colours, background, logo and the title's and
// text's places of every slide, shown as they will be while they are chosen.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/deck_session.dart';
import '../doc/session.dart';
import '../doc/themes.dart';
import 'dialogs.dart';
import 'file_picker.dart';

/// Where a logo can go: left, top and width as parts of the page; below 0 is
/// from the right or the bottom.
const _corners = {
  'Top left': [0.03, 0.03, 0.12],
  'Top right': [-0.03, 0.03, 0.12],
  'Bottom left': [0.03, -0.03, 0.12],
  'Bottom right': [-0.03, -0.03, 0.12],
};

Future<void> editSlideMaster(BuildContext context, ForgePalette p, DocSession s) async {
  if (s.deck == null) {
    await ask(context, p, 'Slide master', 'The slide master is edited in PowerPoint files (.pptx).', ['Close']);
    return;
  }
  final looks = await s.masterLooks();
  if (!context.mounted || looks.isEmpty) return;
  final was = looks.first;
  // The page in hundredths of a millimetre.
  final page = Size(s.width * 2540 / 1440, s.height * 2540 / 1440);
  var background = was.background, fill = was.fill, title = was.title, body = was.body;
  var headingFont = was.headingFont, bodyFont = was.bodyFont;
  var titleBox = was.titleBox, bodyBox = was.bodyBox;
  String? logo;
  var corner = 'Top right';

  // A colour not chosen is LibreOffice's "automatic": dark on light.
  Color colour(int c) => c < 0 ? Color(0xff000000 | (fill == 1 && ThemeData.estimateBrightnessForColor(Color(0xff000000 | background)) == Brightness.dark ? 0xffffff : 0)) : Color(0xff000000 | c);

  final go = await showForge<bool>(context, p,
      title: 'Slide master',
      width: 760,
      body: StatefulBuilder(builder: (context, set) {
        Widget choose(String label, Future<void> Function() then, {int? swatch}) => Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                PillButton(
                    palette: p,
                    label: label,
                    onTap: () async {
                      await then();
                      if (context.mounted) set(() {});
                    }),
                if (swatch != null) ...[const SizedBox(width: 8), Container(width: 18, height: 18, decoration: BoxDecoration(color: colour(swatch), shape: BoxShape.circle, border: Border.all(color: p.dimText)))],
              ]),
            );
        Future<void> font(bool heading) async {
          final f = await pickOne(context, p, heading ? 'Title font' : 'Text font', await s.fonts(), current: heading ? headingFont : bodyFont);
          if (f != null) heading ? headingFont = f : bodyFont = f;
        }

        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              AspectRatio(
                aspectRatio: page.width / page.height,
                child: LayoutBuilder(builder: (context, box) {
                  final scale = box.maxWidth / page.width;
                  return Container(
                    color: fill == 1 ? Color(0xff000000 | background) : const Color(0xffffffff),
                    child: Stack(children: [
                      if (titleBox != null)
                        _Place(p, 'Title of the slide', headingFont, colour(title), 40, titleBox!, scale, page, (b) => set(() => titleBox = b)),
                      if (bodyBox != null)
                        _Place(p, 'The text of the slide\nA second line', bodyFont, colour(body), 26, bodyBox!, scale, page, (b) => set(() => bodyBox = b)),
                      if (logo != null)
                        Positioned(
                          left: _corners[corner]![0] < 0 ? null : _corners[corner]![0] * box.maxWidth,
                          right: _corners[corner]![0] < 0 ? -_corners[corner]![0] * box.maxWidth : null,
                          top: _corners[corner]![1] < 0 ? null : _corners[corner]![1] * box.maxHeight,
                          bottom: _corners[corner]![1] < 0 ? -_corners[corner]![1] * box.maxHeight : null,
                          width: _corners[corner]![2] * box.maxWidth,
                          child: Image.file(File(logo!), errorBuilder: (_, _, _) => Icon(Icons.image_outlined, color: p.accent)),
                        ),
                    ]),
                  );
                }),
              ),
              const SizedBox(height: 8),
              Text('Drag a box to move it, its corner to size it. With the keyboard: Tab to a box, arrows move, Shift+arrows size.', style: TextStyle(fontSize: 12, color: p.dimText)),
            ]),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 200,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              choose('Title font', () => font(true)),
              choose('Title colour', () async => title = await pickColour(context, p, 'Title colour') ?? title, swatch: title),
              choose('Text font', () => font(false)),
              choose('Text colour', () async => body = await pickColour(context, p, 'Text colour') ?? body, swatch: body),
              choose('Background', () async {
                final c = await pickColour(context, p, 'Background');
                if (c != null) (fill, background) = c < 0 ? (0, 0xffffff) : (1, c);
              }, swatch: fill == 1 ? background : 0xffffff),
              choose('Logo picture', () async => logo = await pickFile(context, p, title: 'Logo picture', extensions: ['png', 'jpg', 'jpeg', 'gif', 'svg', 'webp']) ?? logo),
              if (logo != null) choose('Logo: $corner', () async => corner = await pickOne(context, p, 'Where', _corners.keys.toList(), current: corner) ?? corner),
              const SizedBox(height: 6),
              Text('For every slide. Words given their own font or colour, and slides their own background, keep them.', style: TextStyle(fontSize: 12, color: p.dimText)),
            ]),
          ),
        ]);
      }),
      actions: (c) => [
            PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(c)),
            PillButton(palette: p, label: 'Apply', filled: true, onTap: () => Navigator.pop(c, true)),
          ]);
  if (go != true || s.closed) return;
  // The logo first: undo then takes back the look, and next the logo.
  if (logo != null) await s.addLogo(logo!, _corners[corner]!);
  await s.changeMaster(MasterLook(fill, background, title, body, headingFont, bodyFont,
      // Only a place that was moved is moved.
      titleBox: titleBox, bodyBox: bodyBox));
}

/// The title's or the text's box in the preview.
class _Place extends StatelessWidget {
  const _Place(this.palette, this.words, this.font, this.colour, this.points, this.box, this.scale, this.page, this.onMoved);

  final ForgePalette palette;
  final String words, font;
  final Color colour;
  final double points, scale;
  final List<int> box;
  final Size page;
  final ValueChanged<List<int>> onMoved;

  /// Moved by [dx],[dy] and sized by [dw],[dh], in hundredths of a
  /// millimetre, staying on the page.
  void _by(double dx, double dy, double dw, double dh) {
    final w = (box[2] + dw).clamp(2000, page.width).round(), h = (box[3] + dh).clamp(800, page.height).round();
    onMoved([(box[0] + dx).clamp(0, page.width - w).round(), (box[1] + dy).clamp(0, page.height - h).round(), w, h]);
  }

  @override
  Widget build(BuildContext context) => Positioned(
        left: box[0] * scale,
        top: box[1] * scale,
        width: box[2] * scale,
        height: box[3] * scale,
        child: Focus(
          onKeyEvent: (_, e) {
            if (e is KeyUpEvent) return KeyEventResult.ignored;
            final d = switch (e.logicalKey) {
              LogicalKeyboardKey.arrowLeft => const Offset(-500, 0),
              LogicalKeyboardKey.arrowRight => const Offset(500, 0),
              LogicalKeyboardKey.arrowUp => const Offset(0, -500),
              LogicalKeyboardKey.arrowDown => const Offset(0, 500),
              _ => null,
            };
            if (d == null) return KeyEventResult.ignored;
            HardwareKeyboard.instance.isShiftPressed ? _by(0, 0, d.dx, d.dy) : _by(d.dx, d.dy, 0, 0);
            return KeyEventResult.handled;
          },
          child: Builder(
            builder: (context) => Stack(children: [
              Positioned.fill(
                child: GestureDetector(
                  onTap: Focus.of(context).requestFocus,
                  onPanUpdate: (d) => _by(d.delta.dx / scale, d.delta.dy / scale, 0, 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    // As LibreOffice and PowerPoint set them: the title in the
                    // middle of its place, the text from the top.
                    alignment: points > 30 ? Alignment.center : Alignment.topLeft,
                    decoration: BoxDecoration(border: Border.all(color: palette.accent, width: Focus.of(context).hasFocus ? 2.5 : 1)),
                    child: ClipRect(child: Text(words, style: TextStyle(fontFamily: font, color: colour, fontSize: points * 35.28 * scale))),
                  ),
                ),
              ),
              Positioned(
                right: 0,
                bottom: 0,
                child: GestureDetector(
                  onPanUpdate: (d) => _by(0, 0, d.delta.dx / scale, d.delta.dy / scale),
                  child: Container(width: 12, height: 12, color: palette.accent),
                ),
              ),
            ]),
          ),
        ),
      );
}
