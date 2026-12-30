// The Transitions tab's side panel: how the slide comes on, seen small, with
// its direction and length.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/deck_session.dart';
import '../doc/session.dart';
import '../doc/transitions.dart';
import 'transition_paint.dart';

/// PowerPoint's name to a picture of it.
const _icons = {
  '': Icons.block_rounded,
  'cut': Icons.content_cut_rounded,
  'fade': Icons.gradient_rounded,
  'push': Icons.keyboard_double_arrow_left_rounded,
  'wipe': Icons.west_rounded,
  'split': Icons.unfold_more_rounded,
  'cover': Icons.flip_to_front_rounded,
  'pull': Icons.flip_to_back_rounded,
  'randomBar': Icons.reorder_rounded,
  'circle': Icons.circle_outlined,
  'diamond': Icons.diamond_outlined,
  'plus': Icons.add_rounded,
  'wedge': Icons.pie_chart_outline_rounded,
  'wheel': Icons.donut_large_rounded,
  'zoom': Icons.crop_din_rounded,
  'dissolve': Icons.grain_rounded,
  'blinds': Icons.table_rows_outlined,
  'checker': Icons.grid_view_rounded,
  'comb': Icons.view_week_outlined,
  'strips': Icons.signal_cellular_4_bar_rounded,
  'newsflash': Icons.rotate_right_rounded,
  'random': Icons.shuffle_rounded,
};

bool _same(Map<String, String> a, Map<String, String> b) => a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

/// Which of [kind]'s choices [o] is; a value said that need not be counts as
/// unsaid.
String? _choice(TransitionKind kind, Map<String, String> o) {
  const unsaid = {'dir': ['l', 'horz', 'out', 'lu'], 'orient': ['horz'], 'spokes': ['4'], 'thruBlk': ['0', 'false']};
  final said = {
    for (final e in o.entries)
      if (!(unsaid[e.key]?.contains(e.value) ?? false)) e.key: e.key == 'thruBlk' ? '1' : e.value,
  };
  for (final c in kind.choices.entries) {
    if (_same(c.key, said)) return c.value;
  }
  return null;
}

/// Applies [t] to the slide in view, or to all.
Future<void> applyTransition(DocSession s, Transition? t, {bool all = false}) =>
    s.setTransition(all ? [for (var i = 0; i < s.parts.length; i++) i] : [s.part], t);

class TransitionPanel extends StatefulWidget {
  const TransitionPanel({super.key, required this.palette, required this.session, required this.page, required this.focus, required this.onClose});

  final ForgePalette palette;
  final DocSession session;

  /// Where the keyboard goes back to, and where it starts here.
  final FocusNode page, focus;
  final VoidCallback onClose;

  @override
  State<TransitionPanel> createState() => _TransitionPanelState();
}

class _TransitionPanelState extends State<TransitionPanel> with SingleTickerProviderStateMixin {
  late final _play = AnimationController(vsync: this, value: 1);
  Transition? _playing;
  bool _busy = false;

  DocSession get s => widget.session;

  @override
  void dispose() {
    _play.dispose();
    super.dispose();
  }

  void preview(Transition? t) {
    if (t == null) return;
    setState(() => _playing = playable(t, Random()));
    if (MediaQuery.disableAnimationsOf(context) || !widget.palette.motion) {
      _play.value = 1;
      return;
    }
    _play
      ..duration = t.effect == 'cut' && t.options['thruBlk'] == null ? const Duration(milliseconds: 1) : t.time
      ..forward(from: 0);
  }

  Future<void> _set(Transition? t, {bool all = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    preview(t);
    await applyTransition(s, t, all: all);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final now = s.transitionAt(s.part);
    final kind = now == null || now.prefix != 'p' ? null : transitionKinds.where((k) => k.effect == now.effect).firstOrNull;

    Widget tile(String effect, String label) {
      final on = effect.isEmpty ? now == null : kind?.effect == effect;
      return Semantics(
        button: true,
        selected: on,
        label: label,
        excludeSemantics: true,
        child: Material(
          color: on ? p.selected : p.hover,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            key: ValueKey('transition-$effect'),
            focusNode: on ? widget.focus : null,
            focusColor: p.accent.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(10),
            // A new kind keeps the length chosen; its direction is its own.
            onTap: () => _set(effect.isEmpty ? null : Transition(effect, milliseconds: now?.time.inMilliseconds ?? (effect == 'cut' ? 500 : 1000), advanceAfter: now?.advanceAfter, onClick: now?.onClick ?? true)),
            child: SizedBox(
              width: 82,
              height: 42,
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(_icons[effect], size: 16, color: on ? p.accent : p.text),
                const SizedBox(height: 3),
                Text(label, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.text)),
              ]),
            ),
          ),
        ),
      );
    }

    final picture = s.thumbnails[s.part];
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.page.requestFocus},
      child: SizedBox(
        width: 280,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const SizedBox(width: 12),
            Expanded(child: Text('Slide ${s.part + 1}: ${now?.label ?? 'no transition'}', overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, color: p.text))),
            IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded, size: 16), onPressed: widget.onClose),
          ]),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: AspectRatio(
                aspectRatio: s.height > 0 ? s.width / s.height : 16 / 9,
                child: CustomPaint(painter: TransitionPainter(from: s.part > 0 ? s.thumbnails[s.part - 1] : null, to: picture, transition: _playing, progress: _play)),
              ),
            ),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 8), children: [
              Wrap(spacing: 5, runSpacing: 5, children: [
                tile('', 'None'),
                for (final k in transitionKinds) tile(k.effect, k.label),
              ]),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Align(alignment: Alignment.centerLeft, child: PillButton(palette: p, label: 'Preview', icon: Icons.play_arrow_rounded, onTap: now == null ? null : () => preview(now))),
          ),
        ]),
      ),
    );
  }
}

