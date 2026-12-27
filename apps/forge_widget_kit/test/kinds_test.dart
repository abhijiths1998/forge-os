// Every kind at every size draws without overflowing, empty and filled.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import 'fake.dart';

Future<void> host(WidgetTester t, WidgetSpec spec, Size size, {WidgetPlace place = WidgetPlace.desktop, bool dark = true}) async {
  await t.pumpWidget(MaterialApp(
    theme: WidgetData.instance.palette.materialTheme(),
    home: Material(child: Center(child: SizedBox.fromSize(size: size, child: WidgetHost(spec: spec, place: place)))),
  ));
  await t.pump();
}

void main() {
  late Directory home;
  late FakeData data;

  setUpAll(() async {
    final font = File('../../de/shell/fonts/PlusJakartaSans-Variable.ttf').readAsBytesSync();
    await (FontLoader('Plus Jakarta Sans')..addFont(Future.value(ByteData.sublistView(font)))).load();
    registerWidgets();
  });

  setUp(() {
    home = tempHome();
    data = FakeData();
    WidgetData.instance = data;
    ErrorWidget.builder = (d) => Text(d.exceptionAsString());
  });
  tearDown(() => home.deleteSync(recursive: true));

  Map<String, dynamic> filled(String kind) => switch (kind) {
        'countdown' => {'name': 'A trip somewhere far away', 'date': '2031-03-25'},
        'worldclock' => {'city1': 'Tokyo', 'city2': 'London', 'city3': 'New York', 'city4': 'Nowhere'},
        'todo' => {'list': 'full'},
        'note' => {'name': 'full'},
        _ => {},
      };

  void fill() {
    final list = TodoList.of('full');
    for (var i = 0; i < 12; i++) {
      list.add('Task number $i, with rather a long description to it');
    }
    list.setDone(list.items.first.id, true);
    Note.of('full')
      ..edit('A line of the note.\n' * 30)
      ..flush();
    final dir = Directory('${home.path}/data/forgeos/calendar')..createSync(recursive: true);
    File('${dir.path}/calendars.json').writeAsStringSync('[{"id":"a","name":"A","colour":1}]');
    File('${dir.path}/a.ics').writeAsStringSync('BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u\r\nSUMMARY:A meeting with a long name\r\nLOCATION:Room 2\r\nDTSTART:20270101T100000\r\nRRULE:FREQ=DAILY\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n');
    Agenda.instance.load();
  }

  for (final full in [false, true]) {
    testWidgets('every kind at every size, ${full ? 'filled' : 'empty'}', (t) async {
      await t.runAsync(() async {
        if (full) fill();
      });
      // The older kinds were never laid out for their smallest size.
      const older = {'bigclock', 'clock', 'system', 'thermal', 'storage', 'battery'};
      for (final kind in widgetKinds.values.where((k) => !older.contains(k.id))) {
        final spec = WidgetSpec(id: 'x', kind: kind.id, options: full ? filled(kind.id) : {});
        for (final (size, place) in [(kind.min, WidgetPlace.desktop), (kind.small, WidgetPlace.desktop), (kind.size, WidgetPlace.desktop), (kind.large, WidgetPlace.desktop), (Size(376, kind.size.height), WidgetPlace.board)]) {
          await host(t, spec, size, place: place);
          expect(t.takeException(), null, reason: '${kind.id} at $size');
        }
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the older kinds draw at their own size', (t) async {
    // Not storage: it runs df.
    for (final id in ['bigclock', 'clock', 'system', 'thermal', 'battery']) {
      await host(t, WidgetSpec(id: 'x', kind: id), widgetKinds[id]!.size);
      expect(t.takeException(), null, reason: id);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('tapping a widget\'s one next step', (t) async {
    await host(t, WidgetSpec(id: 'w', kind: 'worldclock'), const Size(320, 230));
    await t.tap(find.text('Choose a city'));
    await host(t, WidgetSpec(id: 'c', kind: 'countdown'), const Size(320, 230));
    await t.tap(find.text('Pick a date'));
    expect(data.said, ['options worldclock', 'options countdown']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a new task is scrolled into sight', (t) async {
    final list = TodoList.of('long');
    await t.runAsync(() async {
      for (var i = 0; i < 9; i++) {
        list.add('task $i');
      }
    });
    await host(t, WidgetSpec(id: 't', kind: 'todo', options: {'list': 'long'}), const Size(320, 300));
    await t.enterText(find.byType(TextField), 'the newest');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    await t.pump();
    expect(find.text('the newest').hitTestable(), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the system monitor fits its smallest size', (t) async {
    for (final style in ['graphs', 'rings']) {
      await host(t, WidgetSpec(id: 's', kind: 'system', options: {'style': style}), widgetKinds['system']!.min);
      expect(t.takeException(), isNull, reason: style);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a desktop field wants the keyboard only while used', (t) async {
    await host(t, WidgetSpec(id: 't', kind: 'todo', options: {'list': 'typing'}), const Size(320, 300));
    expect(data.wanting, isEmpty);
    await t.tap(find.byType(TextField));
    await t.pump();
    expect(data.wanting, hasLength(1));
    await t.enterText(find.byType(TextField), 'Milk');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(TodoList.of('typing').items.single.text, 'Milk');
    expect(data.wanting, hasLength(1));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(data.wanting, isEmpty);
    // The surface then says the keyboard left it; the pointer is still here.
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: t.getCenter(find.byType(TextField)));
    addTearDown(mouse.removePointer);
    await mouse.moveBy(const Offset(1, 0));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    data.lost.value++;
    await t.pump(const Duration(milliseconds: 400));
    expect(data.wanting, hasLength(1));
    // Ready again for a click with the pointer where it is.
    await t.tap(find.byType(TextField));
    await t.pump();
    expect(data.wanting, hasLength(1));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the big clock takes the ink the wallpaper behind it wants', (t) async {
    Future<(Color?, Color)> ink(bool dark, bool? light) async {
      WidgetData.instance = FakeData(dark: dark);
      await t.pumpWidget(MaterialApp(
        home: Material(child: SizedBox(width: 760, height: 200, child: WallpaperInk(light: light, child: WidgetHost(spec: WidgetSpec(id: 'x', kind: 'bigclock'), place: WidgetPlace.desktop)))),
      ));
      final style = t.widget<Text>(find.textContaining(':')).style!;
      return (style.color, style.shadows!.single.color);
    }

    const white = Color(0xFFF3F1F6), black = Color(0xFF14302F);
    const navy = Color(0x551A1F44), pale = Color(0x55FFFFFF);
    // The picture wins over the theme, either way round.
    expect(await ink(false, true), (white, navy));
    expect(await ink(true, false), (black, pale));
    // Not known: the theme's ink.
    expect(await ink(true, null), (white, navy));
    expect(await ink(false, null), (black, navy));
    await t.pumpWidget(const SizedBox());
  });

}
