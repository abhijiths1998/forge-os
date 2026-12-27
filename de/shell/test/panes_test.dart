import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart' as bridge;
import 'package:hearth_shell/services/panes.dart';
import 'package:hearth_shell/services/recent.dart';
import 'package:hearth_shell/widgets/presence.dart';

void main() {
  late List<List<bridge.GlassPane>> sent;
  late List<int> seqs;
  setUp(() {
    Panes.reset();
    sent = [];
    seqs = [];
    Panes.sender = (seq, panes) async {
      seqs.add(seq);
      sent.add(panes);
    };
  });

  Widget host(bool there) => MaterialApp(
        home: Presence(
          items: [
            if (there)
              PresenceItem(
                'a',
                const Center(child: GlassSurface(id: PaneId.launcher, radius: 28, origin: Alignment.topCenter, child: SizedBox(width: 680, height: 100, child: Text('x')))),
              ),
          ],
          builder: (c) => Stack(children: c),
        ),
      );

  double opacity(WidgetTester t) => t.widget<Opacity>(find.byType(Opacity)).opacity;

  testWidgets('a panel is told, then painted, and lingers closed', (t) async {
    await t.pumpWidget(host(true));
    await t.pump();
    await t.pump();
    expect(sent.last.single.id, PaneId.launcher);
    expect(sent.last.single.open, isTrue);
    expect(sent.last.single.rect.w, 680);
    expect(sent.last.single.radius, 28);
    expect((sent.last.single.originX, sent.last.single.originY), (0.5, 0.0));
    expect(opacity(t), 1);

    // Dismissed: still there, closed, for the compositor to fade.
    await t.pumpWidget(host(false));
    await t.pump();
    await t.pump();
    expect(sent.last.single.open, isFalse);
    expect(find.text('x'), findsOneWidget);

    // Asked for again before it's gone: the same panel reopens.
    await t.pumpWidget(host(true));
    await t.pump();
    await t.pump();
    expect(sent.last.single.open, isTrue);

    await t.pumpWidget(host(false));
    await t.pump(linger + const Duration(milliseconds: 20));
    await t.pump();
    expect(sent.last, isEmpty);
    expect(find.text('x'), findsNothing);
    expect(seqs, [for (var i = 1; i <= seqs.length; i++) i]);
  });

  testWidgets('nothing paints before the compositor has answered', (t) async {
    Panes.sender = (seq, panes) => Future<void>.delayed(const Duration(milliseconds: 1));
    await t.pumpWidget(host(true));
    expect(opacity(t), 0);
    await t.pump(const Duration(milliseconds: 1));
    await t.pump();
    expect(opacity(t), 1);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 5));
  });

  test('recently used files, newest first', () {
    final files = parseRecent('''
<xbel><bookmark href="file:///home/a/Docs/old.txt" modified="2026-01-01T10:00:00Z"></bookmark>
<bookmark href="file:///home/a/Docs/My%20notes.md" added="x" modified="2026-03-01T10:00:00Z"></bookmark>
<bookmark href="https://example.org/" modified="2026-04-01T10:00:00Z"></bookmark></xbel>''');
    expect([for (final f in files) f.name], ['My notes.md', 'old.txt']);
    expect(files.first.folder, 'Docs');
    expect(files.first.describe(files.first.modified.add(const Duration(days: 1))), 'Docs, edited yesterday');
  });
}
