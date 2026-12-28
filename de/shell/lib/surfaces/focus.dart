// Focus on the desktop: the panel's chip, the quick settings' page and the
// question before a distracting app. The daemon keeps the time; nothing here
// ticks.

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/focus.dart';
import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';

/// Makes something pressable work from the keyboard too: Tab reaches it (a
/// ring shows where you are), Enter or Space press it.
class Reachable extends StatefulWidget {
  const Reachable({super.key, required this.onTap, required this.style, required this.child, this.radius = 14, this.autofocus = false});
  final VoidCallback onTap;
  final StillWater style;
  final Widget child;
  final double radius;
  final bool autofocus;

  @override
  State<Reachable> createState() => _ReachableState();
}

class _ReachableState extends State<Reachable> {
  final _node = FocusNode();
  bool _ring = false;

  @override
  void initState() {
    super.initState();
    // The surfaces share one focus tree: `autofocus` alone only works once.
    if (widget.autofocus) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _node.requestFocus() : null);
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
        focusNode: _node,
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            widget.onTap();
            return null;
          }),
        },
        onShowFocusHighlight: (v) => setState(() => _ring = v),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(widget.radius), border: _ring ? Border.all(color: widget.style.accent, width: 2) : null),
          child: widget.child,
        ),
      );
}

/// The panel's quiet line: what is on and the time left.
class FocusChip extends StatelessWidget {
  const FocusChip({super.key, required this.f, required this.style, this.compact = false});
  final FocusMode f;
  final StillWater style;

  /// Little room: the icon and the time.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final time = focusTime(f);
    final text = compact ? time : focusLine(f);
    return Semantics(
      label: 'Focus: ${focusLine(f)}',
      excludeSemantics: true,
      child: Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(color: style.accent.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(13)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          LineIcon(f.onBreak ? 'coffee' : 'focus', size: 14, color: style.ink, stroke: 2),
          if (text.isNotEmpty) ...[
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 170),
              child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.body.copyWith(fontSize: 12.5, fontFeatures: tabularFigures)),
            ),
          ],
        ]),
      ),
    );
  }
}

/// What a profile does, in a line.
String profileWords(FocusProfile p) {
  final days = p.days.isEmpty
      ? null
      : p.days.length == 7
          ? 'every day'
          : p.days.join(' ') == 'mon tue wed thu fri'
              ? 'weekdays'
              : p.days.map((d) => d.isEmpty ? d : d[0].toUpperCase() + d.substring(1)).join(' ');
  return [
    p.minutes == 0 ? 'No end' : minutesWords(p.minutes),
    if (p.workMinutes > 0 && p.breakMinutes > 0) '${p.workMinutes}/${p.breakMinutes} breaks',
    if (days != null) '${p.start} $days',
  ].join(' · ');
}

/// "17:30", or "5:30 PM".
String clockWords(int ms, {required bool h24}) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final m = t.minute.toString().padLeft(2, '0');
  if (h24) return '${t.hour.toString().padLeft(2, '0')}:$m';
  return '${t.hour % 12 == 0 ? 12 : t.hour % 12}:$m ${t.hour < 12 ? 'AM' : 'PM'}';
}

/// The quick settings' Focus page: what is on, or what to start.
class FocusView extends StatefulWidget {
  const FocusView({super.key, required this.style});
  final StillWater style;

  @override
  State<FocusView> createState() => _FocusViewState();
}

