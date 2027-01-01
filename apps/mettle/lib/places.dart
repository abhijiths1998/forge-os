// The dialogs: where a model goes (or comes from), and removing one.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'library.dart';
import 'mettle.dart';

Future<void> getModel(BuildContext context, Mettle mettle, ForgePalette p, String id) =>
    _placeDialog(context, mettle, p, id, false);

Future<void> moveModel(BuildContext context, Mettle mettle, ForgePalette p, String id) =>
    _placeDialog(context, mettle, p, id, true);

Future<void> _placeDialog(BuildContext context, Mettle mettle, ForgePalette p, String id, bool moving) async {
  // Taken now: the progress may push the row that was tapped out of the list.
  final page = Scrollable.maybeOf(context)?.position;
  // A model of the database is asked about only when it is wanted.
  final check = mettle.row(id) == null ? mettle.check : await mettle.measure(null, id);
  if (!context.mounted) return;
  final started = await showDialog<bool>(
    context: context,
    builder: (_) => PlaceDialog(mettle: mettle, palette: p, id: id, moving: moving, check: check),
  );
  // Its progress is at the top, out of sight of the table.
  if (started == true && page != null) {
    // The search field gets the focus back from the dialog, and would scroll
    // itself into view again.
    await WidgetsBinding.instance.endOfFrame;
    FocusManager.instance.primaryFocus?.unfocus();
    if (!page.hasPixels || !page.context.storageContext.mounted) return;
    await page.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }
}

/// A row of the database, opened.
Future<void> showModel(BuildContext context, Mettle mettle, ForgePalette p, Map<String, dynamic> m) {
  final id = '${m['id']}';
  final best = m['at_best'] as Map? ?? const {};
  final installed = mettle.installed[id] != null;
  final waiting = mettle.working || mettle.phase == 'paused' || mettle.phase == 'failed';
  final tooBig = fitWords(best['fit']).$2 == 0;
  final noRoomNow = !tooBig && (m['now'] as Map?)?['fit'] == 'too-big';
  final uses = [for (final u in (m['uses'] as List? ?? const [])) '$u'].join(', ');
  Widget line(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 110, child: Text(label, style: TextStyle(fontSize: 12.5, color: p.dimText))),
        Expanded(child: Text(value, style: TextStyle(fontSize: 13, color: p.text))),
      ],
    ),
  );
  return showDialog<void>(
    context: context,
    builder: (dialog) => _frame(
      p,
      '${m['name']}',
      [
        Text('Not tested by Forge.', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text)),
        const SizedBox(height: 10),
        line(
          'Here',
          tooBig
              ? 'Too big: it needs about ${(best['needed_gb'] as num? ?? 0).toStringAsFixed(1)} GB of memory.'
              : '${fitWords(best['fit']).$1}, about ${(best['tokens_per_second'] as num? ?? 0).round()} tokens a second, '
                    'using ${(best['needed_gb'] as num? ?? 0).toStringAsFixed(1)} GB (estimates).',
        ),
        if (noRoomNow) line('', 'Not enough memory is free right now: close some programs before using it.'),
        if ((m['params'] as num? ?? 0) < 2e9) line('', 'Very small: it often gets facts wrong, also when it reads them from a search or a file.'),
        line('Made by', '${m['maker']}'),
        line('Licence', '${m['license']}'),
        line('Download', '${gb(m['download_bytes'] as num? ?? 0)}, ${m['quant']}'),
        line('Size', '${billions(m['params'] as num? ?? 0)} parameters, context ${tokens(m['context'] as num? ?? 0)} tokens'),
        line('Good for', uses),
        if ('${m['date']}'.isNotEmpty) line('Published', '${m['date']}'),
        line('From', 'huggingface.co/${m['repo']}'),
      ],
      [
        PillButton(
          palette: p,
          label: 'Open its page',
          icon: Icons.open_in_new,
          onTap: () => mettle.programs.open('xdg-open', ['https://huggingface.co/${m['repo']}']),
        ),
        PillButton(palette: p, label: 'Close', onTap: () => Navigator.of(dialog).pop()),
        PillButton(
          palette: p,
          label: installed ? 'Downloaded' : (tooBig ? 'Too big' : 'Download'),
          filled: !installed && !tooBig && !waiting,
          onTap: installed || tooBig || waiting
              ? null
              : () {
                  Navigator.of(dialog).pop();
                  getModel(context, mettle, p, id);
                },
        ),
      ],
    ),
  );
}

Widget _frame(ForgePalette p, String title, List<Widget> body, List<Widget> actions) => Dialog(
  backgroundColor: p.surface,
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(p.cornerRadius.toDouble())),
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 520),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: p.text),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: actions),
        ],
      ),
    ),
  ),
);

class PlaceDialog extends StatefulWidget {
  const PlaceDialog({super.key, required this.mettle, required this.palette, required this.id, required this.moving, this.check});
  final Map<String, dynamic>? check;
  final Mettle mettle;
  final ForgePalette palette;
  final String id;
  final bool moving;

  @override
  State<PlaceDialog> createState() => _PlaceDialogState();
}

class _PlaceDialogState extends State<PlaceDialog> {
  late List<Map<String, dynamic>> _places = _read(widget.check);
  String? _picked;
  String? _trouble;
  final _other = TextEditingController();
  final _own = TextEditingController();

  List<Map<String, dynamic>> _read(Map<String, dynamic>? check) => [
    for (final p in (check?['places'] as List? ?? const [])) (p as Map).cast<String, dynamic>(),
  ];

  String get id => widget.id;
  bool _fits(Map<String, dynamic> place) => place['fits']?[id] == true && !_current(place);

