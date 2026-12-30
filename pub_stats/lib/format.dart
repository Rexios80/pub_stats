import 'package:pub_stats_core/pub_stats_core.dart';

extension PackageDataFieldLabel on PackageDataField {
  String get label => switch (this) {
    PackageDataField.likeCount => 'Likes',
    PackageDataField.popularityScore => 'Popularity',
    PackageDataField.downloadCount => 'Downloads',
    PackageDataField.isDiscontinued => 'Discontinued',
    PackageDataField.isUnlisted => 'Unlisted',
    PackageDataField.isFlutterFavorite => 'Flutter Favorite',
    PackageDataField.pubPoints => 'Pub points',
    _ => titleCase(name),
  };
}

String titleCase(String input) {
  final spaced = input.replaceAllMapped(
    RegExp(r'([a-z0-9])([A-Z])'),
    (match) => '${match[1]} ${match[2]}',
  );
  return spaced
      .split(RegExp(r'[_\s]+'))
      .where((part) => part.isNotEmpty)
      .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
      .join(' ');
}

String formatNumber(num value) {
  final negative = value < 0;
  final digits = value.abs().round().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return negative ? '-$buffer' : buffer.toString();
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String chartDate(DateTime date) {
  final local = date.toLocal();
  return '${_months[local.month - 1]} ${local.day}, ${local.year}';
}

String shortDate(DateTime date) {
  final local = date.toLocal();
  final month = local.month.toString().padLeft(2, '0');
  final day = local.day.toString().padLeft(2, '0');
  final year = (local.year % 100).toString().padLeft(2, '0');
  return '$month/$day/$year';
}

String timeAgo(DateTime date) {
  final diff = DateTime.now().difference(date);
  if (diff.isNegative || diff.inSeconds < 45) return 'just now';
  if (diff.inMinutes < 60) return _ago(diff.inMinutes, 'minute');
  if (diff.inHours < 24) return _ago(diff.inHours, 'hour');
  if (diff.inDays < 30) return _ago(diff.inDays, 'day');
  if (diff.inDays < 365) return _ago(diff.inDays ~/ 30, 'month');
  return _ago(diff.inDays ~/ 365, 'year');
}

String _ago(int count, String unit) => '$count $unit${count == 1 ? '' : 's'} ago';
