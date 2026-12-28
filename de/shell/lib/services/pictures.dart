// Every picture the shell reads from a path goes through here. The path can be
// any program's word, and what it names can change at any moment: reading it
// must neither hang the shell nor fill its memory. Only a regular file (after
// links) is opened, at most so many bytes are read, a picture with huge sides
// is refused before it is decoded, and a refusal is a plain fallback.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'svg_css.dart';

/// A large wallpaper fits; /dev/zero does not.
const pictureBytesLimit = 40 << 20;
const svgBytesLimit = 2 << 20;

/// Beyond 8K in either count, it isn't something to draw in a shell.
const pictureSideLimit = 16384;
const picturePixelLimit = 40 * 1000 * 1000;

/// What is decoded to: no side longer than this.
const _decodedSideLimit = 4096;

/// The file's bytes, or null for anything but a regular file of at most
/// `limit` bytes.
Future<Uint8List?> pictureBytes(String path, {int limit = pictureBytesLimit}) async {
  RandomAccessFile? file;
  try {
    // Follows links. A device, a pipe or a folder is not a file, and is never
    // opened (opening a pipe waits for a writer).
    final stat = await FileStat.stat(path);
    if (stat.type != FileSystemEntityType.file || stat.size > limit) return null;
    file = await File(path).open();
    // Never more than the limit, whatever the file has become since.
    final out = BytesBuilder(copy: false);
    while (out.length <= limit) {
      final chunk = await file.read(math.min(1 << 20, limit + 1 - out.length));
      if (chunk.isEmpty) return out.takeBytes();
      out.add(chunk);
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    await file?.close();
  }
}

/// A codec for `bytes`, scaled down so its shorter side is `side` pixels (0:
/// as it is), or to exactly `side` x `side` if `square`. Null if it is no
/// picture, or too big a one.
Future<ui.Codec?> _codec(Uint8List bytes, int side, {bool square = false}) async {
  ui.ImmutableBuffer? buffer;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final of = await ui.ImageDescriptor.encoded(buffer);
    final w = of.width, h = of.height;
    if (w < 1 || h < 1 || w > pictureSideLimit || h > pictureSideLimit || w * h > picturePixelLimit) return null;
    if (square) return await of.instantiateCodec(targetWidth: side, targetHeight: side);
    var scale = side > 0 ? math.min(1.0, side / math.min(w, h)) : 1.0;
    scale = math.min(scale, _decodedSideLimit / math.max(w, h));
    return await of.instantiateCodec(targetWidth: math.max(1, (w * scale).round()), targetHeight: math.max(1, (h * scale).round()));
  } catch (_) {
    return null;
  } finally {
    // Not the descriptor: the codec decodes from it, later.
    buffer?.dispose();
  }
}

/// The picture at `path`, decoded (its first frame), or null.
Future<ui.Image?> decodePicture(String path, {int side = 0, bool square = false, int limit = pictureBytesLimit}) async {
  final bytes = await pictureBytes(path, limit: limit);
  final codec = bytes == null ? null : await _codec(bytes, side, square: square);
  if (codec == null) return null;
  try {
    return (await codec.getNextFrame()).image;
  } catch (_) {
    return null;
  } finally {
    codec.dispose();
  }
}

/// Whether `path` is, links resolved, inside the folder `dir`.
Future<bool> isWithin(String path, String dir) async {
  try {
    return (await File(path).resolveSymbolicLinks()).startsWith('${await Directory(dir).resolveSymbolicLinks()}/');
  } catch (_) {
    return false;
  }
}

/// A picture file as Flutter's images want it.
class PictureFile extends ImageProvider<PictureFile> {
  const PictureFile(this.path, {this.side = 0, this.within, this.generation = 0});
  final String path;
  final int side;

  /// If set, the file has to be inside this folder.
  final String? within;

  /// Changes when the same path holds a new picture.
  final int generation;

  @override
  Future<PictureFile> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(PictureFile key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(codec: _load(), scale: 1);

  Future<ui.Codec> _load() async {
    final folder = within;
    final bytes = folder == null || await isWithin(path, folder) ? await pictureBytes(path) : null;
    final codec = bytes == null ? null : await _codec(bytes, side);
    if (codec != null) return codec;
    // To be tried again next time.
    scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
    throw StateError('no picture');
  }

  @override
  bool operator ==(Object other) => other is PictureFile && other.path == path && other.side == side && other.within == within && other.generation == generation;

  @override
  int get hashCode => Object.hash(path, side, within, generation);
}

/// A square picture from a file; `fallback` (a quiet square) if it can't be.
class Picture extends StatelessWidget {
  const Picture(this.path, {super.key, required this.size, this.fallback, this.within, this.generation = 0});
  final String path;
  final double size;
  final Widget? fallback;
  final String? within;
  final int generation;

  @override
  Widget build(BuildContext context) => Image(
        // Decoded at the screen's own pixels: crisp at any scale.
        image: PictureFile(path, side: (size * MediaQuery.devicePixelRatioOf(context)).round(), within: within, generation: generation),
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => fallback ?? SizedBox.square(dimension: size, child: const ColoredBox(color: Color(0x33808080))),
      );
}

// --- SVG ------------------------------------------------------------------------

/// Path -> an SVG's text, styles inlined; null if it can't be drawn.
final svgLoaded = <String, String?>{};
final _svgLoads = <String, Future<String?>>{};

void forgetSvgs() {
  svgLoaded.clear();
  _svgLoads.clear();
}

/// The same future for the same path, until `forgetSvgs`.
Future<String?> svgText(String path) => _svgLoads.putIfAbsent(path, () async => svgLoaded[path] = await _readSvg(path));

Future<String?> _readSvg(String path) async {
  final bytes = await pictureBytes(path, limit: svgBytesLimit);
  if (bytes == null) return null;
  try {
    final text = utf8.decode(bytes, allowMalformed: true);
    return await _embeddedOk(text) ? inlineSvgStyles(text) : null;
  } catch (_) {
    return null;
  }
}

final _imageTag = RegExp(r'<(?:[\w.-]+:)?image\b');
final _dataImage = RegExp('data:image/[a-z+.-]+;base64,([A-Za-z0-9+/=\\s]*)');

/// The pictures inside an SVG are decoded like any other, so each has to be
/// written out in the file and be of a sane size.
Future<bool> _embeddedOk(String text) async {
  if (text.contains('<!ENTITY')) return false;
  final tags = _imageTag.allMatches(text).length;
  if (tags == 0) return true;
  final data = _dataImage.allMatches(text).toList();
  if (data.length < tags) return false;
  for (final m in data) {
    final codec = await _codec(base64.decode(m[1]!.replaceAll(RegExp(r'\s'), '')), 1);
    if (codec == null) return false;
    codec.dispose();
  }
  return true;
}

/// The file an art URL names ("" for none, or for a URL that names no file).
String artPath(String url) {
  try {
    return url.startsWith('file://') ? Uri.parse(url).toFilePath() : '';
  } catch (_) {
    return '';
  }
}

/// hearth-daemon's folder for this session: notification pictures are its own
/// copies there.
String daemonFolder() => '${Platform.environment['XDG_RUNTIME_DIR'] ?? Directory.systemTemp.path}/forge';

/// Whether `path` is written as inside that folder; `isWithin` follows links.
bool inDaemonFolder(String path) => path.startsWith('${daemonFolder()}/') && !path.split('/').contains('..');
