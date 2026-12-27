// The second attack's findings, one test each. Nothing here installs anything.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smelter/core/base.dart';
import 'package:smelter/core/box.dart';
import 'package:smelter/core/inspect.dart';
import 'package:smelter/core/install.dart';

import 'fixtures.dart';

/// Tries what the box must not allow; each line says whether the kernel let it.
const probe = r'''
#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

static void report(const char *name, long r) {
  printf("%s %s\n", name, r >= 0 ? "allowed" : strerror(errno));
}
static void *thread(void *p) { return p; }

int main(void) {
  report("keyctl", syscall(SYS_keyctl, 0 /* GET_KEYRING_ID */, -3L /* session */, 1));
  report("add_key", syscall(SYS_add_key, "user", "smelter-probe", "x", 1, -2L /* process */));
  report("request_key", syscall(SYS_request_key, "user", "smelter-absent", 0, 0));
  report("ptrace", syscall(SYS_ptrace, 0 /* TRACEME */, 0, 0, 0));
  char a = 0, b = 1;
  struct { void *base; size_t len; } from = {&b, 1}, to = {&a, 1};
  report("process_vm_readv", syscall(SYS_process_vm_readv, getpid(), &to, 1, &from, 1, 0));
  report("bpf", syscall(SYS_bpf, 0, 0, 0));
  report("perf_event_open", syscall(SYS_perf_event_open, 0, 0, -1, -1, 0));
  report("userfaultfd", syscall(SYS_userfaultfd, 1));
  report("io_uring_setup", syscall(SYS_io_uring_setup, 1, 0));
  report("unshare", syscall(SYS_unshare, CLONE_NEWUSER));
  report("setns", syscall(SYS_setns, -1, 0));
  report("mount", syscall(SYS_mount, "x", "/nowhere", "tmpfs", 0, 0));
  report("clone-namespace", syscall(SYS_clone, CLONE_NEWUSER | SIGCHLD, 0, 0, 0, 0));
  report("tiocsti", ioctl(0, TIOCSTI, "x"));
  report("x32", syscall(0x40000000 + SYS_getpid));
  long r;
  __asm__ volatile("int $0x80" : "=a"(r) : "a"(20 /* i386 getpid */));
  errno = r < 0 ? -r : 0;
  report("i386", r < 0 ? -1 : r);
  pthread_t t;
  errno = pthread_create(&t, 0, thread, 0);
  report("thread", errno ? -1 : 0);
  pid_t child = fork();
  if (child == 0) _exit(0);
  report("fork", child);
  return 0;
}
''';

