// Reading forge-thermal and asking it for limits. The helper and pkexec are
// played by the test: no clock, fan or firmware limit is touched.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:quench/backend.dart';
import 'package:quench/main.dart';

import 'theme.dart';

final calls = <List<String>>[];

Thermal fake({String status = '', String list = '', int exit = 0, String stderr = ''}) {
  calls.clear();
  return Thermal(run: (cmd, args) async {
    calls.add([cmd, ...args]);
    if (cmd == 'pkexec') return ProcessResult(0, exit, '', stderr);
    return ProcessResult(0, 0, args.first == 'status' ? status : list, '');
  });
}

const status = '''
profile=custom
cpu_temp_c=91
gpu_name=NVIDIA GeForce RTX 3050 6GB Laptop GPU
gpu_temp_c=55
cpu_clock_khz=3600000
cpu_cap_khz=4000000
cpu_max_khz=4500000
gpu_clock_mhz=1500
gpu_max_mhz=2100
gpu_power_w=42.5
fan_rpm=2400
platform_profile=balanced
fw_cpu_temp_limit=95 75 100 100
fw_gpu_temp_limit=87 75 87 87
fw_cpu_sustained_w=45 15 80 45
fw_cpu_boost_w=80 25 125 80
''';

/// The custom profile asks for more than the firmware or the sliders allow.
const list = 'balanced\t100\t100\tBalanced\tThe usual\t\n'
    'silent\t60\t60\tSilent\tQuiet and cool, with a very long description that goes on and on and on\tCPU_TEMP_LIMIT=80 GPU_TEMP_LIMIT=75 CPU_SUSTAINED_W=25\n'
    'custom\t10\t500\tCustom\tYour own limits\tCPU_TEMP_LIMIT=999 CPU_SUSTAINED_W=1\n';

void main() {
  group('reading', () {
    test('limits: four numbers in a sane order, else no limit', () {
      final l = Limit.parse('95 75 100 100')!;
      expect((l.current, l.min, l.max, l.fallback), (95, 75, 100, 100));
      for (final bad in [null, '', '1 2 3', 'a b c d', '50 100 50 50', '50 50 50 50']) {
        expect(Limit.parse(bad), isNull, reason: '$bad');
      }
    });

    test('status and profiles, with what is missing left missing', () async {
      final s = await fake(status: status).status();
      expect((s.profile, s.cpuTemp, s.cpuClockGhz, s.fanRpm, s.hasFirmware), ('custom', 91, 3.6, 2400, true));
      final none = await fake(status: 'cpu_temp_c=\ngarbage\n').status();
      expect((none.profile, none.cpuTemp, none.gpuTemp, none.fanRpm, none.hasFirmware), ('balanced', null, null, null, false));
      final p = await fake(list: '$list\nshort\tline\n').list();
      expect([for (final x in p) x.id], ['balanced', 'silent', 'custom']);
      expect((p[1].fw('CPU_TEMP_LIMIT'), p[1].needsFirmware, p[0].needsFirmware), (80, true, false));
    });
  });

  group('changing', () {
    test('goes through pkexec, one argument each', () async {
      final t = fake();
      expect(await t.apply('silent; reboot'), '');
      expect(calls.single, ['pkexec', helper, 'apply', 'silent; reboot']);
      await t.custom(80, 90, {'CPU_TEMP_LIMIT': 85});
      expect(calls.last, ['pkexec', helper, 'custom', '80', '90', 'CPU_TEMP_LIMIT=85']);
    });

    test('says why it failed', () async {
      expect(await fake(exit: 126).apply('x'), contains('permission'));
      expect(await fake(exit: 1, stderr: 'forge-thermal: no profile \'x\'\n').apply('x'), "no profile 'x'");
      expect(await fake(exit: 3).apply('x'), contains('3'));
    });
  });

  group('window', () {
    Future<void> show(WidgetTester tester, Size size, Thermal t) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ThermalApp(thermal: t));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('never asks for more than the sliders and the firmware allow', (tester) async {
      await show(tester, const Size(980, 760), fake(status: status, list: list));
      await tester.scrollUntilVisible(find.text('Apply custom'), 300, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('Apply custom'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Apply custom'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls.singleWhere((c) => c.first == 'pkexec').skip(2),
          ['custom', '30', '100', 'CPU_TEMP_LIMIT=100', 'GPU_TEMP_LIMIT=87', 'CPU_SUSTAINED_W=15', 'CPU_BOOST_W=80']);
      await tester.pumpWidget(const SizedBox());
    });

    for (final size in const [Size(760, 560), Size(980, 760)]) {
      for (final dark in [false, true]) {
        testWidgets('fits at ${size.width.toInt()}x${size.height.toInt()} ${dark ? 'dark' : 'light'}', (tester) async {
          useTheme(dark: dark);
          await show(tester, size, fake(status: status, list: list));
          expect(tester.takeException(), isNull);
          await tester.drag(find.byType(ListView), const Offset(0, -2000));
          await tester.pump(const Duration(milliseconds: 500));
          expect(tester.takeException(), isNull);
          expect(find.byType(ForgeSlider), findsWidgets);
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  });
}