  /// Where the model is now.
  bool _current(Map<String, dynamic> place) {
    final root = widget.mettle.installed[id]?['root'] as String?;
    if (!widget.moving || root == null) return false;
    final dir = '${place['dir']}';
    return root.startsWith('$dir/') &&
        (root.startsWith('$dir/forge-assistant/') || dir.endsWith('/forge-assistant/models'));
  }

  @override
  void initState() {
    super.initState();
    // This computer is offered first; a drive is only ever picked by hand.
    for (final place in _places) {
      if (place['external'] != true && _fits(place)) _picked = place['dir'] as String;
    }
  }

  @override
  void dispose() {
    _other.dispose();
    _own.dispose();
    super.dispose();
  }

  Future<void> _measure() async {
    final dir = _other.text.trim();
    if (dir.isEmpty) return;
    final check = await widget.mettle.measure(dir, id);
    if (!mounted) return;
    setState(() {
      _places = _read(check);
      final found = _places.where((p) => p['dir'] == dir || p['dir'] == dir.replaceAll(RegExp(r'/+$'), ''));
      if (found.isEmpty) {
        _trouble = 'That folder can\'t be looked at.';
      } else {
        _trouble = null;
        _picked = _fits(found.first) ? found.first['dir'] as String : null;
      }
    });
  }

  Future<void> _go(List<String> args) async {
    final navigator = Navigator.of(context);
    final ok = await widget.mettle.ask(args, quiet: true);
    if (!mounted) return;
    if (ok) {
      navigator.pop(true);
    } else {
      setState(() => _trouble = widget.mettle.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final small = TextStyle(fontSize: 12, color: p.dimText);
    final name = widget.mettle.name(id);
    final picked = _places.where((e) => e['dir'] == _picked).firstOrNull;
    return _frame(
      p,
      widget.moving ? 'Move $name' : 'Where should $name go?',
      [
        for (final place in _places)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GlassCard(
              palette: p,
              radius: 12,
              padding: const EdgeInsets.all(12),
              selected: place['dir'] == _picked,
              onTap: _fits(place) ? () => setState(() => _picked = place['dir'] as String) : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${place['label']} — ${gb(place['free'] as num)} free',
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.text),
                        ),
                      ),
                      if (place['dir'] == _picked) Icon(Icons.check_circle, size: 18, color: p.accent),
                    ],
                  ),
                  Text(short('${place['dir']}'), style: small),
                  if (_current(place))
                    Text('It is here now.', style: small)
                  else if (place['why']?[id] != null)
                    Text('${place['why'][id]}', style: TextStyle(fontSize: 12, color: p.negative))
                  else if (place['warning'] != null)
                    Text('${place['warning']}', style: small),
                ],
              ),
            ),
          ),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _other,
                onSubmitted: (_) => _measure(),
                style: TextStyle(fontSize: 13, color: p.text),
                decoration: const InputDecoration(hintText: 'Another folder, e.g. /mnt/data'),
              ),
            ),
            const SizedBox(width: 8),
            PillButton(palette: p, label: 'Look', onTap: _measure),
          ],
        ),
        if (!widget.moving) ...[
          const SizedBox(height: 16),
          Text('Already have the files? Give the folder they are in; they are checked, not downloaded.', style: small),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _own,
                  style: TextStyle(fontSize: 13, color: p.text),
                  decoration: const InputDecoration(hintText: 'Folder with the model\'s .gguf files'),
                ),
              ),
              const SizedBox(width: 8),
              PillButton(
                palette: p,
                label: 'Use these files',
                onTap: () {
                  final dir = _own.text.trim();
                  if (dir.isNotEmpty) _go(['use', id, dir]);
                },
              ),
            ],
          ),
        ],
        if (_trouble != null) ...[
          const SizedBox(height: 10),
          Text(_trouble!, style: TextStyle(fontSize: 13, color: p.negative)),
        ],
      ],
      [
        PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.of(context).pop()),
        PillButton(
          palette: p,
          filled: true,
          label: widget.moving ? 'Move here' : 'Download',
          onTap: picked == null || !_fits(picked)
              ? null
              : () {
                  final internal = picked['external'] != true && '${picked['dir']}'.endsWith('/forge-assistant/models');
                  _go(
                    widget.moving
                        ? ['move', id, internal ? 'internal' : _picked!]
                        : [
                            'install',
                            id,
                            if (!internal) ...['--dir', _picked!],
                          ],
                  );
                },
        ),
      ],
    );
  }
}

Future<void> removeModel(BuildContext context, Mettle mettle, ForgePalette p, String id) async {
  final list = await mettle.removeList(id);
  if (!context.mounted) return;
  final items = [for (final i in (list?['items'] as List? ?? const [])) (i as Map).cast<String, dynamic>()];
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => _frame(
      p,
      'Remove ${mettle.name(id)}?',
      [
        Text(
          list == null
              ? 'What would be removed couldn\'t be listed.'
              : '${gb(list['total'] as num)} will be freed. Only what Forge put there is removed:',
          style: TextStyle(fontSize: 13, color: p.text),
        ),
        const SizedBox(height: 8),
        for (final i in items.take(12))
          Text('${gb(i['bytes'] as num)}  ${short('${i['path']}')}', style: TextStyle(fontSize: 12, color: p.dimText)),
        if (items.length > 12) Text('and ${items.length - 12} more', style: TextStyle(fontSize: 12, color: p.dimText)),
      ],
      [
        PillButton(palette: p, label: 'Keep it', onTap: () => Navigator.of(context).pop(false)),
        PillButton(
          palette: p,
          label: 'Remove',
          filled: true,
          onTap: list == null ? null : () => Navigator.of(context).pop(true),
        ),
      ],
    ),
  );
  if (yes == true) await mettle.ask(['remove', id, '--yes'], quiet: true);
}
