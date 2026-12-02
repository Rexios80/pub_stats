import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:pub_stats_core/src/model/diff.dart';

part 'package_data.freezed.dart';
part 'package_data.g.dart';

@immutable
@freezed
sealed class PackageData with _$PackageData {
  const PackageData._();

  const factory PackageData({
    @JsonKey(name: 'p') String? publisher,
    @JsonKey(name: 'v') required String version,
    @JsonKey(name: 'lc') required int likeCount,
    @JsonKey(name: 'ps') required int? legacyPopularityScore,
    @JsonKey(name: 'ps2') int? popularityScore,
    @JsonKey(name: 'dc') required int? downloadCount,
    @JsonKey(name: 'id') required bool isDiscontinued,
    @JsonKey(name: 'iu') required bool isUnlisted,
    @JsonKey(name: 'iff') required bool isFlutterFavorite,
    @JsonKey(name: 'd') @Default({}) Set<String> dependents,
    @JsonKey(name: 'n') int? overallRank,
    // Store this separately to save bandwidth when creating badges
    @JsonKey(name: 'nd') int? numDependents,
  }) = _PackageData;

  factory PackageData.fromJson(Map<String, dynamic> json) =>
      _$PackageDataFromJson(json);

  PackageDataDiff diffFrom(
    PackageData? before, {
    required Set<String> failedPackages,
  }) {
    if (before == null) return {};

    final downloadDiff = before.downloadCount != downloadCount
        ? LargeNumDiff(before.downloadCount, downloadCount)
        : null;
    final dependentsDiff = _diffDependents(
      before.dependents,
      dependents,
      failedPackages,
    );

    return {
      if (before.publisher != publisher)
        PackageDataField.publisher: StringDiff(before.publisher, publisher),
      if (before.version != version)
        PackageDataField.version: StringDiff(before.version, version),
      if (before.likeCount != likeCount)
        PackageDataField.likeCount: StringDiff(before.likeCount, likeCount),
      if (before.popularityScore != popularityScore)
        PackageDataField.popularityScore: StringDiff(
          before.popularityScore,
          popularityScore,
        ),
      if (downloadDiff != null && downloadDiff.different)
        PackageDataField.downloadCount: downloadDiff,
      if (before.isDiscontinued != isDiscontinued)
        PackageDataField.isDiscontinued: StringDiff(
          before.isDiscontinued,
          isDiscontinued,
        ),
      if (before.isUnlisted != isUnlisted)
        PackageDataField.isUnlisted: StringDiff(before.isUnlisted, isUnlisted),
      if (before.isFlutterFavorite != isFlutterFavorite)
        PackageDataField.isFlutterFavorite: StringDiff(
          before.isFlutterFavorite,
          isFlutterFavorite,
        ),
      PackageDataField.dependents: ?dependentsDiff,
    };
  }

  static SetDiff? _diffDependents(
    Set<String> before,
    Set<String> after,
    Set<String> failedPackages,
  ) {
    // Do not count dependent removal for packages that failed to fetch
    final hasFailed = failedPackages.isNotEmpty;
    Set<Object>? added;
    for (final dep in after) {
      if (!before.contains(dep)) (added ??= {}).add(dep);
    }
    Set<Object>? removed;
    for (final dep in before) {
      if (!after.contains(dep) &&
          (!hasFailed || !failedPackages.contains(dep))) {
        (removed ??= {}).add(dep);
      }
    }
    if (added == null && removed == null) return null;
    return SetDiff.fromParts(
      added: added ?? const {},
      removed: removed ?? const {},
    );
  }
}

enum PackageDataField {
  publisher,
  version,
  likeCount,
  popularityScore,
  downloadCount,
  isDiscontinued,
  isUnlisted,
  isFlutterFavorite,
  dependents,

  // Extra fields not actually on the PackageData model
  pubPoints;

  bool get trackDiff => switch (this) {
    publisher ||
    version ||
    isDiscontinued ||
    isUnlisted ||
    isFlutterFavorite ||
    dependents => true,
    // Don't track diffs for items that have historical data
    likeCount || popularityScore || downloadCount || pubPoints => false,
  };

  Diff diffFromJson(Map<String, dynamic> json) => switch (this) {
    publisher ||
    version ||
    likeCount ||
    popularityScore ||
    isDiscontinued ||
    isUnlisted ||
    isFlutterFavorite => StringDiff.fromJson(json),
    downloadCount => LargeNumDiff.fromJson(json),
    dependents => SetDiff.fromJson(json),
    pubPoints => throw UnimplementedError(),
  };
}

typedef PackageDataDiff = Map<PackageDataField, Diff>;

extension PackageDataDiffExtension on PackageDataDiff {
  static Map<PackageDataField, Diff> fromJson(Map<String, dynamic> json) {
    final fields = PackageDataField.values.asNameMap();
    final result = <PackageDataField, Diff>{};
    for (final MapEntry(:key, :value) in json.entries) {
      final field = fields[key];
      if (field == null) continue;
      result[field] = field.diffFromJson(
        (value as Map).cast<String, dynamic>(),
      );
    }
    return result;
  }

  Map<String, dynamic> toJson() => map((k, v) => MapEntry(k.name, v.toJson()));
}
