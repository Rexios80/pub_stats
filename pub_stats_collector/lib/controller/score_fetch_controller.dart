import 'package:meta/meta.dart';
import 'package:pub_stats_collector/model/pending_alert.dart';
import 'package:pub_stats_collector/repo/alert_handler.dart';
import 'package:pub_stats_collector/repo/database_repo.dart';
import 'package:pub_stats_collector/repo/pub_repo.dart';
import 'package:pub_stats_collector/util/run_workers.dart';
import 'package:pub_stats_core/pub_stats_core.dart';

@immutable
class ScoreFetchController {
  final _pub = PubRepo();
  final DatabaseRepo _database;
  final Future<Map<String, List<AlertConfig>>> _alertConfigsFuture;

  ScoreFetchController(this._database, this._alertConfigsFuture);

  Future<void> fetchScores() async {
    final startTime = DateTime.timestamp();

    final (alertConfigs, previousDataMap, fetched) = await (
      _alertConfigsFuture,
      _database.readPackageData(),
      _pub.fetchAllData(),
    ).wait;

    final now = DateTime.timestamp();
    final hourKey = now.hoursSinceEpoch;
    final secondKey = now.secondsSinceEpoch;
    final batcher = _database.createBatcher();

    var mostDependedName = '';
    var mostDependedCount = 0;
    final pendingAlerts = <PendingAlert>[];

    for (final entry in fetched.entries) {
      final package = entry.package;
      final dependents = fetched.dependentMap[package] ?? const {};
      final numDependents = dependents.length;

      if (numDependents > mostDependedCount) {
        mostDependedCount = numDependents;
        mostDependedName = package;
      }

      final data = PackageData(
        publisher: entry.publisher,
        version: entry.version,
        likeCount: entry.likeCount,
        legacyPopularityScore: entry.legacyPopularityScore,
        popularityScore: entry.popularityScore,
        downloadCount: entry.downloadCount,
        isDiscontinued: entry.isDiscontinued,
        isUnlisted: entry.isUnlisted,
        isFlutterFavorite: entry.isFlutterFavorite,
        dependents: dependents,
        overallRank: entry.overallRank,
        numDependents: numDependents,
      );

      final previousData = previousDataMap[package];
      final diff = data.diffFrom(
        previousData,
        failedPackages: fetched.failedPackages,
      );

      _collectPackageAlerts(
        pendingAlerts,
        alertConfigs: alertConfigs,
        package: package,
        data: data,
        diff: diff,
        grantedPoints: entry.grantedPoints,
        maxPoints: entry.maxPoints,
      );

      // First scan has no previous data (empty diff) — still write a baseline.
      final writeScore =
          previousData == null ||
          diff.containsKey(PackageDataField.likeCount) ||
          diff.containsKey(PackageDataField.popularityScore) ||
          diff.containsKey(PackageDataField.downloadCount);

      final miniScore = writeScore
          ? MiniPackageScore(
              likeCount: data.likeCount,
              legacyPopularityScore: data.legacyPopularityScore,
              popularityScore: data.popularityScore,
              downloadCount: data.downloadCount,
            )
          : null;

      batcher.addPackageUpdate(
        package,
        data: data,
        previousData: previousData,
        score: miniScore,
        diff: _trackedDiff(diff),
        hourKey: hourKey,
        secondKey: secondKey,
      );
    }

    if (mostDependedName.isNotEmpty) {
      print('Most depended package: $mostDependedName');
    }

    final globalStats = GlobalStats(
      packageCount: fetched.packageCount,
      topPackage: fetched.topPackage,
      mostLikedPackage: fetched.mostLikedPackage,
      mostDownloadedPackage: fetched.mostDownloadedPackage,
      mostDependedPackage: mostDependedName,
      lastUpdated: DateTime.timestamp(),
    );

    await (
      batcher.flush().then((_) => _database.writeGlobalStats(globalStats)),
      _sendPendingAlerts(pendingAlerts),
    ).wait;

    print('Global stats:');
    print(globalStats.toJson());

    final duration = DateTime.timestamp().difference(startTime);
    print('Package processing completed in ${duration.inSeconds} seconds');

    await Future.wait([
      for (final config in alertConfigs['.system'] ?? <AlertConfig>[])
        AlertHandler.instance.sendGlobalStatsAlert(
          config: config,
          stats: globalStats,
          duration: duration,
        ),
    ]);
    print('System alerts sent');
  }

  // Don't track diffs for items that have historical data
  PackageDataDiff? _trackedDiff(PackageDataDiff diff) {
    if (diff.isEmpty) return null;
    PackageDataDiff? tracked;
    for (final MapEntry(:key, :value) in diff.entries) {
      if (key.trackDiff) {
        (tracked ??= {})[key] = value;
      }
    }
    return tracked;
  }

  void _collectPackageAlerts(
    List<PendingAlert> pendingAlerts, {
    required Map<String, List<AlertConfig>> alertConfigs,
    required String package,
    required PackageData data,
    required PackageDataDiff diff,
    required int? grantedPoints,
    required int? maxPoints,
  }) {
    // Don't alert for discontinued packages
    if (data.isDiscontinued) return;

    final publisher = data.publisher;
    final packageConfigs = alertConfigs[package];
    final publisherConfigs = publisher == null
        ? null
        : alertConfigs['publisher:$publisher'];
    if (packageConfigs == null && publisherConfigs == null) return;

    final warnings =
        grantedPoints != null && maxPoints != null && grantedPoints < maxPoints
        ? {
            PackageDataField.pubPoints:
                'Only $grantedPoints/$maxPoints pub points',
          }
        : const <PackageDataField, String>{};
    if (diff.isEmpty && warnings.isEmpty) return;

    for (final configs in [?packageConfigs, ?publisherConfigs]) {
      _enqueueAlerts(
        pendingAlerts,
        package: package,
        configs: configs,
        diff: diff,
        warnings: warnings,
      );
    }
  }

  void _enqueueAlerts(
    List<PendingAlert> pendingAlerts, {
    required String package,
    required List<AlertConfig> configs,
    required PackageDataDiff diff,
    required Map<PackageDataField, String> warnings,
  }) {
    for (final config in configs) {
      final filteredChanges = <PackageDataField, Diff>{
        for (final MapEntry(:key, :value) in diff.entries)
          if (!config.ignore.contains(key)) key: value,
      };
      final filteredWarnings = <PackageDataField, String>{
        for (final MapEntry(:key, :value) in warnings.entries)
          if (!config.ignore.contains(key)) key: value,
      };
      if (filteredChanges.isEmpty && filteredWarnings.isEmpty) continue;

      pendingAlerts.add(
        PendingAlert(
          package: package,
          config: config,
          changes: filteredChanges,
          warnings: filteredWarnings,
        ),
      );
    }
  }

  Future<void> _sendPendingAlerts(List<PendingAlert> pendingAlerts) =>
      runWorkers(
        pendingAlerts.length,
        concurrency: 20,
        task: (index, _) async {
          final alert = pendingAlerts[index];
          try {
            await AlertHandler.instance
                .sendPackageAlert(
                  package: alert.package,
                  config: alert.config,
                  changes: alert.changes,
                  warnings: alert.warnings,
                )
                .timeout(
                  const Duration(seconds: 30),
                  onTimeout: () => throw Exception(
                    'Timeout sending alert for ${alert.package}',
                  ),
                );
          } catch (e, s) {
            print('Error sending alert for ${alert.package}: $e');
            print(s);
          }
        },
      );
}
