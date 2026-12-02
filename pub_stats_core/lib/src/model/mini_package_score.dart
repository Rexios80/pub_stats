import 'package:equatable/equatable.dart';

/// Optimize the storage used by package scores.
///
/// Wire format is a compact CSV string:
/// `"likeCount,legacyPopularity,popularity,downloads"`.
/// Absent optionals are empty strings and trailing empty fields are omitted.
class MiniPackageScore extends Equatable {
  /// Like count
  final int likeCount;

  /// Old popularity score calculated by pub
  final int? legacyPopularityScore;

  /// New popularity score calculated by pub_stats
  final int? popularityScore;

  /// Download count
  final int? downloadCount;

  const MiniPackageScore({
    required this.likeCount,
    required this.legacyPopularityScore,
    required this.popularityScore,
    required this.downloadCount,
  });

  factory MiniPackageScore.fromJson(String json) {
    final parts = json.split(',');
    int? decode(int index) => index < parts.length && parts[index].isNotEmpty
        ? int.parse(parts[index])
        : null;

    return MiniPackageScore(
      likeCount: int.parse(parts[0]),
      legacyPopularityScore: decode(1),
      popularityScore: decode(2),
      downloadCount: decode(3),
    );
  }

  String toJson() {
    if (downloadCount != null) {
      return '$likeCount,${legacyPopularityScore ?? ''},${popularityScore ?? ''},$downloadCount';
    }
    if (popularityScore != null) {
      return '$likeCount,${legacyPopularityScore ?? ''},$popularityScore';
    }
    if (legacyPopularityScore != null) {
      return '$likeCount,$legacyPopularityScore';
    }
    return '$likeCount';
  }

  @override
  List<Object?> get props => [
    likeCount,
    legacyPopularityScore,
    popularityScore,
    downloadCount,
  ];
}
