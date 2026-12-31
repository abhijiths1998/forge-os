import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'publisher.dart';

class Home extends StatelessWidget {
  const Home({super.key, required this.publisher, required this.palette});
  final Publisher publisher;
  final ForgePalette palette;

  ForgePalette get p => palette;
  TextStyle get _small => TextStyle(fontSize: 12.5, color: p.dimText);
  TextStyle get _body => TextStyle(fontSize: 13.5, color: p.text);
  TextStyle get _strong => TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.text);

  @override
  Widget build(BuildContext context) => Material(
    color: p.window,
    child: ListenableBuilder(
      listenable: publisher,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WindowBar(palette: p),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _content()),
            ),
          ),
        ],
      ),
    ),
  );

  List<Widget> _content() {
    final s = publisher;
    final commit = s.text('commit');
    final busy = s.working != null;
    final (label, action) = switch (s.step) {
      Next.build => (s.text('build') == 'failed' ? 'Build again and publish' : 'Build and publish', s.all),
      Next.building => ('Publish when it is built', s.all),
      Next.publish => ('Publish', s.publish),
      Next.done => ('Published', null),
      _ => ('Publish', null),
    };
    final note = switch (s.step) {
      Next.setUp => 'Not set up yet. In a terminal: utils/publish.sh setup',
      Next.done => 'Forge ${s.version} is already out. For the next one, add docs/releases/VERSION.txt.',
      Next.build =>
        '${s.text('message')} GitHub builds and tests it, which takes about half an hour. Then this computer asks '
            'for your password, signs and uploads. Keep this window open.',
      Next.publish => 'It asks for this computer\'s password, then signs and uploads.',
      _ => s.text('message'),
    };
    return [
      Text('Publish Forge', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text)),
      const SizedBox(height: 4),
      Text('GitHub builds and tests; this computer checks and signs.', style: _small),
      const SizedBox(height: 16),
      GlassCard(
        palette: p,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Version', style: _strong),
                const SizedBox(width: 12),
                if (s.versions.contains(s.version))
                  DropdownButton<String>(
                    value: s.version,
                    underline: const SizedBox.shrink(),
                    items: [for (final v in s.versions) DropdownMenuItem(value: v, child: Text(v, style: _body))],
                    onChanged: busy ? null : (v) => s.choose(v!),
                  )
                else
                  Text(s.version ?? 'none', style: _body),
                const Spacer(),
                if (commit.length >= 12) Text('${s.text('branch')}  ${commit.substring(0, 12)}', style: _small),
              ],
            ),
            const SizedBox(height: 8),
            Text(s.status == null ? 'Looking...' : note, key: const ValueKey('state'), style: _body),
            if (s.flag('dirty')) ...[
              const SizedBox(height: 6),
              Text('Changes you have not committed are not in it.', style: TextStyle(fontSize: 12.5, color: p.negative)),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                PillButton(palette: p, label: label, filled: true, onTap: busy || action == null ? null : () => action()),
                const SizedBox(width: 10),
                PillButton(palette: p, label: 'Look again', onTap: busy ? null : () => s.refresh()),
              ],
            ),
            if (busy) ...[
              const SizedBox(height: 14),
              LinearProgressIndicator(value: s.part, color: p.accent, backgroundColor: p.hover),
              const SizedBox(height: 6),
              Text(s.progress.isEmpty ? '${s.working}...' : s.progress, key: const ValueKey('progress'), style: _small),
              // It counts on while one big file is under way: slow, not stuck.
              Text('This step: ${s.since.inMinutes}:${'${s.since.inSeconds % 60}'.padLeft(2, '0')}', style: _small),
            ],
            if (s.error != null) ...[
              const SizedBox(height: 14),
              SelectableText(s.error!, key: const ValueKey('error'), style: TextStyle(fontSize: 13, color: p.negative)),
            ],
          ],
        ),
      ),
      SectionLabel('What users will read', palette: p),
      GlassCard(
        palette: p,
        child: Text(
          s.text('notes').isEmpty ? 'No docs/releases/${s.version ?? 'VERSION'}.txt in this commit.' : s.text('notes').trim(),
          style: _body,
        ),
      ),
      // Read this before publishing: it is what gets signed.
      SectionLabel(
        s.text('since').isEmpty ? 'Commits' : 'Commits ${s.text('since')}',
        palette: p,
      ),
      GlassCard(
        palette: p,
        child: SelectableText(
          s.text('since').isEmpty
              ? 'Nothing to compare with. Read the history yourself before publishing.'
              : s.text('changes').isEmpty ? 'None.' : s.text('changes'),
          style: _small,
        ),
      ),
      if (s.log.isNotEmpty) ...[
        SectionLabel('Details', palette: p),
        GlassCard(palette: p, child: SelectableText(s.log.join('\n'), style: _small)),
      ],
    ];
  }
}
