// Pictures from strangers, decoded with their size checked first, and the
// app's icon made from one.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Larger pictures are not decoded.
const maxSide = 2048;

const iconSizes = [48, 64, 96, 128, 256];

bool _fits(int w, int h) => w > 0 && h > 0 && w <= maxSide && h <= maxSide;

img.Image? _decodeWith(img.Decoder decoder, Uint8List bytes) {
  final info = decoder.startDecode(bytes);
  if (info == null || !_fits(info.width, info.height)) return null;
  return decoder.decodeFrame(0);
}

/// PNG, JPEG, GIF, WebP, BMP or ICO; null for anything else, broken or huge.
img.Image? decodePicture(Uint8List bytes) {
  if (bytes.length < 12) return null;
  try {
    bool starts(List<int> magic, [int at = 0]) {
      for (var i = 0; i < magic.length; i++) {
        if (bytes[at + i] != magic[i]) return false;
      }
      return true;
    }

    img.Image? out;
    if (starts(const [0x89, 0x50, 0x4e, 0x47])) {
      out = _decodeWith(img.PngDecoder(), bytes);
    } else if (starts(const [0xff, 0xd8, 0xff])) {
      out = _decodeWith(img.JpegDecoder(), bytes);
    } else if (starts('GIF8'.codeUnits)) {
      out = _decodeWith(img.GifDecoder(), bytes);
    } else if (starts('RIFF'.codeUnits) && starts('WEBP'.codeUnits, 8)) {
      out = _decodeWith(img.WebPDecoder(), bytes);
    } else if (starts('BM'.codeUnits) && bytes.length > 26) {
      final d = ByteData.sublistView(bytes);
      if (!_fits(d.getInt32(18, Endian.little), d.getInt32(22, Endian.little).abs())) return null;
      out = img.BmpDecoder().decode(bytes);
    } else if (starts(const [0, 0, 1, 0])) {
      out = _decodeIco(bytes);
    }
    if (out == null || !_fits(out.width, out.height)) return null;
    return out.convert(format: img.Format.uint8, numChannels: 4);
  } catch (_) {
    // A broken file can throw anything, RangeError included.
    return null;
  }
}

/// The largest picture in an icon file. Its directory's sizes are not
/// trusted: each entry's own header is checked before it is decoded.
img.Image? _decodeIco(Uint8List bytes) {
  final d = ByteData.sublistView(bytes);
  final count = d.getUint16(4, Endian.little);
  var best = -1, bestScore = -1;
  for (var i = 0; i < count && i < 64; i++) {
    final at = 6 + i * 16;
    if (at + 16 > bytes.length) break;
    final side = bytes[at] == 0 ? 256 : bytes[at];
    final score = side * 100 + d.getUint16(at + 6, Endian.little);
    if (score > bestScore) (best, bestScore) = (at, score);
  }
  if (best < 0) return null;
  final length = d.getUint32(best + 8, Endian.little), offset = d.getUint32(best + 12, Endian.little);
  if (length < 40 || offset + length > bytes.length) return null;
  final entry = Uint8List.sublistView(bytes, offset, offset + length);
  if (entry[0] == 0x89 && entry[1] == 0x50) return _decodeWith(img.PngDecoder(), entry);
  final h = ByteData.sublistView(entry);
  // A bitmap header: its height counts the mask too.
  if (!_fits(h.getInt32(4, Endian.little), h.getInt32(8, Endian.little).abs() ~/ 2)) return null;
  // One entry alone, so the decoder can only take the one just checked.
  final one = Uint8List(22 + length);
  one.setRange(0, 6, const [0, 0, 1, 0, 1, 0]);
  one.setRange(6, 22, bytes, best);
  ByteData.sublistView(one).setUint32(18, 22, Endian.little);
  one.setRange(22, one.length, entry);
  return img.IcoDecoder().decode(one);
}

Uint8List encodePng(img.Image image) => img.encodePng(image);

/// The same artwork at another size or format: offering it twice only
/// clutters the choice.
bool sameArt(img.Image a, img.Image b) {
  img.Image small(img.Image i) => img.copyResize(i, width: 16, height: 16, interpolation: img.Interpolation.average);
  final x = small(a), y = small(b);
  var difference = 0.0;
  for (var j = 0; j < 16; j++) {
    for (var i = 0; i < 16; i++) {
      final p = x.getPixel(i, j), q = y.getPixel(i, j);
      // Colour under see-through pixels doesn't count.
      difference += (p.a - q.a).abs() +
          (p.r * p.a - q.r * q.a).abs() / 255 +
          (p.g * p.a - q.g * q.a).abs() / 255 +
          (p.b * p.a - q.b * q.a).abs() / 255;
    }
  }
  return difference / (16 * 16 * 4) < 6;
}

