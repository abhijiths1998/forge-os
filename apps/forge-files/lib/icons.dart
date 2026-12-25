// File icons: Forge's own, a glyph on a tinted tile, coloured by kind, so
// every theme and accent gets matching icons. Folders take the accent.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'fs.dart';

enum Kind { folder, image, video, audio, document, sheet, slides, pdf, archive, code, text, app, disk, font, other }

const _byExt = <String, Kind>{
  'png': Kind.image, 'jpg': Kind.image, 'jpeg': Kind.image, 'gif': Kind.image, 'webp': Kind.image,
  'bmp': Kind.image, 'svg': Kind.image, 'avif': Kind.image, 'heic': Kind.image, 'tif': Kind.image,
  'tiff': Kind.image, 'ico': Kind.image, 'xcf': Kind.image, 'kra': Kind.image, 'psd': Kind.image,
  'mp4': Kind.video, 'mkv': Kind.video, 'webm': Kind.video, 'mov': Kind.video, 'avi': Kind.video,
  'm4v': Kind.video, 'wmv': Kind.video, 'flv': Kind.video, 'ts': Kind.video,
  'mp3': Kind.audio, 'flac': Kind.audio, 'ogg': Kind.audio, 'opus': Kind.audio, 'wav': Kind.audio,
  'm4a': Kind.audio, 'aac': Kind.audio, 'wma': Kind.audio,
  'doc': Kind.document, 'docx': Kind.document, 'odt': Kind.document, 'rtf': Kind.document, 'epub': Kind.document,
  'xls': Kind.sheet, 'xlsx': Kind.sheet, 'ods': Kind.sheet, 'csv': Kind.sheet,
  'ppt': Kind.slides, 'pptx': Kind.slides, 'odp': Kind.slides,
  'pdf': Kind.pdf,
  'zip': Kind.archive, 'tar': Kind.archive, 'gz': Kind.archive, 'xz': Kind.archive, 'zst': Kind.archive,
  'bz2': Kind.archive, '7z': Kind.archive, 'rar': Kind.archive, 'tgz': Kind.archive, 'deb': Kind.archive,
  'rpm': Kind.archive, 'jar': Kind.archive,
  'dart': Kind.code, 'py': Kind.code, 'rs': Kind.code, 'c': Kind.code, 'cc': Kind.code, 'cpp': Kind.code,
  'h': Kind.code, 'hpp': Kind.code, 'js': Kind.code, 'mjs': Kind.code, 'tsx': Kind.code, 'jsx': Kind.code,
  'go': Kind.code, 'java': Kind.code, 'kt': Kind.code, 'sh': Kind.code, 'zsh': Kind.code, 'bash': Kind.code,
  'html': Kind.code, 'css': Kind.code, 'json': Kind.code, 'yaml': Kind.code, 'yml': Kind.code,
  'toml': Kind.code, 'xml': Kind.code, 'qml': Kind.code, 'lua': Kind.code, 'rb': Kind.code, 'php': Kind.code,
  'cmake': Kind.code, 'swift': Kind.code, 'cs': Kind.code, 'sql': Kind.code,
  'txt': Kind.text, 'md': Kind.text, 'log': Kind.text, 'conf': Kind.text, 'ini': Kind.text, 'cfg': Kind.text,
  'desktop': Kind.app, 'appimage': Kind.app, 'exe': Kind.app, 'flatpakref': Kind.app,
  'iso': Kind.disk, 'img': Kind.disk, 'qcow2': Kind.disk, 'vdi': Kind.disk,
  'ttf': Kind.font, 'otf': Kind.font, 'woff': Kind.font, 'woff2': Kind.font,
};

Kind kindOf(Entry e) {
  if (e.isDir) return Kind.folder;
  final k = _byExt[e.ext];
  if (k != null) return k;
  if (e.executable) return Kind.app;
  final mime = e.mime ?? '';
  if (mime.startsWith('image/')) return Kind.image;
  if (mime.startsWith('video/')) return Kind.video;
  if (mime.startsWith('audio/')) return Kind.audio;
  if (mime.startsWith('text/')) return Kind.text;
  return Kind.other;
}

