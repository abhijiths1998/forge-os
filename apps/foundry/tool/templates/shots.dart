// The design's own slides as pictures, from a headless brave driven over its
// DevTools protocol (its --screenshot does not return inside the sandbox).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Deck [deck] of [design] (its cover, points, chart and closing) into
/// `<out>-1.png` to `<out>-4.png`, 800 x 450.
Future<void> shoot(String design, int deck, String out) async {
  final work = Directory.systemTemp.createTempSync('shots-');
  final page = File('${work.path}/one.html')
    ..writeAsStringSync(File(design).readAsStringSync().replaceFirst('}</script>', ';window.one=(a,b)=>{document.body.innerHTML=svg(a,b);document.body.style.margin=0}}</script>'));
  final browser = await Process.start('brave', [
    '--headless=new', '--no-sandbox', '--no-first-run', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--hide-scrollbars',
    '--remote-debugging-port=0', '--user-data-dir=${work.path}/profile', 'about:blank',
  ]);
  browser.stdout.drain<void>();
  browser.stderr.drain<void>();
  try {
    final port = File('${work.path}/profile/DevToolsActivePort');
    for (var i = 0; !port.existsSync(); i++) {
      if (i > 300) throw StateError('brave did not start');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('http://127.0.0.1:${port.readAsLinesSync().first}/json/list'));
    final tabs = jsonDecode(await (await request.close()).transform(utf8.decoder).join()) as List;
    client.close();
    final socket = await WebSocket.connect(tabs.firstWhere((t) => t['type'] == 'page')['webSocketDebuggerUrl'] as String);
    final waiting = <int, Completer<Map<String, dynamic>>>{};
    socket.listen((m) {
      final j = jsonDecode(m as String) as Map<String, dynamic>;
      if (j['id'] != null) waiting.remove(j['id'])?.complete(j);
    });
    var n = 0;
    Future<Map<String, dynamic>> call(String method, [Map<String, Object?> params = const {}]) {
      final done = waiting[++n] = Completer();
      socket.add(jsonEncode({'id': n, 'method': method, 'params': params}));
      return done.future.timeout(const Duration(seconds: 40));
    }

    Future<void> run(String expression) async => call('Runtime.evaluate', {'expression': expression, 'awaitPromise': true});
    await call('Emulation.setDeviceMetricsOverride', {'width': 800, 'height': 450, 'deviceScaleFactor': 1, 'mobile': false});
    await call('Page.navigate', {'url': 'file://${page.path}'});
    await run('new Promise(r=>{const t=()=>window.one?r():setTimeout(t,50);t()})');
    for (var k = 0; k < 4; k++) {
      await run('one($deck,$k);document.fonts.ready.then(()=>new Promise(r=>setTimeout(r,600)))');
      final shot = await call('Page.captureScreenshot', {'format': 'png'});
      File('$out-${k + 1}.png').writeAsBytesSync(base64Decode(shot['result']['data'] as String));
    }
    await socket.close();
  } finally {
    browser.kill();
    await browser.exitCode;
    try {
      work.deleteSync(recursive: true);
    } catch (_) {}
  }
}
