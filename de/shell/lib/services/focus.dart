// What the shell knows about Focus (hearth-daemon keeps it): the words for
// its time, which apps are the distracting ones, and the question it asks
// before one opens.

import 'package:forge_bridge/forge_bridge.dart' hide Rect;

/// What of Focus is drawn on the desktop. Not `held`: a notification being
/// kept quiet must not repaint anything.
String focusKey(FocusMode? f) => f == null ? '' : [f.profile, f.minutesLeft, f.onBreak, f.phaseMinutesLeft, f.untilMs].join('/');

String minutesWords(int m) => m < 60 ? '$m min' : (m % 60 == 0 ? '${m ~/ 60} h' : '${m ~/ 60} h ${m % 60} min');

/// The time that matters now: what is left of a break, of the session, or
/// until the next break. Empty for an open one without breaks.
String focusTime(FocusMode f) {
  if (f.onBreak) return minutesWords(f.phaseMinutesLeft ?? 0);
  if (f.minutesLeft != null) return minutesWords(f.minutesLeft!);
  if (f.phaseMinutesLeft != null) return 'break in ${minutesWords(f.phaseMinutesLeft!)}';
  return '';
}

/// "Deep work · 42 min".
String focusLine(FocusMode f) => [f.onBreak ? 'Break' : f.profile, focusTime(f)].where((s) => s.isNotEmpty).join(' · ');

/// The ways one app is written: "org.telegram.desktop" is also "telegram".
Set<String> _spellings(String id) {
  var full = id.trim().toLowerCase();
  if (full.endsWith('.desktop')) full = full.substring(0, full.length - 8);
  return {full, full.split('.').last}..remove('');
}

/// Whether a window or an app (by any of `ids`) is on the list.
bool isDistracting(List<String> list, Iterable<String?> ids) {
  final said = {for (final i in ids) ..._spellings(i ?? '')};
  return list.any((a) => _spellings(a).any(said.contains));
}

/// The apps whose windows are held for the question: the list without what
/// "Open anyway" was said to, each also by its window class.
List<String> gateApps(List<String> list, Set<String> allowed, List<DesktopApp> apps) => [
      for (final a in list)
        if (!isDistracting([a], allowed)) ...[
          a,
          for (final app in apps)
            if (app.wmClass.isNotEmpty && isDistracting([a], [app.id])) app.wmClass,
        ],
    ];

/// "You are in Focus": what is being asked about.
class FocusAsk {
  FocusAsk(this.key, this.name, {this.app, this.raise, List<int>? windows}) : windows = windows ?? [];

  /// The app's id, remembered once "Open anyway" is said.
  final String key;
  final String name;

  /// A launch held back until the answer.
  final DesktopApp? app;

  /// A window to bring up if the answer is yes.
  final int? raise;

  /// Windows that opened by themselves: minimised (never closed) on "Back".
  final List<int> windows;
}