String kindName(Entry e) => switch (kindOf(e)) {
      Kind.folder => 'Folder',
      Kind.image => 'Image',
      Kind.video => 'Video',
      Kind.audio => 'Audio',
      Kind.document => 'Document',
      Kind.sheet => 'Spreadsheet',
      Kind.slides => 'Presentation',
      Kind.pdf => 'PDF document',
      Kind.archive => 'Archive',
      Kind.code => 'Source code',
      Kind.text => 'Text',
      Kind.app => 'Program',
      Kind.disk => 'Disk image',
      Kind.font => 'Font',
      Kind.other => e.ext.isEmpty ? 'File' : '${e.ext.toUpperCase()} file',
    };

(IconData, Color) kindStyle(Kind k, Color accent) => switch (k) {
      Kind.folder => (Icons.folder_rounded, accent),
      Kind.image => (Icons.image_rounded, const Color(0xFF4FB6A0)),
      Kind.video => (Icons.movie_rounded, const Color(0xFFE0667E)),
      Kind.audio => (Icons.music_note_rounded, const Color(0xFFB07BE0)),
      Kind.document => (Icons.description_rounded, const Color(0xFF5B8DEF)),
      Kind.sheet => (Icons.table_chart_rounded, const Color(0xFF3FA66B)),
      Kind.slides => (Icons.slideshow_rounded, const Color(0xFFE88A3C)),
      Kind.pdf => (Icons.picture_as_pdf_rounded, const Color(0xFFE05555)),
      Kind.archive => (Icons.inventory_2_rounded, const Color(0xFFC59A4A)),
      Kind.code => (Icons.code_rounded, const Color(0xFF6A8FD8)),
      Kind.text => (Icons.notes_rounded, const Color(0xFF8C93AE)),
      Kind.app => (Icons.terminal_rounded, const Color(0xFF7C8AA8)),
      Kind.disk => (Icons.album_rounded, const Color(0xFF8C93AE)),
      Kind.font => (Icons.font_download_rounded, const Color(0xFFCF6FB0)),
      Kind.other => (Icons.insert_drive_file_rounded, const Color(0xFF8C93AE)),
    };

/// Special folders get their own glyph on the folder.
IconData? folderBadge(String path, List<Place> places) {
  for (final p in places) {
    if (p.path == path) return placeIcon(p.icon);
  }
  return null;
}

IconData placeIcon(String key) => switch (key) {
      'home' => Icons.home_outlined,
      'desktop' => Icons.desktop_windows_outlined,
      'documents' => Icons.description_outlined,
      'downloads' => Icons.file_download_outlined,
      'music' => Icons.music_note_outlined,
      'pictures' => Icons.image_outlined,
      'videos' => Icons.movie_outlined,
      'projects' => Icons.code,
      'trash' => Icons.delete_outline,
      'drive' => Icons.storage_outlined,
      'usb' => Icons.usb,
      'root' => Icons.dns_outlined,
      'bookmark' => Icons.bookmark_outline,
      _ => Icons.folder_outlined,
    };

/// A file's icon at [size]: the accent folder, or a line drawing of a page
/// with what it holds (the shapes of branding-source/icons/files).
class FileIcon extends StatelessWidget {
  const FileIcon({super.key, required this.entry, required this.size, required this.accent, this.badge});

  final Entry entry;
  final double size;
  final Color accent;
  final IconData? badge;

