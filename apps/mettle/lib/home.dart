// The one window: what is happening, the models on offer (the suggested one
// first), the installed ones, and what is loaded right now.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'library.dart';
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
              child: CustomScrollView(
                primary: true,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    sliver: SliverToBoxAdapter(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _body(context)),
                    ),
                  ),
                  if (mettle.check != null && mettle.library.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      sliver: LibraryTable(mettle: mettle, palette: p),
                    ),
                  const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
                ],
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
        SectionLabel('Models', palette: p),
        ..._models(context),
        if (mettle.installed.isNotEmpty) ...[
          SectionLabel('On this computer', palette: p),
          for (final id in [...mettle.offered, ...mettle.installed.keys.where((k) => !mettle.offered.contains(k))])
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
    final id = s['choice'] as String? ?? 'none';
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

// --- the models on offer ----------------------------------------------------

  Widget _badge(String text, {bool strong = false}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: strong ? p.accent : p.hover, borderRadius: BorderRadius.circular(20)),
    child: Text(
      text,
      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: strong ? p.onAccent : p.text),
    ),
  );

  List<Widget> _models(BuildContext context) => [
    for (final id in mettle.offered) Padding(padding: const EdgeInsets.only(bottom: 12), child: _model(context, id)),
    Padding(padding: const EdgeInsets.only(bottom: 12), child: _noModel()),
  ];

  /// How it would run on this computer, in words; null when nobody could say.
  String? _runs(String id) {
    final best = (mettle.fits[id]?['at_best'] as Map?)?.cast<String, dynamic>();
    if (best == null) return null;
    final where = switch (best['run']) {
      'card' => 'on the graphics card',
      'shared' => 'on the graphics card and in memory',
      'processor' => 'on the processor',
      _ => null,
    };
    final speed = (best['tokens_per_second'] as num?)?.round() ?? 0;
    final word = switch (best['fit']) {
      'runs-fast' => 'Runs fast on this computer',
      'runs-well' => 'Runs well on this computer',
      'runs-slowly' => 'Runs slowly on this computer',
      'too-big' => 'Too big for this computer',
      _ => null,
    };
    if (word == null) return null;
    return where == null ? word : '$word: $where, about $speed tokens a second (an estimate)';
  }

  Widget _card({
    required List<Widget> text,
    required Widget action,
    required bool selected,
  }) => GlassCard(
    palette: p,
    selected: selected,
    child: LayoutBuilder(
      builder: (context, box) {
        final words = Column(crossAxisAlignment: CrossAxisAlignment.start, children: text);
        return box.maxWidth < 560
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [words, const SizedBox(height: 12), action])
            : Row(
                children: [
                  Expanded(child: words),
                  const SizedBox(width: 16),
                  action,
                ],
              );
      },
    ),
  );

  Widget _model(BuildContext context, String id) {
    final c = mettle.choice(id);
    final inUse = mettle.active == id;
    final installed = (mettle.installed[id] as Map?)?.cast<String, dynamic>();
    final usable = installed != null && installed['connected'] != false && installed['missing'] != true;
    final waiting = mettle.working || mettle.phase == 'paused' || mettle.phase == 'failed';
    final downloading = waiting && mettle.status?['choice'] == id;
    final suggested = mettle.suggested == id;
    final best = (mettle.fits[id]?['at_best'] as Map?)?['fit'];
    final tooBig = best == 'too-big';
    // It fits this computer, but not beside what is open now.
    final noRoomNow = !tooBig && (mettle.fits[id]?['now'] as Map?)?['fit'] == 'too-big';
    final runs = _runs(id);

    final Widget action = inUse
        ? const SizedBox.shrink()
        : installed != null
        ? PillButton(
            palette: p,
            label: 'Use ${c['name']}',
            filled: usable,
            onTap: mettle.working || !usable ? null : () => mettle.ask(['switch', id]),
          )
        : PillButton(
            palette: p,
            label: downloading ? 'On its way' : (tooBig ? 'Too big' : 'Download'),
            icon: downloading || tooBig ? null : Icons.download_rounded,
            filled: suggested && !waiting,
            onTap: waiting || tooBig ? null : () => getModel(context, mettle, p, id),
          );

    return _card(
      selected: inUse,
      action: action,
      text: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${c['name']}',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.text),
            ),
            if (inUse) _badge('In use', strong: true),
            if (suggested) _badge('Suggested for this computer'),
            if (installed != null && !inUse) _badge('Downloaded'),
            if (c['untested'] == true) _badge('Not tested by Forge'),
          ],
        ),
        const SizedBox(height: 6),
        Text('${c['does'] ?? ''}', style: TextStyle(fontSize: 13.5, color: p.text)),
        if (runs != null) ...[
          const SizedBox(height: 6),
          Text(
            runs,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tooBig ? p.negative : p.text),
          ),
        ],
        if (noRoomNow && installed == null)
          Text('Not enough memory is free right now: close some programs before using it.', style: _small),
        if (c['note'] != null) ...[const SizedBox(height: 4), Text('${c['note']}', style: _small)],
        const SizedBox(height: 4),
        Text(
          [
            installed == null ? '${gb((c['download'] as num?) ?? 0)} download' : '${gb(installed['bytes'] as num)} on disk',
            if (c['license'] != null) '${c['license']} licence',
            if (c['credit'] != null) '${c['credit']}',
          ].join(' · '),
          style: _small,
        ),
      ],
    );
  }

  Widget _noModel() {
    final inUse = mettle.active == 'none';
    // Only said when the fit is known: silence is not "nothing fits".
    final nothing = mettle.fits.isNotEmpty && mettle.suggested == null;
    final slow = mettle.offered.any((id) => mettle.fits[id]?['at_best']?['fit'] == 'runs-slowly');
    return _card(
      selected: inUse,
      action: inUse
          ? const SizedBox.shrink()
          : PillButton(
              palette: p,
              label: 'Use no model',
              onTap: mettle.working ? null : () => mettle.ask(['switch', 'none']),
            ),
      text: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'No model',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: p.text),
            ),
            if (inUse) _badge('In use', strong: true),
          ],
        ),
        const SizedBox(height: 6),
        Text('Basic commands only. Nothing to download.', style: TextStyle(fontSize: 13.5, color: p.text)),
        if (nothing) ...[
          const SizedBox(height: 4),
          Text(
            'No model in this list runs well on this computer.'
            '${slow ? ' You can still download one that runs slowly.' : ''}',
            style: _small,
          ),
        ],
      ],
    );
  }

  // --- installed -------------------------------------------------------------

  Widget _installed(BuildContext context, String id) {
    final m = (mettle.installed[id] as Map).cast<String, dynamic>();
    final missing = m['missing'] == true;
    final connected = m['connected'] != false && !missing;
    final idle = (mettle.status?['idle_minutes']?[isOld(id) ? id : 'model'] as num?)?.toInt() ?? 10;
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
                if (!mettle.offered.contains(id) && mettle.active == id) ...[_badge('In use', strong: true), const SizedBox(width: 10)],
                Text(gb(m['bytes'] as num), style: _small),
              ],
            ),
            const SizedBox(height: 4),
            Text(short('${m['root']}'), style: _small),
            if (missing)
              Text('Its files are gone. Remove it, then get it again.', style: TextStyle(fontSize: 12.5, color: p.negative))
            else if (!connected)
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
                // Those with no card above are picked here.
                if (!mettle.offered.contains(id) && mettle.active != id)
                  PillButton(
                    palette: p,
                    label: 'Use ${m['name']}',
                    filled: connected,
                    onTap: free && connected ? () => mettle.ask(['switch', id]) : null,
                  ),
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
                // In one piece, so that a narrow row moves all of it down.
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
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
    // llama.cpp's is 'model' to Striker, which says its name beside it.
    String of(Object? model) => model == 'model' ? '${e?['model_name'] ?? 'The model'}' : mettle.name('${model ?? 'none'}');
    final model = e?['model'];
    String headline;
    if (e == null) {
      headline = 'Striker can\'t say whether a model is loaded.';
    } else if (state == 'loading') {
      headline = 'Loading ${of(model)}, ${e['loading_seconds'] ?? 0} s';
    } else if (state == 'ready') {
      headline = '${of(model)} is loaded';
    } else {
      headline = 'No model is loaded. It starts when you ask for something.';
    }
    final memory = e?['engine_memory_bytes'] as num?;
    final left = e?['idle_left_seconds'] as num?;
    final place = switch (e?['place']) {
      'card' => 'on the graphics card',
      'shared' => 'on the graphics card and in memory',
      'processor' => 'on the processor',
      _ => null,
    };
    final facts = [
      if (loaded && place != null) 'Runs $place',
      if (loaded && memory != null) '${place == null ? 'Using' : 'using'} ${gb(memory)} of memory',
      if (state == 'ready' && left != null) 'stops in ${(left / 60).ceil()} min if unused',
    ].join(', ');
    final test = mettle.testable;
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
                onTap: e == null || mettle.testing || test == null ? null : () => mettle.testSpeed(test),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
