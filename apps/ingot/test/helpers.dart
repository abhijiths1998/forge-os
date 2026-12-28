// A throwaway folder for one test, with the trash and settings pointed into
// it, and no drives. Nothing outside it is written to.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ingot/fs.dart';

/// Call inside main(): the returned function gives the test's own folder.
String Function() useSandbox() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('ingot_test_');
    environment = {'XDG_DATA_HOME': '${dir.path}/data', 'XDG_CONFIG_HOME': '${dir.path}/config'};
    run = (cmd, args) async => cmd == 'lsblk' ? ProcessResult(0, 0, '{"blockdevices":[]}', '') : await Process.run(cmd, args);
  });
  tearDown(() {
    environment = Platform.environment;
    run = Process.run;
    Process.runSync('chmod', ['-R', 'u+rwx', dir.path]);
    dir.deleteSync(recursive: true);
  });
  return () => dir.path;
}

File file(String path, [String text = 'x']) => File(path)
  ..createSync(recursive: true)
  ..writeAsStringSync(text);

Directory folder(String path) => Directory(path)..createSync(recursive: true);

bool exists(String path) => FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;
