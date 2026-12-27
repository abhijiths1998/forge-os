// One row of the clipboard list.
import 'dart:typed_data';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:forge_ui/forge_ui.dart';

import 'history.dart';
import 'overlay.dart';

class ClipRow extends StatelessWidget {
  const ClipRow({
    super.key,
    required this.palette,
    required this.item,
    required this.selected,
    required this.pinned,
    required this.content,
    required this.onPick,
    required this.onPin,
    required this.onDelete,
  });

  final ForgePalette palette;
  final Item item;
  final bool selected;
  final bool pinned;

  /// The image's bytes, for its thumbnail.
  final Future<Uint8List?>? content;
  final VoidCallback onPick;
  final VoidCallback onPin;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(palette);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? palette.selected : palette.card,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          hoverColor: palette.hover,
          onTap: onPick,
          child: Padding(
            padding: const EdgeInsets.only(left: 10, right: 4),
            child: Row(children: [
              ..._preview(s),
              _button(s, pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined, pinned ? 'Unpin (Ctrl+P)' : 'Pin (Ctrl+P)',
                  onPin, pinned ? palette.accent : s.dim),
              // Only the selected row, so the list stays calm.
              if (selected) _button(s, Icons.close_rounded, 'Remove (Delete)', onDelete, s.dim),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _button(StillWater s, IconData icon, String tooltip, VoidCallback onTap, Color color) => IconButton(
        onPressed: onTap,
        tooltip: tooltip,
        icon: Icon(icon, size: 17, color: color),
        visualDensity: VisualDensity.compact,
      );

  List<Widget> _preview(StillWater s) {
    switch (item.kind) {
      case ClipKind.image:
        final e = item.entry;
        return [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 76,
              height: 48,
              child: FutureBuilder<Uint8List?>(
                future: content,
                builder: (context, snap) => snap.data == null
                    ? Icon(Icons.image_outlined, color: s.dim)
                    : Image.memory(snap.data!,
                        fit: BoxFit.cover,
                        cacheHeight: 96,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: s.dim)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Image', style: s.body),
              Text(e != null ? '${e.dimensions} · ${e.format.toUpperCase()} · ${e.size}' : 'Pinned',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: s.small),
            ]),
          ),
        ];
      case ClipKind.binary:
        return [
          Icon(Icons.data_object_rounded, size: 20, color: s.dim),
          const SizedBox(width: 10),
          Expanded(child: Text('Data that can’t be shown', style: s.small)),
        ];
      case ClipKind.text:
        final look = lookOf(item.preview);
        final text = item.preview.length > 300 ? item.preview.substring(0, 300) : item.preview;
        return [
          if (look == TextLook.link) ...[Icon(Icons.link_rounded, size: 20, color: s.dim), const SizedBox(width: 10)],
          if (look == TextLook.code) ...[Icon(Icons.code_rounded, size: 20, color: s.dim), const SizedBox(width: 10)],
          if (look == TextLook.colour) ...[
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(color: Color(colourOf(item.preview)!), borderRadius: BorderRadius.circular(8)),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(
              text.trim().isEmpty ? '(only spaces)' : text.trim(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: look == TextLook.code
                  ? s.body.copyWith(fontFamily: 'monospace', fontSize: 12.5)
                  : look == TextLook.link
                      ? s.body.copyWith(color: palette.dark ? palette.colours.link : const Color(0xFF3F4FC0))
                      : s.body,
            ),
          ),
        ];
    }
  }
}
