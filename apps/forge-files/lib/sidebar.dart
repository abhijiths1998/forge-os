// The sidebar: places, bookmarks, drives and the trash. Everything in it is
// a drop target, so files can be dragged straight onto a place.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'controller.dart';
import 'fs.dart';
import 'icons.dart';

class Sidebar extends StatelessWidget {
  const Sidebar({super.key, required this.c, required this.palette, required this.places, required this.onBookmarksChanged});

  final FilesController c;
  final ForgePalette palette;
  final List<Place> places;
  final VoidCallback onBookmarksChanged;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final marks = bookmarks();
    return Container(
      width: 212,
      color: p.sidebar,
      child: Column(children: [
        SidebarHead(palette: p),
        Expanded(
          child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 14),
        children: [
          for (final pl in places)
            _Item(
              palette: p,
              icon: placeIcon(pl.icon),
              label: pl.name,
              selected: c.path == pl.path,
              dropTo: pl.path,
              c: c,
              onTap: () => c.go(pl.path),
            ),
          if (marks.isNotEmpty) ...[
            _Header('Bookmarks', palette: p),
            for (final b in marks)
              _Item(
                palette: p,
                icon: Icons.bookmark_outline,
                label: b.name,
                selected: c.path == b.path,
                dropTo: b.path,
                c: c,
                onTap: () => c.go(b.path),
                onSecondary: (pos) async {
                  final r = await showMenu<String>(
                    context: context,
                    color: p.surface,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
                    items: [
                      PopupMenuItem(value: 'remove', height: 36, child: Text('Remove bookmark', style: TextStyle(color: p.text, fontSize: 13))),
                    ],
                  );
                  if (r == 'remove') {
                    removeBookmark(b.path);
                    onBookmarksChanged();
                  }
                },
              ),
          ],
          _Header('Drives', palette: p),
          _Item(
            palette: p,
            icon: Icons.dns_outlined,
            label: 'This computer',
            selected: c.path == '/',
            c: c,
            onTap: () => c.go('/'),
          ),
          for (final d in c.drives)
            _Item(
              palette: p,
              icon: d.removable ? Icons.usb : Icons.storage_outlined,
              label: d.label,
              dim: !d.mounted,
              selected: d.mounted && c.path == d.mountpoint,
              dropTo: d.mountpoint,
              c: c,
              onTap: () => c.openDrive(d),
              trailing: d.mounted
                  ? Tooltip(
                      message: d.removable ? 'Eject' : 'Unmount',
                      child: InkResponse(
                        onTap: () => c.ejectDrive(d),
                        radius: 14,
                        child: Icon(Icons.eject_rounded, size: 16, color: p.dimText),
                      ),
                    )
                  : null,
            ),
          const SizedBox(height: 10),
          _Item(
            palette: p,
            icon: Icons.delete_outline,
            label: 'Trash',
            selected: c.inTrash,
            dropTo: trashFolder,
            c: c,
            onTap: () => c.go(trashFolder),
          ),
        ],
      ),
        ),
      ]),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text, {required this.palette});
  final String text;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 16, 0, 6),
        child: Text(text, style: TextStyle(color: palette.dimText, fontSize: 12.5, fontWeight: FontWeight.w600)),
      );
}

class _Item extends StatelessWidget {
  const _Item({
    required this.palette,
    required this.icon,
    required this.label,
    required this.selected,
    required this.c,
    required this.onTap,
    this.dropTo,
    this.trailing,
    this.dim = false,
    this.onSecondary,
  });

  final ForgePalette palette;
  final IconData icon;
  final String label;
  final bool selected;
  final FilesController c;
  final VoidCallback onTap;
  final String? dropTo;
  final Widget? trailing;
  final bool dim;
  final void Function(Offset)? onSecondary;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final ink = selected ? p.text : p.dimText.withValues(alpha: dim ? 0.45 : p.dimText.a);
    Widget row(bool hovering) => Material(
          color: hovering
              ? p.accent.withValues(alpha: 0.3)
              : selected
                  ? p.selected
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
          child: InkWell(
            onTap: onTap,
            onSecondaryTapDown: onSecondary == null ? null : (d) => onSecondary!(d.globalPosition),
            borderRadius: BorderRadius.circular(11),
            hoverColor: p.hover,
            child: SizedBox(
              height: 37,
              child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                Icon(icon, size: 17, color: ink),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: ink, fontSize: 14, fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                ),
                ?trailing,
              ]),
              ),
            ),
          ),
        );
    final to = dropTo;
    if (to == null) return Padding(padding: const EdgeInsets.only(bottom: 3), child: row(false));
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: DragTarget<List<String>>(
        onWillAcceptWithDetails: (d) => !d.data.contains(to),
        onAcceptWithDetails: (d) => c.drop(d.data, to, copy: HardwareKeyboard.instance.isControlPressed),
        builder: (context, candidates, _) => row(candidates.isNotEmpty),
      ),
    );
  }
}
