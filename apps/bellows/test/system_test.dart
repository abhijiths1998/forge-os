// The pieces that talk to the outside: hearth-comp's messages, the typing
// helper's framing, the clipboard, the command socket and the download.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bellows/forge.dart';
import 'package:bellows/models.dart';
import 'package:bellows/output.dart';
import 'package:bellows/server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('bellows-test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('forge-ipc frames', () {
    final f = frame({
      'Request': {'id': 1, 'req': 'CompState'}
    });
    expect(ByteData.sublistView(f).getUint32(0, Endian.little), f.length - 4);
    expect(Unpacker(Uint8List.sublistView(f, 4)).next(), {
      'Request': {'id': 1, 'req': 'CompState'}
    });
    final state = compState({
      'Reply': {
        'id': 1,
        'result': {
          'Ok': {
            'Comp': {
              'locked': true,
              'toplevels': [
                {'id': 3, 'app_id': 'a', 'focused': false},
                {'id': 4, 'app_id': 'b', 'focused': true},
              ]
            }
          }
        }
      }
    })!;
    expect(state.locked, isTrue);
    expect(state.focused!.id, 4);
    expect(compState({'Welcome': {}}), isNull);
  });

  File script(String body) {
    final f = File('${dir.path}/typer')..writeAsStringSync('#!/bin/sh\n$body\n');
    Process.runSync('chmod', ['+x', f.path]);
    return f;
  }

  test('the helper gets the text in frames on stdin, with a look between each', () async {
    final got = '${dir.path}/got';
    final helper = script('''
[ "\$*" = __type ] || exit 9
echo ready
while read -r n; do head -c "\$n" >>$got; echo ok; done''');
    final output = SystemOutput(typer: helper.path);
    final text = 'héllo 🎉 ${'word ' * 30}';
    var looks = 0;
    expect(await output.type(text, () async => ++looks > 0), Typed.done);
    expect(File(got).readAsStringSync(), text);
    expect(looks, greaterThan(3));

    File(got).deleteSync();
    var left = 2;
    expect(await output.type(text, () async => left-- > 0), Typed.interrupted);
    expect(utf8.decode(File(got).readAsBytesSync()).length, lessThan(text.length));
  });

  test('no protocol, no typing', () async {
    expect(await SystemOutput(typer: script('exit 3').path).type('x', () async => true), Typed.unavailable);
  });

  test('commands over the socket', () async {
    final server = await serve('${dir.path}/sock', (c) async => 'got $c');
    final s = await Socket.connect(InternetAddress('${dir.path}/sock', type: InternetAddressType.unix), 0);
    s.write('toggle\n');
    expect(await utf8.decoder.bind(s).join(), 'got toggle\n');
    s.destroy();
    await server.close();
  });

  test('a download is kept only when it is what it should be', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) => r.response
      ..write('hello')
      ..close());
    final url = 'http://127.0.0.1:${server.port}/m';
    const sum = '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824';
    Model m(String file, String sha, int bytes) => Model('t', 't', '', file, bytes, sha, url, 0);

    final steps = <double>[];
    await download(m('good', sum, 5), dir.path, steps.add);
    expect(File('${dir.path}/good').readAsStringSync(), 'hello');
    expect(steps.last, 1);

    await expectLater(download(m('bad', '0' * 64, 5), dir.path, (_) {}), throwsA(isA<FileSystemException>()));
    await expectLater(download(m('big', sum, 3), dir.path, (_) {}), throwsA(isA<HttpException>()));
    expect(dir.listSync().map((f) => f.path.split('/').last).toList(), ['good']);
    await server.close(force: true);
  });
}
