// What is installed, at which version, and what is wrong with PATH.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core.dart';
import 'toolchains.dart';
import 'widgets.dart';

class Health extends StatefulWidget {
  const Health({super.key, required this.core, required this.palette});
  final Core core;
  final ForgePalette palette;

  @override
  State<Health> createState() => _HealthState();
}

class _HealthState extends State<Health> {
  Json? _report;
  String? _error;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() { _report = null; _error = null; });
    try {
      final r = await widget.core.run(['doctor']) as Json;
      if (mounted) setState(() => _report = r);
    } on AnvilError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final problems = (_report?['problems'] as List?)?.cast<Json>() ?? [];
    final tools = (_report?['tools'] as List?)?.cast<Json>() ?? [];
    return ListView(padding: const EdgeInsets.fromLTRB(28, 0, 28, 28), children: [
      PageTitle('Health', 'What is installed, at which version, and what is broken in PATH.', palette: p),
      if (_error != null) Notice(_error!, palette: p, colour: bad(p), icon: Icons.error_outline),
      if (_report == null && _error == null) Text('Asking each tool for its version…', style: dim(p, 13)),
      if (_report != null) ...[
        Align(alignment: Alignment.centerLeft, child: PillButton(palette: p, label: 'Check again', icon: Icons.refresh, onTap: _check)),
        const SizedBox(height: 14),
        if (problems.isEmpty) Notice('No problems found.', palette: p, colour: good(p), icon: Icons.check_circle_outline),
        for (final x in problems)
          Notice(x['text'] as String, palette: p, colour: x['level'] == 'error' ? bad(p) : warn(p), icon: x['level'] == 'error' ? Icons.error_outline : Icons.warning_amber),
        SectionLabel('${tools.length} tools', palette: p),
        GlassCard(
          palette: p,
          child: Column(children: [
            for (final t in tools)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Expanded(flex: 3, child: Text(t['name'] as String, style: strong(p, 12.5))),
                  Expanded(
                      flex: 2,
                      child: Text(t['broken'] != null ? 'Does not run' : (t['version'] ?? 'installed') as String,
                          style: t['broken'] != null ? TextStyle(fontSize: 12.5, color: bad(p)) : dim(p))),
                  Expanded(flex: 5, child: Text(t['path'] as String? ?? '', style: dim(p, 11.5), overflow: TextOverflow.ellipsis)),
                ]),
              ),
          ]),
        ),
      ],
    ]);
  }
}