const _side = 256;

/// Coverage of the pixel by the app tile's rounded square (radius 29 %).
double _tile(int x, int y) {
  const r = _side * 0.29;
  final dx = math.max(0.0, math.max(r - (x + 0.5), (x + 0.5) - (_side - r)));
  final dy = math.max(0.0, math.max(r - (y + 0.5), (y + 0.5) - (_side - r)));
  return (r - math.sqrt(dx * dx + dy * dy) + 0.5).clamp(0.0, 1.0);
}

img.Image _roundOff(img.Image image) {
  for (var y = 0; y < _side; y++) {
    for (var x = 0; x < _side; x++) {
      final cover = _tile(x, y);
      if (cover < 1) {
        final p = image.getPixel(x, y);
        p.a = (p.a * cover).round();
      }
    }
  }
  return image;
}

img.Image _resize(img.Image from, int side) => img.copyResize(from,
    width: side,
    height: side,
    interpolation: from.width > side ? img.Interpolation.average : img.Interpolation.cubic);

/// The app's 256 px icon: a full square picture gets the tile's corners; one
/// with see-through parts sits on a tile of its own, dark under a pale mark.
img.Image composeIcon(img.Image source) {
  final long = math.max(source.width, source.height);
  var square = source;
  if (source.width != source.height) {
    square = img.Image(width: long, height: long, numChannels: 4);
    img.compositeImage(square, source, dstX: (long - source.width) ~/ 2, dstY: (long - source.height) ~/ 2);
  }
  var clear = false;
  final at = square.width ~/ 16;
  for (final (x, y) in [
    (at, at),
    (square.width - 1 - at, at),
    (at, square.height - 1 - at),
    (square.width - 1 - at, square.height - 1 - at),
    (square.width ~/ 2, 1),
    (1, square.height ~/ 2),
  ]) {
    if (square.getPixel(x, y).a < 250) clear = true;
  }
  if (!clear) return _roundOff(_resize(square, _side));
  var light = 0.0, weight = 0.0;
  for (final p in square) {
    light += p.a * (0.2126 * p.r + 0.7152 * p.g + 0.0722 * p.b);
    weight += p.a;
  }
  final pale = weight > 0 && light / weight > 215;
  final tile = img.Image(width: _side, height: _side, numChannels: 4);
  img.fill(tile, color: pale ? img.ColorRgba8(35, 37, 58, 255) : img.ColorRgba8(250, 250, 252, 255));
  img.compositeImage(tile, _resize(square, 176), dstX: 40, dstY: 40);
  return _roundOff(tile);
}

/// For a site with no picture: a globe on a slate tile.
img.Image defaultIcon() {
  final tile = img.Image(width: _side, height: _side, numChannels: 4);
  const c = _side / 2, r = 74.0, stroke = 5.0;
  for (var y = 0; y < _side; y++) {
    for (var x = 0; x < _side; x++) {
      final dx = x + 0.5 - c, dy = y + 0.5 - c;
      final t = (x + y) / (2 * _side);
      final dist = math.sqrt(dx * dx + dy * dy);
      // Distance to the nearest stroke: rim, equator, two parallels, two
      // meridians.
      var line = (dist - r).abs();
      if (dist < r) {
        for (final py in const [0.0, -40.0, 40.0]) {
          line = math.min(line, (dy - py).abs());
        }
        line = math.min(line, dx.abs());
        const rx = 36.0;
        final e = math.sqrt(dx * dx / (rx * rx) + dy * dy / (r * r));
        line = math.min(line, (e - 1).abs() * rx);
      }
      final ink = (stroke - line + 0.5).clamp(0.0, 1.0);
      int mix(double a, double b) => ((a + (b - a) * t) * (1 - ink) + 255 * ink).round();
      tile.setPixelRgba(x, y, mix(108, 72), mix(122, 82), mix(156, 112), 255);
    }
  }
  return _roundOff(tile);
}

/// The files to install, by size.
Map<int, Uint8List> iconFiles(img.Image composed) =>
    {for (final s in iconSizes) s: encodePng(s == _side ? composed : _resize(composed, s))};
