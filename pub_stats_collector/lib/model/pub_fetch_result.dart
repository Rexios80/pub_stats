import 'dart:math' as math;

class RankedPackage({
  required final String package,
  required final String version,
  required final String? publisher,
  required final int likeCount,
  required final int? legacyPopularityScore,
  required final int? downloadCount,
  required final int? grantedPoints,
  required final int? maxPoints,
  required final bool isDiscontinued,
  required final bool isFlutterFavorite,
  required final bool isUnlisted,
}) {
  var downloadScore = 0.0;
  var likeScore = 0.0;
  var overallScore = 0.0;
  var popularityScore = 0;
  var overallRank = 0;

  /// https://github.com/dart-lang/pub-dev/blob/6ed6450a3d13d7cf2a8def2b21932ac133b359d4/app/lib/search/mem_index.dart#L316
  void computeOverallScore() {
    final popularity = (downloadScore + likeScore) / 2;
    final points = (grantedPoints ?? 0) / math.max(1, maxPoints ?? 0);
    overallScore = popularity * 0.5 + points * 0.5;
  }
}

class PubFetchResult({
  required final int packageCount,
  required final String topPackage,
  required final String mostLikedPackage,
  required final String mostDownloadedPackage,
  required final List<RankedPackage> entries,
  required final Map<String, Set<String>> dependentMap,
  required final Set<String> failedPackages,
});