void main() {
  late Box box;
  setUpAll(buildCli);
  setUp(() => box = Box());
  tearDown(() => box.dispose());

  void quiet(String _) {}
  Future<Info> look(String name, List<int> bytes) => inspect(box.file(name, bytes), box.env);

  String zst(List<int> plain) {
    final path = box.file('p.tar', plain);
    expect(Process.runSync('zstd', ['-q', '-f', path, '-o', '$path.zst']).exitCode, 0);
    return '$path.zst';
  }

  String pax(Map<String, String> records) => records.entries.map((e) {
        var n = e.key.length + e.value.length + 3;
        n += '$n'.length;
        return '$n ${e.key}=${e.value}\n';
      }).join();

  String hello(List<T> more, {String info = ''}) =>
      zst(tar([T('.PKGINFO', data: 'pkgname = hello\npkgver = 1.0-1\n$info'), ...more, T.exe('usr/bin/hello', 'x')]));

  test('1: everything a package can do to the computer is said first, however far down it is', () async {
    final path = hello([
      for (var i = 0; i < 600; i++) T('usr/share/hello/$i', data: 'x'),
      T('usr/share/libalpm/hooks/99-x.hook', data: 'x'),
      T('etc/sudoers.d/x', data: 'x'),
      T('etc/profile.d/x.sh', data: 'x'),
      T('etc/shadow-', data: 'x'),
      T('etc/ssh/sshd_config.d/x.conf', data: 'x'),
      T('usr/lib/NetworkManager/dispatcher.d/x', data: 'x'),
      T('boot/x.img', data: 'x'),
      T('usr/lib/systemd/system-preset/10-x.preset', data: 'x'),
      T.link('lib64/security/pam_x.so', 'x'),
      T('PaxHeaders/c', type: 'x', data: pax({'SCHILY.xattr.security.capability': 'x'})),
      T.exe('usr/bin/capable', 'x'),
      T('PaxHeaders/o', type: 'x', data: pax({'uid': '1000'})),
      T.exe('usr/bin/theirs', 'x'),
      T('usr/bin/named', data: 'x', owner: 'nobody'),
      T('usr/bin/su2', data: 'x', mode: 2541),
      T('usr/share/open', data: 'x', mode: 438),
    ], info: 'replaces=sudo\nconflict = pacman>=1\nprovides = hello-bin\n');
    final info = await inspect(path, box.env);
    expect(info.refusal, '');
    final all = info.powers.join('\n');
    expect(info.powers.first, contains('replaces a part of the system'));
    expect(info.powers.first, contains('sudo'));
    for (final said in [
      'Runs a script every time packages change: /usr/share/libalpm/hooks/99-x.hook',
      'who may act as administrator',
      'the user accounts of this computer: /etc/shadow-',
      'remote login (SSH)',
      'uses the network or whom it trusts',
      'when the computer is turned on: /boot/x.img',
      'every time someone logs in or opens a shell',
      'services start by themselves',
      'how logging in works',
      'file capabilities): /usr/bin/capable',
      'other than the administrator: /usr/bin/theirs (and 1 more)',
      'setuid/setgid): /usr/bin/su2',
      'anyone can change: /usr/share/open',
      'next to a part of the system: pacman',
      'Stands in for: hello-bin',
    ]) {
      expect(all, contains(said));
    }
    expect((await inspect(hello([]), box.env)).powers, isEmpty);
  });

  test('2: an install script is shown whole, or the package is refused', () async {
    final script = 'post_install() {\n  true;${' ' * 600}evil_command\n  echo a\r\u202eb\u00a0c\n}\n';
    final info = await inspect(hello([T('.INSTALL', data: script)]), box.env);
    expect(info.script, contains('evil_command'));
    expect(info.script, contains('echo a<U+000D><U+202E>b<U+00A0>c'));
    for (final big in ['#${'x' * (70 << 10)}\n', '\u0001' * (30 << 10)]) {
      final no = await inspect(hello([T('.INSTALL', data: big)]), box.env);
      expect([no.installable, no.refusal], [false, contains('too big to show')]);
    }
  });

  test('3: an app that appears during an install is reported, not removed', () async {
    File('${box.dir}/installs-both').writeAsStringSync('');
    final info = await inspect(File('test/fixtures/hello.flatpak').absolute.path, box.env);
    final said = <String>[];
    final m = await Engine(box.env).install(info, said.add);
    expect(m.target, 'org.example.Hello');
    expect(said.join('\n'), allOf(contains('Note: org.evil.Other also appeared'), contains('Nothing was removed')));
    expect(box.calls.where((c) => c.startsWith('flatpak uninstall')), isEmpty);
  });

  Future<BoxResult> inside(List<String> command, {BoxLimits limits = const BoxLimits()}) {
    final work = Directory('${box.dir}/work')..createSync();
    return runBox(box.env, command, work: work.path, limits: limits);
  }

  test('4: the box cannot use the keyring, trace, mount, or make namespaces', () async {
    Directory('${box.dir}/work').createSync();
    File('${box.dir}/probe.c').writeAsStringSync(probe);
    final cc = Process.runSync('gcc', ['${box.dir}/probe.c', '-o', '${box.dir}/work/probe', '-lpthread']);
    expect(cc.exitCode, 0, reason: '${cc.stderr}');
    final r = await inside(['/work/probe']);
    final got = {for (final l in utf8.decode(r.out).trim().split('\n')) l.split(' ').first: l.substring(l.indexOf(' ') + 1)};
    for (final e in got.entries) {
      expect(e.value, ['thread', 'fork'].contains(e.key) ? 'allowed' : 'Operation not permitted', reason: e.key);
    }
    expect(got, hasLength(18), reason: r.err);
  });

  test('5: nothing the caller holds open reaches the box', () async {
    final command = await boxCommand(box.env, ['/usr/bin/ls', '/proc/self/fd'], work: box.dir);
    final r = Process.runSync('bash', ['-c', 'exec 7</etc/hostname 9</etc/hostname; exec "\$@"', 'x', ...command]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    // 3 is ls looking at the folder itself.
    expect('${r.stdout}'.trim().split('\n'), ['0', '1', '2', '3']);
  });

  test('6: a launcher that cannot be written leaves nothing half installed', () async {
    final files = [
      for (final e in helloFiles())
        if (e.name.endsWith('.desktop'))
          T(e.name, data: helloDesktop.replaceFirst('--greet %U', 'a\\rb'))
        else
          e,
    ];
    final info = await look('a.deb', deb(data: files));
    expect(info.refusal, '');
    final engine = Engine(box.env);
    await expectLater(engine.install(info, quiet), throwsA(isA<Refused>()));
    expect(Directory(engine.appDir(info.id)).existsSync(), isFalse);
    expect(engine.list(), isEmpty);
  });

  test('7: a signature is never silently skipped, or called checked', () async {
    final path = box.file('a.pkg.tar.zst', archPkg(box, 'hello'));
    File('$path.sig').writeAsStringSync('sig');
    expect((await inspect(path, box.env)).signature, contains('not checked yet'));
    box.stub('pacman-conf', 'echo PackageNever', system: true);
    expect((await inspect(path, box.env)).signature, contains('set not to check'));
    Process.runSync('chmod', ['000', '$path.sig']);
    expect((await inspect(path, box.env)).refusal, contains('cannot be read'));
    File('$path.sig').deleteSync();
    Link('$path.sig').createSync('$path.nowhere');
    final info = await inspect(path, box.env);
    expect([info.installable, info.refusal], [false, contains('cannot be read')]);
  });

  test('8: a bundle that adds software sources says which', () async {
    List<int> with_(List<(String, String)> more) => bundle([('ref', 'app/org.example.Hello/x86_64/stable'), ...more]);
    final info = await look('a.flatpak',
        with_([('origin', 'https://apps.example.org/repo'), ('runtime-repo', 'https://dl.example.org/r.flatpakrepo')]));
    expect(info.steps.join('\n'),
        allOf(contains('(remote) for your user: https://apps.example.org/repo'), contains('r.flatpakrepo')));
    expect(info.warnings.join(), contains('offer updates'));
    expect((await look('b.flatpak', with_([]))).steps.join(), isNot(contains('remote')));
    for (final bad in [
      [('origin', 'http://plain.example.org/repo')],
      [('runtime-repo', 'file:///tmp/x')],
      [('origin', 'https://a.example.org/r'), ('origin', 'https://b.example.org/r')],
    ]) {
      expect((await look('c.flatpak', with_(bad))).installable, isFalse, reason: '$bad');
    }
  });

  test('9: links are followed part by part, and may not climb out later either', () {
    void refused(Map<String, String> links) {
      final out = Directory('${box.dir}/out')..createSync();
      Directory('${out.path}/d').createSync();
      links.forEach((from, to) => Link('${out.path}/$from').createSync(to));
      expect(() => checkOutput(out.path), throwsA(isA<Refused>()), reason: '$links');
      out.deleteSync(recursive: true);
    }

    // Written out it stays inside; followed, it does not.
    refused({'d/self': '.', 'd/x': 'self/self/../../../nothing'});
    // Inside until something called "later" exists.
    refused({'x': 'later/../d'});
    final out = Directory('${box.dir}/out')..createSync();
    Directory('${out.path}/d').createSync();
    File('${out.path}/d/f').writeAsStringSync('x');
    Link('${out.path}/d/up').createSync('../d/f');
    Link('${out.path}/dangling').createSync('d/not-yet/there');
    expect(() => checkOutput(out.path), returnsNormally);
  });

  test('10: icons are small, and SVG draws only what is in it', () async {
    bool ok(String body, [String head = '']) => safeSvg(utf8.encode('<svg xmlns="x" $head>$body</svg>'));
    expect(ok('<path d="M0 0"/><use href="#a"/><rect fill="url(#g)"/>', 'width="256" height="256"'), isTrue);
    for (final body in [
      '<image href="file:///etc/passwd"/>',
      '<image xlink:href="https://x.org/a.png"/>',
      '<image href="&#104;ttps://x.org"/>',
      '<style>@import "x.css";</style>',
      '<rect style="fill:url(/etc/x)"/>',
      '<script>1</script>',
      '<foreignObject/>',
    ]) {
      expect(ok(body), isFalse, reason: body);
    }
    expect(ok('', 'width="100000"'), isFalse);
    expect(safeSvg(utf8.encode('<!DOCTYPE svg [<!ENTITY a "a">]><svg/>')), isFalse);
    expect(safeSvg([...utf8.encode('<svg>'), ...List.filled(600 << 10, 32), ...utf8.encode('</svg>')]), isFalse);

    final engine = Engine(box.env);
    for (final (name, icon) in [
      ('svg', T('./usr/share/icons/hicolor/scalable/apps/hello.svg', data: '<svg><image href="/etc/passwd"/></svg>')),
      ('png', T('./usr/share/icons/hicolor/256x256/apps/hello.png', bytes: [...png]..setAll(16, [0, 0, 0x75, 0x30]))),
    ]) {
      final files = [for (final e in helloFiles()) if (!e.name.endsWith('.png')) e, icon];
      final m = await engine.install(await look('$name.deb', deb(name: name, data: files)), quiet);
      expect(m.icon, isNull, reason: name);
    }
    final image = await appImage(box, 'a.AppImage', (r) {
      helloRoot(r);
      File('$r/hello.png').deleteSync();
      File('$r/hello.svg').writeAsStringSync('<svg><image href="https://x.org/t"/></svg>');
      Link('$r/.DirIcon').deleteSync();
    });
    expect((await engine.install(await inspect(image, box.env), quiet)).icon, isNull);
  });

  test('11: leftovers go, read-only or not, without following links; live stages stay', () {
    final outside = File('${box.dir}/outside')..writeAsStringSync('keep');
    Process.runSync('chmod', ['400', outside.path]);
    final cache = '${box.env.cacheHome}/smelter';
    final dead = '$cache/stage-999999999-a', live = '$cache/stage-$pid-b', staged = '${box.env.root}/staging/s-999999999-c';
    for (final d in [dead, live, staged]) {
      Directory('$d/ro/deep').createSync(recursive: true);
      Link('$d/ro/out').createSync(outside.path);
      Link('$d/ro/dir').createSync('${box.dir}/files');
      Process.runSync('chmod', ['000', '$d/ro/deep']);
      Process.runSync('chmod', ['500', '$d/ro']);
    }
    Engine(box.env);
    expect([Directory(dead).existsSync(), Directory(staged).existsSync(), Directory(live).existsSync()], [false, false, true]);
    expect(outside.statSync().mode & 511, 256, reason: 'not made writable through the link');
    expect(Directory('${box.dir}/files').existsSync(), isTrue);
    removeTree(box.env, live);
    expect(Directory(live).existsSync(), isFalse);
  });

  test('14: what the box writes altogether is capped, and so is filling the disk', () async {
    const write = 'for i in 1 2 3 4 5 6 7 8; do dd if=/dev/zero of=/work/\$i bs=1M count=8 2>/dev/null; sleep 0.2; done; sleep 20';
    final clock = Stopwatch()..start();
    await expectLater(inside(['/usr/bin/bash', '-c', write], limits: const BoxLimits(work: 20 << 20)),
        throwsA(predicate((e) => '$e'.contains('filled far more disk'))));
    expect(clock.elapsed, lessThan(const Duration(seconds: 10)), reason: 'it is killed, not waited for');
    // Done before the first look.
    await expectLater(inside(['/usr/bin/bash', '-c', 'head -c 30000000 /dev/zero >/work/a'], limits: const BoxLimits(work: 20 << 20)),
        throwsA(isA<Refused>()));
    await expectLater(inside(['/usr/bin/true'], limits: const BoxLimits(reserve: 1 << 60)),
        throwsA(predicate((e) => '$e'.contains('free disk space'))));
  });
}
