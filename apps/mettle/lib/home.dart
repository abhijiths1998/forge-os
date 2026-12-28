// The one window: what is happening, the three choices, the installed models,
// and what is loaded right now.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'mettle.dart';
import 'places.dart';

class Home extends StatelessWidget {
  const Home({super.key, required this.mettle, required this.palette});
  final Mettle mettle;
  final ForgePalette palette;

  ForgePalette get p => palette;

  TextStyle get _small => TextStyle(fontSize: 12.5, color: p.dimText);
  TextStyle get _strong => TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.text);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: p.window,
      child: ListenableBuilder(
        listenable: mettle,
        builder: (context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            WindowBar(palette: p),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _body(context)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context) {
    return [
      Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Mettle',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text),
                ),
                const SizedBox(height: 4),
                Text('The AI assistant\'s model. It runs only on this computer; no account.', style: _small),
              ],
            ),
          ),
          PillButton(
            palette: p,
            label: 'Talk to it',
            filled: mettle.installed.isNotEmpty,
            icon: Icons.chat_bubble_outline,
            onTap: () async {
              if (!await mettle.programs.open('striker') && context.mounted) {
                ScaffoldMessenger.maybeOf(context)
                    ?.showSnackBar(const SnackBar(content: Text('Striker isn\'t installed.')));
              }
            },
          ),
        ],
      ),
      const SizedBox(height: 16),
      if (mettle.broken != null) _note(mettle.broken!, error: true),
      if (mettle.check == null && mettle.broken == null) Text('Looking at this computer...', style: _small),
      if (mettle.check != null) ...[
        _job(context),
        if (mettle.message != null) _note(mettle.message!, error: mettle.messageIsError),
        _choices(context),
        if (mettle.installed.isNotEmpty) ...[
          SectionLabel('On this computer', palette: p),
          for (final id in sizes)
            if (mettle.installed[id] != null) _installed(context, id),
          SectionLabel('Right now', palette: p),
          _now(context),
        ],
      ],
    ];
  }

  Widget _note(String text, {bool error = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(text, style: TextStyle(fontSize: 13, color: error ? p.negative : p.text)),
  );

  // --- the job ---------------------------------------------------------------

  Widget _job(BuildContext context) {
    final s = mettle.status ?? const {};
    final phase = mettle.phase;
    if (phase == 'none' || phase == 'removed') return const SizedBox.shrink();
    final id = s['choice'] as String? ?? 'medium';
    final name = mettle.name(id);
    final kind = s['kind'];
    if (phase == 'done') {
      final said =
          s['note'] as String? ??
          switch (kind) {
            'verify' => 'The files of $name are all right.',
            'move' => '$name has been moved.',
            _ => '$name is ready.',
          };
      return _note(said);
    }
    final done = (s['done'] as num?) ?? 0, total = (s['total'] as num?) ?? 0;
    final rate = (s['rate'] as num?) ?? 0;
    final title = switch (phase) {
      'queued' => 'Starting...',
      'downloading' => 'Downloading $name',
      'copying' => 'Copying $name',
      'verifying' => 'Checking $name',
      'engine' => 'Setting up the engine for $name',
      'paused' => '$name: paused',
      _ => '$name: stopped',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: GlassCard(
        palette: p,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: _strong),
            if (phase == 'failed' && s['error'] != null) ...[
              const SizedBox(height: 4),
              Text('${s['error']}', style: TextStyle(fontSize: 13, color: p.negative)),
            ],
            if (total > 0 && phase != 'engine') ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (done / total).clamp(0, 1).toDouble(),
                  minHeight: 8,
                  color: p.accent,
                  backgroundColor: p.hover,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${gb(done)} of ${gb(total)}'
                '${mettle.working && rate > 0 ? ', ${gb(rate)} a second' : ''}'
                '${s['file'] != null ? ' — ${s['file']}' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _small,
              ),
            ],
            const SizedBox(height: 10),
            Text('This goes on if you close the window.', style: _small),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (mettle.working)
                  PillButton(palette: p, label: 'Pause', onTap: () => mettle.ask(['pause'], quiet: true))
                else
                  PillButton(
                    palette: p,
                    label: 'Resume',
                    filled: true,
                    onTap: () => mettle.ask(['resume'], quiet: true),
                  ),
                PillButton(palette: p, label: 'Cancel', onTap: () => mettle.ask(['cancel'], quiet: true)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // --- the three choices -----------------------------------------------------

  Widget _choices(BuildContext context) {
    const ids = ['none', ...sizes];
    return LayoutBuilder(
      builder: (context, box) => box.maxWidth < 720
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final id in ids)
                  Padding(padding: const EdgeInsets.only(bottom: 12), child: _choice(context, id, level: false)),
              ],
            )
          // Side by side, their buttons on one line.
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, id) in ids.indexed) ...[
                    if (i > 0) const SizedBox(width: 12),
                    Expanded(child: _choice(context, id, level: true)),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _badge(String text, {bool strong = false}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: strong ? p.accent : p.hover, borderRadius: BorderRadius.circular(20)),
    child: Text(
      text,
      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: strong ? p.onAccent : p.text),
    ),
  );

  Widget _choice(BuildContext context, String id, {required bool level}) {
    final c = mettle.choice(id);
    final none = id == 'none';
    final inUse = none ? mettle.active == 'none' : mettle.active == id;
    final here = !none && mettle.installed[id] != null;
    final offered = none || c['offered'] == true;
    final download = (c['download'] as num?) ?? 0;
    final waiting = mettle.working || mettle.phase == 'paused' || mettle.phase == 'failed';
    final downloading = waiting && mettle.status?['choice'] == id;
    final suited = mettle.check?['suited'] == id;

    final String size = none
        ? 'Nothing to download'
        : here
        ? '${gb(mettle.installed[id]['bytes'] as num)} on disk'
        : '${gb(download)} to download, needs ${gb((c['space'] as num?) ?? 0)}';

    final connected = here && mettle.installed[id]['connected'] != false;
    // The one in use has its badge; a button for it would do nothing.
    final Widget action = inUse
        ? const SizedBox(height: 36)
        : none
        ? PillButton(
            palette: p,
            label: 'Use no model',
            onTap: mettle.working ? null : () => mettle.ask(['switch', 'none']),
          )
        : here
        ? PillButton(
            palette: p,
            label: 'Use ${id == 'medium' ? 'Medium' : 'Large'}',
            filled: connected,
            onTap: mettle.working || !connected ? null : () => mettle.ask(['switch', id]),
          )
        : PillButton(
            palette: p,
            label: downloading ? 'On its way' : (offered ? 'Get' : 'Not for this computer'),
            filled: offered && !downloading && suited,
            onTap: offered && !waiting ? () => getModel(context, mettle, p, id) : null,
          );

    return GlassCard(
      palette: p,
      selected: inUse,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            none ? 'No model' : (id == 'medium' ? 'Medium' : 'Large'),
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: p.text),
          ),
          Text(none ? 'Instant rules, no AI' : '${c['name'] ?? ''}', style: _small),
          const SizedBox(height: 10),
          // Side by side the row is kept when empty, so the text lines up.
          if (level || suited || inUse) ...[
            SizedBox(
              height: level ? 26 : null,
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (inUse) _badge('In use', strong: true),
                  if (suited) _badge(inUse ? 'Suited' : 'Suited to this computer'),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          Text('${c['does'] ?? (none ? 'Basic commands only.' : '')}', style: TextStyle(fontSize: 13.5, color: p.text)),
          const SizedBox(height: 6),
          Text(size, style: _small),
          if (c['reason'] != null) ...[
            const SizedBox(height: 6),
            Text(
              '${c['reason']}',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.text),
            ),
          ],
          if (c['credit'] != null) ...[const SizedBox(height: 6), Text('${c['credit']}', style: _small)],
          if (level) const Spacer(),
          const SizedBox(height: 14),
          action,
        ],
      ),
    );
  }

  // --- installed -------------------------------------------------------------

  Widget _installed(BuildContext context, String id) {
    final m = (mettle.installed[id] as Map).cast<String, dynamic>();
    final connected = m['connected'] != false;
    final idle = (mettle.status?['idle_minutes']?[id] as num?)?.toInt() ?? 10;
    final free = !mettle.working;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GlassCard(
        palette: p,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('${m['name']}', style: _strong)),
                Text(gb(m['bytes'] as num), style: _small),
              ],
            ),
            const SizedBox(height: 4),
            Text(short('${m['root']}'), style: _small),
            if (!connected)
              Text('Its drive isn\'t connected.', style: TextStyle(fontSize: 12.5, color: p.negative))
            else if (m['external'] == true)
              Text('On a drive that can be unplugged.', style: _small),
            if (m['own'] == true) Text('Your own files: Mettle never deletes them.', style: _small),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                PillButton(
                  palette: p,
                  label: 'Move to another drive',
                  onTap: free && connected ? () => moveModel(context, mettle, p, id) : null,
                ),
                PillButton(
                  palette: p,
                  label: 'Check files',
                  onTap: free && connected ? () => mettle.ask(['verify', id], quiet: true) : null,
                ),
                PillButton(palette: p, label: 'Remove', onTap: free ? () => removeModel(context, mettle, p, id) : null),
                const SizedBox(width: 8),
                Text('Stops after', style: _small),
                Segmented<int>(
                  palette: p,
                  options: {
                    for (final v in {5, 10, 30, 60, idle}.toList()..sort()) v: '$v min',
                  },
                  value: idle,
                  onChanged: (v) => mettle.ask(['idle', id, '$v'], quiet: true),
                ),
                Text('unused', style: _small),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // --- right now -------------------------------------------------------------

  Widget _now(BuildContext context) {
    final e = mettle.engine;
    final state = e?['state'];
    final loaded = state == 'ready' || state == 'loading';
    final model = e?['model'] as String?;
    String headline;
    if (e == null) {
      headline = 'Striker can\'t say whether a model is loaded.';
    } else if (state == 'loading') {
      headline = 'Loading ${mettle.name(model ?? '')}, ${e['loading_seconds'] ?? 0} s';
    } else if (state == 'ready') {
      headline = '${mettle.name(model ?? '')} is loaded';
    } else {
      headline = 'No model is loaded. It starts when you ask for something.';
    }
    final memory = e?['engine_memory_bytes'] as num?;
    final left = e?['idle_left_seconds'] as num?;
    final facts = [
      if (loaded && memory != null) 'Using ${gb(memory)} of memory',
      if (state == 'ready' && left != null) 'stops in ${(left / 60).ceil()} min if unused',
    ].join(', ');
    final test = mettle.installed.containsKey(mettle.active) ? mettle.active! : mettle.installed.keys.first;
    return GlassCard(
      palette: p,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(headline, style: _strong),
          if (facts.isNotEmpty) Text(facts, style: _small),
          if (mettle.speed != null) ...[
            const SizedBox(height: 8),
            Text(mettle.speed!, style: TextStyle(fontSize: 13, color: p.text)),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              PillButton(palette: p, label: 'Stop', onTap: loaded || mettle.testing ? mettle.stop : null),
              PillButton(
                palette: p,
                label: mettle.testing ? 'Testing...' : 'Test speed',
                onTap: e == null || mettle.testing || mettle.installed[test]?['connected'] == false
                    ? null
                    : () => mettle.testSpeed(test),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
