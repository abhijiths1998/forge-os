// What a path can name must neither hang the shell nor fill its memory.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/services/pictures.dart';

/// A PNG that says it is `w` x `h` and holds next to nothing.
List<int> png(int w, int h) {
  int crc(List<int> bytes) {
    var c = 0xffffffff;
    for (final b in bytes) {
      c ^= b;
      for (var i = 0; i < 8; i++) {
        c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
      }
    }
    return c ^ 0xffffffff;
  }

  List<int> word(int v) => (ByteData(4)..setUint32(0, v)).buffer.asUint8List();
  List<int> chunk(String type, List<int> data) => [...word(data.length), ...type.codeUnits, ...data, ...word(crc([...type.codeUnits, ...data]))];
  return [
    137, 80, 78, 71, 13, 10, 26, 10,
    ...chunk('IHDR', [...word(w), ...word(h), 8, 6, 0, 0, 0]),
    ...chunk('IDAT', zlib.encode(List.filled(64, 0))),
    ...chunk('IEND', const []),
  ];
}

Future<List<int>> real(int side) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xFF336699), ui.BlendMode.src);
  final image = await recorder.endRecording().toImage(side, side);
  return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  String at(String name) => '${dir.path}/$name';
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('pictures');
    Link(at('zero.png')).createSync('/dev/zero');
    Link(at('zero.svg')).createSync('/dev/zero');
    expect((await Process.run('mkfifo', [at('pipe.png')])).exitCode, 0);
    File(at('huge.png')).openSync(mode: FileMode.write)
      ..truncateSync(1 << 32)
      ..closeSync();
    File(at('wide.png')).writeAsBytesSync(png(100000, 100000));
    File(at('long.png')).writeAsBytesSync(png(20000, 1));
    File(at('text.png')).writeAsStringSync('not a picture');
    File(at('real.png')).writeAsBytesSync(await real(64));
  });
  tearDownAll(() => dir.delete(recursive: true));

  Future<T> quickly<T>(Future<T> f) => f.timeout(const Duration(seconds: 2));

  test('a device, a pipe, a folder, a huge file and a huge picture are refused at once', () async {
    for (final name in ['zero.png', 'pipe.png', 'huge.png', 'wide.png', 'long.png', 'text.png', 'gone.png', '']) {
      final path = name.isEmpty ? dir.path : at(name);
      expect(await quickly(decodePicture(path, side: 40)), isNull, reason: path);
    }
    for (final path in ['/dev/zero', at('zero.png'), at('pipe.png'), at('huge.png')]) {
      expect(await quickly(pictureBytes(path)), isNull, reason: path);
    }
    expect(await quickly(svgText(at('zero.svg'))), isNull);
    // A regular file whose size says nothing is still read no further than the limit.
    expect(await quickly(pictureBytes('/proc/self/status', limit: 8)), isNull);
  });

  test('a real picture comes back, no bigger than asked', () async {
    final image = await quickly(decodePicture(at('real.png'), side: 16));
    expect((image!.width, image.height), (16, 16));
    expect((await decodePicture(at('real.png'), side: 500))!.width, 64);
  });

  test('an svg holding a huge picture is refused', () async {
    String svg(List<int> data) => '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/png;base64,${Uri.dataFromBytes(data).data!.contentText}"/></svg>';
    File(at('bomb.svg')).writeAsStringSync(svg(png(100000, 100000)));
    File(at('outside.svg')).writeAsStringSync('<svg><image href="/dev/zero"/></svg>');
    File(at('fine.svg')).writeAsStringSync(svg(await real(8)));
    expect(await quickly(svgText(at('bomb.svg'))), isNull);
    expect(await quickly(svgText(at('outside.svg'))), isNull);
    expect(await quickly(svgText(at('fine.svg'))), isNotNull);
  });

  test('a notification picture has to be inside the daemon\'s folder, links followed', () async {
    final own = await Directory(at('own')).create();
    File('${own.path}/a.png').writeAsBytesSync([1]);
    Link('${own.path}/out.png').createSync(at('real.png'));
    expect(await isWithin('${own.path}/a.png', own.path), isTrue);
    expect(await isWithin('${own.path}/out.png', own.path), isFalse);
    expect(inDaemonFolder('${daemonFolder()}/notif-1.png'), isTrue);
    expect(inDaemonFolder('${daemonFolder()}/../x.png'), isFalse);
    expect(inDaemonFolder('/usr/share/icons/x.png'), isFalse);
  });
}
