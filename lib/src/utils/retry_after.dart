const List<String> _months = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

final RegExp _httpDate = RegExp(
  r'^\w{3}, (\d{2}) (\w{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$',
);

const Duration _longest = Duration(days: 1);

/// Reads a `Retry-After` header: a number of seconds, or an HTTP date.
///
/// Returns `null` when the header is missing or cannot be read, and never
/// more than one day. [now] is only needed in tests.
Duration? parseRetryAfter(String? value, {DateTime? now}) {
  if (value == null) return null;
  final text = value.trim();

  final seconds = double.tryParse(text);
  if (seconds != null) {
    if (seconds.isNaN || seconds < 0) return null;
    if (seconds >= _longest.inSeconds) return _longest;
    return Duration(milliseconds: (seconds * 1000).ceil());
  }

  final match = _httpDate.firstMatch(text);
  if (match == null) return null;
  final month = _months.indexOf(match.group(2)!) + 1;
  if (month == 0) return null;
  final at = DateTime.utc(
    int.parse(match.group(3)!),
    month,
    int.parse(match.group(1)!),
    int.parse(match.group(4)!),
    int.parse(match.group(5)!),
    int.parse(match.group(6)!),
  );
  final wait = at.difference((now ?? DateTime.now()).toUtc());
  if (wait.isNegative) return Duration.zero;
  return wait > _longest ? _longest : wait;
}