/// The Transitions tab's toolbar: the direction and length of the slide's
/// transition, and giving it to all.
class TransitionBar extends StatelessWidget {
  const TransitionBar({super.key, required this.palette, required this.session, required this.page});

  final ForgePalette palette;
  final DocSession session;
  final FocusNode page;

  @override
  Widget build(BuildContext context) {
    final p = palette, s = session;
    final now = s.transitionAt(s.part);
    final kind = now == null || now.prefix != 'p' ? null : transitionKinds.where((k) => k.effect == now.effect).firstOrNull;
    final label = TextStyle(fontSize: 12.5, color: p.text);
    Future<void> set(Transition? t, {bool all = false}) async {
      final had = FocusManager.instance.primaryFocus;
      await applyTransition(s, t, all: all);
      // Not from under somebody who has gone to type somewhere else meanwhile.
      if (FocusManager.instance.primaryFocus == had) page.requestFocus();
    }

    void longer(int by) => set(now!.timed((now.time.inMilliseconds + by).clamp(100, 5000)));

    Widget button(String key, String text, IconData icon, VoidCallback? onTap) => TextButton.icon(
          key: ValueKey(key),
          onPressed: onTap,
          icon: Icon(icon, size: 17, color: onTap == null ? p.dimText : p.text),
          label: Text(text, style: label.copyWith(color: onTap == null ? p.dimText : p.text)),
        );

    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 2, children: [
      PopupMenuButton<Map<String, String>>(
        key: const ValueKey('effect-options'),
        enabled: kind != null && kind.choices.isNotEmpty,
        tooltip: 'Effect options',
        color: p.surface,
        onSelected: (o) => set(Transition(kind!.effect, options: o, milliseconds: now!.time.inMilliseconds, advanceAfter: now.advanceAfter, onClick: now.onClick)),
        onCanceled: page.requestFocus,
        itemBuilder: (context) => [
          for (final c in kind!.choices.entries)
            PopupMenuItem(
              value: c.key,
              height: 34,
              child: Row(children: [
                SizedBox(width: 22, child: _choice(kind, now!.options) == c.value ? Icon(Icons.check_rounded, size: 15, color: p.accent) : null),
                Text(c.value, style: label),
              ]),
            ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.tune_rounded, size: 17, color: kind == null || kind.choices.isEmpty ? p.dimText : p.text),
            const SizedBox(width: 6),
            Text(kind == null || kind.choices.isEmpty ? 'Effect options' : _choice(kind, now!.options) ?? 'Effect options',
                style: label.copyWith(color: kind == null || kind.choices.isEmpty ? p.dimText : p.text)),
            Icon(Icons.arrow_drop_down_rounded, size: 17, color: p.dimText),
          ]),
        ),
      ),
      Row(mainAxisSize: MainAxisSize.min, children: [
        Text('Duration', style: label.copyWith(color: p.dimText)),
        IconButton(key: const ValueKey('shorter'), tooltip: 'Shorter', icon: const Icon(Icons.remove_rounded, size: 16), onPressed: now == null ? null : () => longer(-250)),
        SizedBox(width: 48, child: Text(now == null ? '–' : '${(now.time.inMilliseconds / 1000).toStringAsFixed(2)} s', textAlign: TextAlign.center, style: label)),
        IconButton(key: const ValueKey('longer'), tooltip: 'Longer', icon: const Icon(Icons.add_rounded, size: 16), onPressed: now == null ? null : () => longer(250)),
      ]),
      button('apply-all', 'Apply to all', Icons.done_all_rounded, s.parts.length < 2 ? null : () => set(now, all: true)),
      button('remove-all', 'Remove from all', Icons.layers_clear_outlined, s.deck?.hasAny(s.parts) ?? false ? () => set(null, all: true) : null),
    ]);
  }
}
