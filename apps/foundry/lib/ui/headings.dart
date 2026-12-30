// The headings beside the page: a click goes there.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/session.dart';

/// Whether the panel is out: the View tab's button and the panel's own cross.
final headingsShown = ValueNotifier(false);

class HeadingsPanel extends StatefulWidget {
  const HeadingsPanel({super.key, required this.palette, required this.session, required this.page, required this.onClose});

  final ForgePalette palette;
  final DocSession session;
  final FocusNode page;
  final VoidCallback onClose;

  @override
  State<HeadingsPanel> createState() => _HeadingsPanelState();
}

class _HeadingsPanelState extends State<HeadingsPanel> {
  List<(int, String)> _headings = const [];
  Timer? _again;
  bool _reading = false;

  DocSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_later);
    _read();
  }

  @override
  void dispose() {
    s.removeListener(_later);
    _again?.cancel();
    super.dispose();
  }

  /// Read again once the typing pauses.
  void _later() {
    if (!s.modified) return;
    _again ??= Timer(const Duration(seconds: 2), () {
      _again = null;
      _read();
    });
  }

  Future<void> _read() async {
    if (_reading || s.closed || s.crashed) return;
    _reading = true;
    try {
      final lines = await s.step('headings', const [], false);
      if (mounted) {
        setState(() => _headings = [
              for (final l in lines) (int.tryParse(l.split('\t').first) ?? 1, l.substring(l.indexOf('\t') + 1)),
            ]);
      }
    } catch (_) {
      // The engine is busy or gone; the next pause tries again.
    } finally {
      _reading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return SizedBox(
      width: 230,
      child: Column(children: [
        Row(children: [
          const SizedBox(width: 12),
          Expanded(child: Text('Headings', style: TextStyle(fontWeight: FontWeight.w700, color: p.text))),
          IconButton(tooltip: 'Read again', icon: const Icon(Icons.refresh_rounded, size: 16), onPressed: _read),
          IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded, size: 16), onPressed: widget.onClose),
        ]),
        Expanded(
          child: _headings.isEmpty
              ? Padding(padding: const EdgeInsets.all(12), child: Text('No headings yet. Give a line a Heading style and it is listed here.', style: TextStyle(fontSize: 12.5, color: p.dimText)))
              : ListView(padding: const EdgeInsets.symmetric(horizontal: 6), children: [
                  for (final (i, h) in _headings.indexed)
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () async {
                        await s.step('heading.go', [i], false);
                        widget.page.requestFocus();
                      },
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(8.0 + 14 * (h.$1 - 1).clamp(0, 4), 6, 8, 6),
                        child: Text(h.$2, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: p.text, fontWeight: h.$1 == 1 ? FontWeight.w600 : FontWeight.w400)),
                      ),
                    ),
                ]),
        ),
      ]),
    );
  }
}