class _FocusViewState extends State<FocusView> {
  /// Null: the profile's own length.
  int? _minutes;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final style = widget.style;
    final f = s.system?.focus;
    final profiles = s.config?.focusProfiles ?? const <FocusProfile>[];
    Widget button(String label, VoidCallback tap, {bool first = false}) => Reachable(
          style: style,
          onTap: tap,
          autofocus: first,
          child: Press(
            onTap: tap,
            fill: style.selected,
            radius: 14,
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(widthFactor: 1, child: Text(label, style: style.strong)),
          ),
        );
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (f != null)
        Container(
          key: const ValueKey('focus-status'),
          padding: const EdgeInsets.all(16),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(20)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(f.onBreak ? 'On a break' : f.profile, style: style.small),
            const SizedBox(height: 2),
            Text(
              f.onBreak
                  ? '${minutesWords(f.phaseMinutesLeft ?? 0)} of break'
                  : f.minutesLeft != null
                      ? '${minutesWords(f.minutesLeft!)} left'
                      : 'Until you turn it off',
              style: weighted(650, size: 24, color: style.ink, height: 1.25),
            ),
            const SizedBox(height: 4),
            Text(
              [
                if (f.untilMs != null) 'Ends ${clockWords(f.untilMs!.toInt(), h24: s.config?.panel.clock24H ?? false)}',
                if (!f.onBreak && f.phaseMinutesLeft != null) 'Break in ${minutesWords(f.phaseMinutesLeft!)}',
                f.held == 0 ? 'Nothing held' : '${f.held} held for later',
              ].join(' · '),
              style: style.small,
            ),
            const SizedBox(height: 12),
            Align(alignment: Alignment.centerLeft, child: button('Turn off', () => s.daemon(const Request.setFocus(enabled: false, profile: '')), first: true)),
          ]),
        ),
      // How long, for the one about to start.
      Container(
        padding: const EdgeInsets.all(4),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          for (final (value, label) in const [(null, 'Usual'), (25, '25 min'), (50, '50 min'), (90, '90 min'), (0, 'No end')])
            Expanded(
              child: Reachable(
                style: style,
                radius: 12,
                onTap: () => setState(() => _minutes = value),
                child: Semantics(
                  selected: _minutes == value,
                  child: Press(
                    onTap: () => setState(() => _minutes = value),
                    fill: _minutes == value ? style.selected : Colors.transparent,
                    radius: 12,
                    height: 32,
                    child: Center(child: Text(label, maxLines: 1, style: _minutes == value ? style.strong : style.body.copyWith(color: style.dim))),
                  ),
                ),
              ),
            ),
        ]),
      ),
      if (profiles.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text('No profiles yet: add one in Temper.', style: style.small)),
      for (final (i, p) in profiles.indexed) _profile(style, p, on: f?.profile == p.name, first: f == null && i == 0),
      const SizedBox(height: 10),
      Align(alignment: Alignment.centerRight, child: button('Edit profiles', () => s.run('temper --page focus'))),
    ]);
  }

  Widget _profile(StillWater style, FocusProfile p, {required bool on, required bool first}) {
    void start() => ShellState.instance.daemon(Request.setFocus(enabled: true, profile: p.name, minutes: _minutes));
    return Reachable(
      style: style,
      onTap: start,
      radius: 16,
      autofocus: first,
      child: Press(
        key: ValueKey('profile-${p.name}'),
        onTap: start,
        fill: on ? style.selected : Colors.transparent,
        radius: 16,
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: on ? style.accent : style.fill, shape: BoxShape.circle),
            child: LineIcon('focus', size: 17, color: on ? style.onAccent : style.ink),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.body.copyWith(height: 1.3)),
              Text(profileWords(p), maxLines: 1, overflow: TextOverflow.ellipsis, style: style.small.copyWith(height: 1.3)),
            ]),
          ),
          LineIcon(on ? 'check' : 'play', size: 14, color: style.dim),
          const SizedBox(width: 8),
        ]),
      ),
    );
  }
}

/// The gentle question before a distracting app. Never a block: "Open anyway"
/// is one press away, and "Back" closes nothing.
class FocusQuestion extends StatelessWidget {
  const FocusQuestion({super.key, required this.ask});
  final FocusAsk ask;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final style = StillWater.of(s.palette);
    Widget button(String label, VoidCallback tap, {bool main = false}) => Expanded(
          child: Reachable(
            style: style,
            onTap: tap,
            autofocus: main,
            child: Press(
              onTap: tap,
              fill: main ? style.accent : style.fill,
              hover: main ? style.accent.withValues(alpha: 0.9) : style.selected,
              height: 40,
              child: Center(child: Text(label, style: style.strong.copyWith(color: main ? style.onAccent : style.ink))),
            ),
          ),
        );
    final left = s.system?.focus;
    return GlassPanel(
      id: PaneId.focusAsk,
      palette: s.palette,
      width: 340,
      padding: const EdgeInsets.all(20),
      radius: 28,
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        label: 'You are in Focus',
        explicitChildNodes: true,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: style.fill, shape: BoxShape.circle),
            child: LineIcon('focus', size: 22, color: style.ink),
          ),
          const SizedBox(height: 12),
          Text('You are in Focus', style: style.strong.copyWith(fontSize: 17)),
          const SizedBox(height: 4),
          Text(
            [
              '${ask.name} is on your distracting list.',
              if (left?.minutesLeft != null) '${minutesWords(left!.minutesLeft!)} to go.',
            ].join(' '),
            textAlign: TextAlign.center,
            style: style.small,
          ),
          const SizedBox(height: 16),
          Row(children: [button('Open anyway', s.focusOpen), const SizedBox(width: 8), button('Back', s.focusBack, main: true)]),
        ]),
      ),
    );
  }
}