  @override
  Widget build(BuildContext context) {
    final kind = kindOf(entry);
    final ink = DefaultTextStyle.of(context).style.color ?? Colors.white;
    final link = entry.isLink
        ? Positioned(right: 0, bottom: size * 0.1, child: Icon(Icons.link_rounded, size: size * 0.3, color: ink))
        : null;
    if (kind == Kind.folder) {
      return SizedBox(
        width: size,
        height: size,
        child: Stack(alignment: Alignment.center, children: [
          CustomPaint(size: Size.square(size), painter: _FolderPainter(accent)),
          if (badge != null)
            Padding(
              padding: EdgeInsets.only(top: size * 0.08),
              child: Icon(badge, size: size * 0.28, color: textOn(accent).withValues(alpha: 0.65)),
            ),
          ?link,
        ]),
      );
    }
    // The design draws a page at 56 in the 86 the folder has.
    final page = size >= 64 ? size * 0.667 : size * 0.95;
    final lines = switch (kind) { Kind.code => 1, Kind.text || Kind.document => 2, _ => 0 };
    return SizedBox(
      width: size,
      height: size,
      child: Stack(alignment: Alignment.center, children: [
        CustomPaint(size: Size.square(page), painter: _PagePainter(ink, lines)),
        if (lines == 0 && kind != Kind.other)
          Padding(
            padding: EdgeInsets.only(top: page * 0.16),
            child: Icon(kindStyle(kind, accent).$1, size: page * 0.34, color: ink),
          ),
        ?link,
      ]),
    );
  }
}

/// Lucide's folder, filled: 24 units square.
class _FolderPainter extends CustomPainter {
  _FolderPainter(this.colour);

  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    const two = Radius.circular(2);
    final path = Path()
      ..moveTo(20, 20)
      ..arcToPoint(const Offset(22, 18), radius: two, clockwise: false)
      ..lineTo(22, 8)
      ..arcToPoint(const Offset(20, 6), radius: two, clockwise: false)
      ..lineTo(12.1, 6)
      ..arcToPoint(const Offset(10.41, 5.1), radius: two)
      ..lineTo(9.6, 3.9)
      ..arcToPoint(const Offset(7.93, 3), radius: two, clockwise: false)
      ..lineTo(4, 3)
      ..arcToPoint(const Offset(2, 5), radius: two, clockwise: false)
      ..lineTo(2, 18)
      ..arcToPoint(const Offset(4, 20), radius: two, clockwise: false)
      ..close();
    canvas.drawPath(path, Paint()..color = colour);
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..strokeJoin = StrokeJoin.round
          ..color = Color.lerp(colour, Colors.white, 0.4)!);
  }

  @override
  bool shouldRepaint(_FolderPainter old) => old.colour != colour;
}

/// Lucide's page with a folded corner; [lines] 1 draws code brackets, 2 text.
class _PagePainter extends CustomPainter {
  _PagePainter(this.ink, this.lines);

  final Color ink;
  final int lines;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    const two = Radius.circular(2);
    final path = Path()
      ..moveTo(6, 22)
      ..arcToPoint(const Offset(4, 20), radius: two)
      ..lineTo(4, 4)
      ..arcToPoint(const Offset(6, 2), radius: two)
      ..lineTo(14, 2)
      ..arcToPoint(const Offset(15.7, 2.7), radius: const Radius.circular(2.4))
      ..lineTo(19.3, 6.3)
      ..arcToPoint(const Offset(20, 8), radius: const Radius.circular(2.4))
      ..lineTo(20, 20)
      ..arcToPoint(const Offset(18, 22), radius: two)
      ..close()
      ..moveTo(14, 2)
      ..lineTo(14, 7)
      ..arcToPoint(const Offset(15, 8), radius: const Radius.circular(1), clockwise: false)
      ..lineTo(20, 8);
    if (lines == 1) {
      path
        ..moveTo(10, 12.5)
        ..lineTo(8, 15)
        ..lineTo(10, 17.5)
        ..moveTo(14, 12.5)
        ..lineTo(16, 15)
        ..lineTo(14, 17.5);
    } else if (lines == 2) {
      path
        ..moveTo(10, 9)
        ..lineTo(8, 9)
        ..moveTo(16, 13)
        ..lineTo(8, 13)
        ..moveTo(16, 17)
        ..lineTo(8, 17);
    }
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = ink);
  }

  @override
  bool shouldRepaint(_PagePainter old) => old.ink != ink || old.lines != lines;
}
