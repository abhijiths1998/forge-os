// How many app icons each workspace in the panel's minimap shows, so that it
// never runs into the clock: at most four, fewer as room runs out, the rest
// counted ("+3").

/// Sizes in logical px (s.css .ws / .app).
const minimapIcon = 20.0, minimapIconGap = 4.0, minimapPad = 6.0, minimapGap = 7.0;

/// An empty workspace, and the "+n" after a capped one.
const minimapEmpty = 32.0, minimapMore = 22.0, minimapPlus = 26.0;

/// The width of one workspace holding `count` windows with at most `cap`
/// icons shown. With a cap of 0 only the number is shown.
double workspaceWidth(int count, int cap) {
  if (count == 0) return minimapEmpty;
  if (cap == 0) return minimapPad * 2 + minimapMore;
  final shown = count < cap ? count : cap;
  final more = count > cap ? minimapIconGap + minimapMore : 0.0;
  return minimapPad * 2 + shown * minimapIcon + (shown - 1) * minimapIconGap + more;
}

/// The whole map: the workspaces and the plus.
double minimapWidth(List<int> counts, int cap) =>
    counts.fold(0.0, (w, n) => w + workspaceWidth(n, cap) + minimapGap) + minimapPlus;

/// The largest cap (4 down to 0) with which `counts` fit in `room`. 0 may
/// still not fit on a tiny screen: the map then scrolls.
int minimapCap(List<int> counts, double room) {
  for (var cap = 4; cap > 0; cap--) {
    if (minimapWidth(counts, cap) <= room) return cap;
  }
  return 0;
}

/// The workspace a new one opens as: the first of 1..10 with nothing on it
/// (and not the one already shown), or null when all ten are taken.
int? nextWorkspace(Set<int> used, int active) {
  for (var i = 1; i <= 10; i++) {
    if (!used.contains(i) && i != active) return i;
  }
  return null;
}
