// "All models": the database (library.json, through forge-models) as a table
// that sorts and filters. Only the rows in view are built.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'mettle.dart';
import 'places.dart';

const _rowHeight = 40.0;

enum _Column { fit, name, memory, params, context, speed, score }

const _uses = {'': 'All', 'code': 'Code', 'reasoning': 'Reasoning', 'pictures': 'Pictures'};

num _n(Object? v) => v as num? ?? 0;
Map _best(Map<String, dynamic> m) => m['at_best'] as Map? ?? const {};

/// forge-models' fit in words, and how good it is.
(String, int) fitWords(Object? fit) => switch (fit) {
  'runs-fast' || 'runs-well' => ('Runs well', 2),
  'runs-slowly' => ('Runs slowly', 1),
  _ => ('Too big', 0),
};

String billions(num params) =>
    params >= 1e9 ? '${(params / 1e9).toStringAsFixed(params >= 1e10 ? 0 : 1)}B' : '${(params / 1e6).round()}M';

/// "128K" tokens.
String tokens(num context) => context >= 1024 ? '${(context / 1024).round()}K' : '$context';

class LibraryTable extends StatefulWidget {
  const LibraryTable({super.key, required this.mettle, required this.palette});
  final Mettle mettle;
  final ForgePalette palette;

  @override
  State<LibraryTable> createState() => _LibraryTableState();
}

class _LibraryTableState extends State<LibraryTable> {
  final _search = TextEditingController();
  var _use = '';
  var _runsOnly = false;
  var _sort = _Column.score;
  var _down = true;

  ForgePalette get p => widget.palette;
  Mettle get mettle => widget.mettle;
  TextStyle get _small => TextStyle(fontSize: 12.5, color: p.dimText);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Comparable<dynamic> _value(Map<String, dynamic> m, _Column c) => switch (c) {
    _Column.fit => fitWords(_best(m)['fit']).$2,
    _Column.name => '${m['name']}'.toLowerCase(),
    _Column.memory => _n(_best(m)['needed_gb']),
    _Column.params => _n(m['params']),
    _Column.context => _n(m['context']),
    _Column.speed => _n(_best(m)['tokens_per_second']),
    _Column.score => _n(m['score']),
  };

  List<Map<String, dynamic>> _rows() {
    final words = _search.text.toLowerCase().split(' ').where((w) => w.isNotEmpty).toList();
    final rows = mettle.library.where((m) {
      if (_use.isNotEmpty && !(m['uses'] as List? ?? const []).contains(_use)) return false;
      if (_runsOnly && fitWords(_best(m)['fit']).$2 == 0) return false;
      final text = '${m['name']} ${m['maker']} ${m['repo']} ${m['quant']}'.toLowerCase();
      return words.every(text.contains);
    }).toList();
    rows.sort((a, b) {
      final by = Comparable.compare(_value(a, _sort), _value(b, _sort));
      // Ties go to the better score, whichever way the column runs.
      return by != 0 ? (_down ? -by : by) : _n(b['score']).compareTo(_n(a['score']));
    });
    return rows;
  }

  void _by(_Column c) => setState(() {
    _down = _sort == c ? !_down : c != _Column.name;
    _sort = c;
  });

