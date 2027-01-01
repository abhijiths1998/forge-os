# Daymark

Forge OS's calendar, in Flutter on `forge_ui` (Forge Glass, the accent,
follows theme changes).

- Month, week, day and agenda views (D/W/M/A; ←/→ to page, T for today,
  N for a new event, / or Ctrl+F to search). Weeks start on the locale's
  first day. Double-click a day or a time slot to add an event there.
- Events: all-day or timed, spanning days, repeating (daily, weekdays,
  weekly, monthly, yearly; RRULE's interval, count and until are kept),
  a reminder, a place and notes. Changing or deleting one occurrence of a
  repeating event asks whether it's just that one (an exception, as
  RECURRENCE-ID/EXDATE) or all of them.
- Calendars: local ones, one `.ics` file each in
  `~/.local/share/forgeos/calendar` (any app can read them; changes made
  there are picked up), subscriptions to an `.ics` address (Google
  Calendar's "Secret address in iCal format", holidays...) fetched every
  hour and read-only, and importing an `.ics` file. Right-click a calendar
  to rename, recolour or remove it.
- Reminders arrive as desktop notifications, with the window closed too. A
  minute after it is closed the app quits to a small waiting process (the
  same program, with no window, Flutter or GTK), which is also all that
  starts at login (`daymark --background`, `/etc/xdg/autostart`). It starts
  the app, hidden, when a reminder or a subscription's fetch is due, after
  suspend or a change of the clock or time zone if one is, when a calendar
  file changes, and at least once a day. `daymark` shows the window from
  either state. What fell due while nothing ran is sent once, up to eight
  days back, and of a repeating event only the latest. The app leaves the waiting process its next moment in
  `~/.local/share/daymark/wake` (`lib/wake.dart`).

`lib/ics.dart` is the iCalendar reader/writer and repeat expansion, tested
in `test/ics_test.dart` (`flutter test`). Times given with a TZID are read
as local time, right for calendars in this machine's time zone.

Build: `flutter build linux --release --no-tree-shake-icons`; try it with
`utils/dev-install-app.sh daymark`.
