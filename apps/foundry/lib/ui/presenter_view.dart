// What the speaker sees: the slide that is up, the one coming, the notes, the
// time of day and the time spent.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'show.dart';

class PresenterView extends StatefulWidget {
  const PresenterView({super.key, required this.palette, required this.show, required this.started, required this.onRestart, this.onSwap, this.onSlidesOnly});

  final ForgePalette palette;
  final Show show;

  /// Since when the time is counted.
  final Stopwatch started;
  final VoidCallback onRestart;

  /// With two screens: which of them has the slides.
  final VoidCallback? onSwap;

  /// With one: back to the slides alone.
  final VoidCallback? onSlidesOnly;

  @override
  State<PresenterView> createState() => _PresenterViewState();
}

class _PresenterViewState extends State<PresenterView> {
  double _size = 18;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette, show = widget.show, s = show.session;
    final aspect = s.height > 0 ? s.width / s.height : 16 / 9;
    final label = TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.dimText);
    return Material(
      // Its own ground: what is behind is the editor.
      color: p.surface.withValues(alpha: 1),
      child: ListenableBuilder(
        listenable: show,
        builder: (context, _) {
          final notes = show.info(show.slide).notes;
          final next = show.next < s.parts.length ? s.thumbnails[show.next] : null;
          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 8, children: [
                _Times(palette: p, started: widget.started, onRestart: widget.onRestart),
                Wrap(spacing: 8, children: [
                  if (widget.onSwap != null) PillButton(key: const ValueKey('swap'), palette: p, label: 'Swap screens (S)', icon: Icons.swap_horiz_rounded, onTap: widget.onSwap),
                  if (widget.onSlidesOnly != null) PillButton(key: const ValueKey('slides-only'), palette: p, label: 'Slides only (V)', icon: Icons.fullscreen_rounded, onTap: widget.onSlidesOnly),
                  PillButton(key: const ValueKey('end-show'), palette: p, label: 'End show (Esc)', filled: true, onTap: show.onEnd),
                ]),
              ]),
              const SizedBox(height: 16),
              Expanded(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(
                    flex: 3,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Expanded(child: GestureDetector(onTap: show.click, child: ClipRRect(borderRadius: BorderRadius.circular(12), child: Stage(show: show, leads: widget.onSwap == null)))),
                      const SizedBox(height: 12),
                      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        PillButton(key: const ValueKey('show-back'), palette: p, label: 'Back', icon: Icons.chevron_left_rounded, onTap: show.slide > 0 ? show.back : null),
                        Padding(padding: const EdgeInsets.symmetric(horizontal: 18), child: Text('Slide ${show.slide + 1} of ${s.parts.length}', style: TextStyle(fontSize: 15, color: p.text))),
                        PillButton(key: const ValueKey('show-next'), palette: p, label: 'Next', icon: Icons.chevron_right_rounded, filled: true, onTap: show.forward),
                      ]),
                    ]),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    flex: 2,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Text('Next slide', style: label),
                      const SizedBox(height: 6),
                      AspectRatio(
                        aspectRatio: aspect,
                        child: next != null
                            ? ClipRRect(borderRadius: BorderRadius.circular(10), child: RawImage(image: next, fit: BoxFit.contain))
                            : GlassCard(palette: p, child: Center(child: Text(show.next < s.parts.length ? '' : 'End of the show', style: TextStyle(color: p.dimText)))),
                      ),
                      const SizedBox(height: 16),
                      Row(children: [
                        Text('Notes', style: label),
                        const Spacer(),
                        IconButton(tooltip: 'Smaller notes', icon: const Icon(Icons.text_decrease_rounded, size: 17), onPressed: () => setState(() => _size = (_size - 2).clamp(12, 40))),
                        IconButton(tooltip: 'Larger notes', icon: const Icon(Icons.text_increase_rounded, size: 17), onPressed: () => setState(() => _size = (_size + 2).clamp(12, 40))),
                      ]),
                      Expanded(
                        child: GlassCard(
                          palette: p,
                          child: SizedBox.expand(
                            child: SingleChildScrollView(
                              key: ValueKey('notes-${show.slide}'),
                              child: Text(notes.isEmpty ? 'This slide has no notes.' : notes,
                                  style: TextStyle(fontSize: _size, height: 1.45, color: notes.isEmpty ? p.dimText : p.text)),
                            ),
                          ),
                        ),
                      ),
                    ]),
                  ),
                ]),
              ),
            ]),
          );
        },
      ),
    );
  }
}

/// The time spent and the time of day, redrawn each second on their own.
class _Times extends StatefulWidget {
  const _Times({required this.palette, required this.started, required this.onRestart});

  final ForgePalette palette;
  final Stopwatch started;
  final VoidCallback onRestart;

  @override
  State<_Times> createState() => _TimesState();
}

class _TimesState extends State<_Times> {
  late Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette, e = widget.started.elapsed, now = TimeOfDay.now();
    String two(int n) => '$n'.padLeft(2, '0');
    const digits = [FontFeature.tabularFigures()];
    return RepaintBoundary(
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('${two(e.inHours)}:${two(e.inMinutes % 60)}:${two(e.inSeconds % 60)}', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, fontFeatures: digits, color: p.text)),
        IconButton(
            tooltip: 'Count the time from now',
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            onPressed: () {
              widget.onRestart();
              setState(() {});
            }),
        const SizedBox(width: 16),
        Icon(Icons.schedule_rounded, size: 16, color: p.dimText),
        const SizedBox(width: 5),
        Text(MaterialLocalizations.of(context).formatTimeOfDay(now), style: TextStyle(fontSize: 16, color: p.dimText)),
      ]),
    );
  }
}