  @override
  Widget build(BuildContext context) {
    final rows = _rows();
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return SliverLayoutBuilder(
      builder: (context, box) {
        final wide = box.crossAxisExtent >= 700;
        return SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(child: _head(rows.length, wide)),
            SliverFixedExtentList(
              itemExtent: _rowHeight * (scale < 1 ? 1 : scale),
              delegate: SliverChildBuilderDelegate((context, i) => _row(context, rows[i], wide), childCount: rows.length),
            ),
          ],
        );
      },
    );
  }

  Widget _chip(String label, bool on, VoidCallback tap) => PillButton(palette: p, label: label, filled: on, onTap: tap);

  Widget _head(int shown, bool wide) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SectionLabel('All models', palette: p),
      _computer(),
      const SizedBox(height: 4),
      Text(
        '${mettle.library.length} models from Hugging Face, not tested by Forge. '
        'Memory, speed and score are estimates for this computer.',
        style: _small,
      ),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        decoration: BoxDecoration(color: p.hover, borderRadius: BorderRadius.circular(12)),
        child: TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          style: TextStyle(fontSize: 13.5, color: p.text),
          decoration: bareField.copyWith(
            hintText: 'Search by name or maker',
            hintStyle: _small,
            contentPadding: const EdgeInsets.symmetric(vertical: 10),
          ),
        ),
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(:key, :value) in _uses.entries) _chip(value, _use == key, () => setState(() => _use = key)),
          _chip('Only what runs here', _runsOnly, () => setState(() => _runsOnly = !_runsOnly)),
        ],
      ),
      const SizedBox(height: 10),
      _cells(wide, [
        for (final (column, label) in const [
          (_Column.fit, 'Fit'),
          (_Column.name, 'Name'),
          (_Column.memory, 'Memory'),
          (_Column.params, 'Size'),
          (_Column.context, 'Context'),
          (_Column.speed, 'Tokens/s'),
          (_Column.score, 'Score'),
        ])
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => _by(column),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisAlignment: column.index > 1 ? MainAxisAlignment.end : MainAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _sort == column ? p.text : p.dimText,
                      ),
                    ),
                  ),
                  if (_sort == column) Icon(_down ? Icons.arrow_drop_down : Icons.arrow_drop_up, size: 16, color: p.text),
                ],
              ),
            ),
          ),
      ]),
      if (shown == 0)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text('No model matches. Try fewer words or another filter.', style: _small),
        ),
    ],
  );

  /// The detected computer.
  Widget _computer() {
    final c = mettle.computer;
    final cards = [for (final card in (c?['cards'] as List? ?? const [])) '${(card as Map)['name']}, ${_n(card['total_gb']).toStringAsFixed(0)} GB'];
    final said = c == null
        ? 'This computer could not be looked at.'
        : [
            cards.isEmpty ? 'No graphics card found' : cards.join(' and '),
            '${_n(c['ram_gb']).toStringAsFixed(0)} GB memory (${_n(c['ram_free_gb']).toStringAsFixed(0)} GB free now)',
            '${c['cpu']}',
          ].join(' · ');
    return Row(
      children: [
        Expanded(child: Text(said, style: TextStyle(fontSize: 13, color: p.text))),
        const SizedBox(width: 12),
        PillButton(palette: p, label: 'Check again', onTap: mettle.recheck),
      ],
    );
  }

  /// One line of the table, headings and rows alike.
  Widget _cells(bool wide, List<Widget> cells) {
    const widths = <double?>[96, null, 78, 52, 66, 76, 52];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        spacing: 10,
        children: [
          for (final (i, cell) in cells.indexed)
            // A narrow window leaves out size and context; the row's own
            // dialog has them.
            if (wide || (i != 3 && i != 4))
              widths[i] == null ? Expanded(child: cell) : SizedBox(width: widths[i], child: cell),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> m, bool wide) {
    final best = _best(m);
    final (word, level) = fitWords(best['fit']);
    final color = level == 0 ? p.dimText : p.text;
    Text text(String s, {bool end = true, FontWeight? weight, Color? ink}) => Text(
      s,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: end ? TextAlign.end : TextAlign.start,
      style: TextStyle(fontSize: 12.5, color: ink ?? color, fontWeight: weight),
    );
    return InkWell(
      key: ValueKey(m['id']),
      borderRadius: BorderRadius.circular(8),
      hoverColor: p.hover,
      focusColor: p.selected,
      onTap: () => showModel(context, mettle, p, m),
      child: _cells(wide, [
        text(word, end: false, weight: FontWeight.w600, ink: level == 2 ? p.text : p.dimText),
        Row(
          children: [
            Flexible(child: text('${m['name']}', end: false, weight: FontWeight.w600)),
            const SizedBox(width: 6),
            text('${m['quant']}', end: false, ink: p.dimText),
          ],
        ),
        text('${_n(best['needed_gb']).toStringAsFixed(1)} GB'),
        text(billions(_n(m['params']))),
        text(tokens(_n(m['context']))),
        text(level == 0 ? '–' : '~${_n(best['tokens_per_second']).round()}'),
        text(level == 0 ? '–' : '${_n(m['score']).round()}'),
      ]),
    );
  }
}
