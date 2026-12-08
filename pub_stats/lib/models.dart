import 'package:pub_stats_core/pub_stats_core.dart';

const chartColors = [
  '#5AB3F0',
  '#8884d8',
  '#82ca9d',
  '#ffc658',
  '#d0ed57',
  '#ffa726',
  '#ec407a',
  '#ab47bc',
  '#26a69a',
  '#8d6e63',
  '#bdbdbd',
];

enum TimeSpan {
  week(7, 'Week'),
  month(30, 'Month'),
  quarter(90, 'Quarter'),
  year(365, 'Year'),
  all(null, 'All');

  const TimeSpan(this.days, this.label);

  final int? days;
  final String label;

  bool contains(DateTime date) {
    final days = this.days;
    if (days == null) return true;
    return DateTime.timestamp().difference(date).inDays <= days;
  }

  DateTime get start {
    final days = this.days;
    if (days == null) return DateTime.fromMillisecondsSinceEpoch(0);
    final now = DateTime.timestamp();
    return DateTime(now.year, now.month, now.day).subtract(Duration(days: days));
  }

  String get hoursStart => start.hoursSinceEpoch.toString();

  String get secondsStart => start.secondsSinceEpoch.toString();
}

enum ThemePreference { system, dark, light }

class ScoreSnapshot {
  const ScoreSnapshot({required this.timestamp, required this.score});

  final DateTime timestamp;
  final MiniPackageScore score;

  factory ScoreSnapshot.fromEntry(String key, Object? value) {
    return ScoreSnapshot(
      timestamp: timeFromStatKey(key),
      score: MiniPackageScore.fromJson(value as String),
    );
  }

  factory ScoreSnapshot.fromJson(Map<String, dynamic> json) {
    return ScoreSnapshot(
      timestamp: DateTime.fromMillisecondsSinceEpoch((json['t'] as num).toInt()),
      score: MiniPackageScore.fromJson(json['s'] as String),
    );
  }

  Map<String, dynamic> toJson() => {'t': timestamp.millisecondsSinceEpoch, 's': score.toJson()};
}

/// Score keys are hours since epoch, except older exports that used unix seconds.
DateTime timeFromStatKey(String key) {
  final value = int.parse(key);
  return value >= 1000000000
      ? DateTimeExtension.fromSecondsSinceEpoch(value)
      : DateTimeExtension.fromHoursSinceEpoch(value);
}

bool statKeyIsSeconds(String key) => int.parse(key) >= 1000000000;

class PackageCount {
  const PackageCount({required this.timestamp, required this.count});

  final DateTime timestamp;
  final int count;
}

class PackageBadgeData {
  const PackageBadgeData({this.popularityScore, this.overallRank, this.numDependents});

  final int? popularityScore;
  final int? overallRank;
  final int? numDependents;

  factory PackageBadgeData.fromJson(Map<String, dynamic> json) {
    return PackageBadgeData(
      popularityScore: (json['ps2'] as num?)?.toInt(),
      overallRank: (json['n'] as num?)?.toInt(),
      numDependents: (json['nd'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
    'ps2': ?popularityScore,
    'n': ?overallRank,
    'nd': ?numDependents,
  };
}

class HomeData {
  const HomeData({required this.global, required this.counts});

  final GlobalStats global;
  final List<PackageCount> counts;
}

class HistoryPage {
  const HistoryPage({required this.entries, this.firstScan});

  final List<HistoryEntry> entries;
  final DateTime? firstScan;
}

class PackageStats {
  const PackageStats({required this.package, required this.stats, required this.data});

  final String package;
  final List<ScoreSnapshot> stats;
  final PackageBadgeData data;
}

class HistoryEntry {
  const HistoryEntry({required this.timestamp, required this.changes});

  final DateTime timestamp;
  final PackageDataDiff changes;
}

class Account {
  const Account({required this.uid, required this.name, required this.photoUrl});

  final String uid;
  final String? name;
  final String? photoUrl;
}

class SnackMessage {
  const SnackMessage({required this.text, this.actionLabel, this.action});

  final String text;
  final String? actionLabel;
  final void Function()? action;
}

Map<String, dynamic> asStringMap(Object? value) {
  if (value is! Map) return {};
  return value.map((key, item) => MapEntry(key.toString(), item));
}
