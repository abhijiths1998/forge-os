// Sizes, dates and paths as the window writes them.

String size(num bytes) {
  if (bytes < 1000) return '${bytes.round()} B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble(), i = -1;
  do {
    v /= 1000;
    i++;
  } while (v >= 999.5 && i < units.length - 1);
  return '${v >= 99.5 ? v.round() : v.toStringAsFixed(1)} ${units[i]}';
}

String many(int n, String one, [String? more]) => '$n ${n == 1 ? one : more ?? '${one}s'}';

/// The last part of a path.
String leaf(String path) {
  final parts = path.split('/').where((p) => p.isNotEmpty).toList();
  return parts.isEmpty ? '/' : parts.last;
}

/// A path with the home folder written "~".
String short(String path, String home) =>
    path == home ? '~' : (home.isNotEmpty && path.startsWith('$home/') ? '~${path.substring(home.length)}' : path);

/// Whether [path] is [dir] or lies in it.
bool within(String path, String dir) => path == dir || path.startsWith(dir.endsWith('/') ? dir : '$dir/');

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// "Today, 20:14", "25 December", "3 May 2025".
String when(int seconds, {DateTime? now}) {
  final t = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  final n = now ?? DateTime.now();
  final clock = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (t.year == n.year && t.month == n.month && t.day == n.day) return 'Today, $clock';
  final date = '${t.day} ${_months[t.month - 1]}${t.year == n.year ? '' : ' ${t.year}'}';
  return '$date, $clock';
}

String daysAgo(int days) => switch (days) {
  <= 0 => 'Today',
  1 => 'Yesterday',
  _ => '$days days ago',
};
