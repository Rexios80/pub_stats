import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:fetch_client/fetch_client.dart';
import 'package:pub_api_client/pub_api_client.dart' hide Credentials;
import 'package:pub_stats_collector/credential/credentials.ops.dart';
import 'package:pub_stats_collector/model/pub_api_types.dart';
import 'package:pub_stats_collector/model/pub_fetch_result.dart';
import 'package:pub_stats_collector/service/http2_pool.dart';
import 'package:pub_stats_collector/util/js_utils.dart';
import 'package:pub_stats_collector/util/run_workers.dart';

class PubRepo {
  static const _printInterval = 5000;
  static const _catalogPageSize = 100;
  static const _catalogSessions = 2;
  static const _catalogConcurrency = 160;
  static const _scoreSessions = 24;
  static const _scoreConcurrency = 2160;

  final _fetchClient = PubClient(
    client: FetchClient(),
    userAgent: Credentials.userAgent,
  );

  static int _byDownloads(RankedPackage a, RankedPackage b) {
    final cmp = (b.downloadCount ?? 0).compareTo(a.downloadCount ?? 0);
    return cmp != 0 ? cmp : a.package.compareTo(b.package);
  }

  static int _byLikes(RankedPackage a, RankedPackage b) {
    final cmp = b.likeCount.compareTo(a.likeCount);
    return cmp != 0 ? cmp : a.package.compareTo(b.package);
  }

  static int _byOverallScore(RankedPackage a, RankedPackage b) {
    final cmp = b.overallScore.compareTo(a.overallScore);
    return cmp != 0 ? cmp : a.package.compareTo(b.package);
  }

  static void _rankEntries(List<RankedPackage> entries) {
    final count = entries.length;
    if (count == 0) return;

    entries.sort(_byDownloads);
    for (var i = 0; i < count; i++) {
      final score = (count - i) / count;
      entries[i]
        ..downloadScore = score
        ..popularityScore = (score * 100).round();
    }

    entries.sort(_byLikes);
    for (var i = 0; i < count; i++) {
      entries[i]
        ..likeScore = (count - i) / count
        ..computeOverallScore();
    }

    entries.sort(_byOverallScore);
    for (var i = 0; i < count; i++) {
      entries[i].overallRank = i;
    }
  }

  Future<PubFetchResult> fetchAllData() async {
    final catalogPool = Http2Pool(
      'https://pub.dev',
      userAgent: Credentials.userAgent,
      sessionCount: _catalogSessions,
    );
    final scorePool = Http2Pool(
      'https://pub.dev',
      userAgent: Credentials.userAgent,
      sessionCount: _scoreSessions,
    );

    try {
      final packages = await _fetchClient.packageNames();
      print('Fetched ${packages.length} package names');

      final catalog = <String, LatestPackage>{};
      final scores = List<ParsedScore?>.filled(packages.length, null);

      await (
        _fetchCatalogAndMissing(catalogPool, packages, catalog),
        _fetchAllScores(scorePool, packages, scores),
      ).wait;
      print('Fetched all data');

      var mostLikedName = '';
      var mostLikedCount = 0;
      var mostDownloadedName = '';
      var mostDownloadedCount = 0;

      final entries = <RankedPackage>[];
      final dependentMap = <String, Set<String>>{};
      final failedPackages = <String>{};

      for (var i = 0; i < packages.length; i++) {
        final package = packages[i];
        final latest = catalog[package];
        final score = scores[i];
        if (latest == null || score == null) {
          failedPackages.add(package);
          continue;
        }

        final likeCount = score.likeCount;
        if (likeCount > mostLikedCount) {
          mostLikedCount = likeCount;
          mostLikedName = package;
        }

        final downloadCount = score.downloadCount ?? 0;
        if (downloadCount > mostDownloadedCount) {
          mostDownloadedCount = downloadCount;
          mostDownloadedName = package;
        }

        for (final dependency in latest.dependencies) {
          (dependentMap[dependency] ??= {}).add(package);
        }

        entries.add(
          RankedPackage(
            package: package,
            version: latest.version,
            publisher: score.publisher,
            likeCount: likeCount,
            legacyPopularityScore: score.legacyPopularityScore,
            downloadCount: score.downloadCount,
            grantedPoints: score.grantedPoints,
            maxPoints: score.maxPoints,
            isDiscontinued: score.isDiscontinued,
            isFlutterFavorite: score.isFlutterFavorite,
            isUnlisted: score.isUnlisted,
          ),
        );
      }

      catalog.clear();

      if (mostLikedName.isNotEmpty) {
        print('Most liked package: $mostLikedName');
      }
      if (mostDownloadedName.isNotEmpty) {
        print('Most downloaded package: $mostDownloadedName');
      }

      _rankEntries(entries);
      final topPackage = entries.isEmpty ? 'N/A' : entries.first.package;

      return PubFetchResult(
        packageCount: packages.length,
        topPackage: topPackage,
        mostLikedPackage: mostLikedName,
        mostDownloadedPackage: mostDownloadedName,
        entries: entries,
        dependentMap: dependentMap,
        failedPackages: failedPackages,
      );
    } finally {
      catalogPool.close();
      scorePool.close();
    }
  }

  Future<void> _fetchCatalogAndMissing(
    Http2Pool pool,
    List<String> packages,
    Map<String, LatestPackage> catalog,
  ) async {
    final lastPage = (packages.length / _catalogPageSize).ceil();

    await runWorkers(
      lastPage,
      concurrency: _catalogConcurrency,
      task: (index, worker) async {
        final page = index + 1;
        try {
          final response = await pool.getJson(
            '/api/packages?page=$page',
            slot: worker,
            gzip: true,
          );
          // The name list can be a page ahead of the catalog
          if (response.statusCode == 400) return;
          if (response.statusCode != 200 || response.json == null) {
            throw Exception(
              'Package list request failed for page $page (${response.statusCode})',
            );
          }

          final pagePackages = (response.json! as JsCatalogPage).packages;
          final length = pagePackages.length;
          for (var i = 0; i < length; i++) {
            final pkg = pagePackages[i];
            catalog[pkg.name] = _parseLatest(pkg.latest);
          }
        } catch (e) {
          // Packages on a failed page are fetched individually
          print('Error fetching package list page $page: $e');
        }
      },
    );

    final missing = [
      for (final package in packages)
        if (!catalog.containsKey(package)) package,
    ];
    print('${missing.length} packages are missing from the package catalog');

    await runWorkers(
      missing.length,
      concurrency: _catalogConcurrency,
      task: (index, worker) async {
        final package = missing[index];
        try {
          final response = await pool.getJson(
            '/api/packages/$package',
            slot: worker,
            gzip: true,
          );
          if (response.statusCode != 200 || response.json == null) {
            throw Exception(
              'Package info request failed for $package (${response.statusCode})',
            );
          }
          final pkg = response.json! as JsCatalogPackage;
          catalog[package] = _parseLatest(pkg.latest);
        } catch (e, s) {
          print('Error fetching data for $package: $e');
          print(s);
        }
      },
    );
  }

  Future<void> _fetchAllScores(
    Http2Pool pool,
    List<String> packages,
    List<ParsedScore?> scores,
  ) async {
    var fetched = 0;

    await runWorkers(
      packages.length,
      concurrency: _scoreConcurrency,
      task: (index, worker) async {
        final package = packages[index];
        try {
          final response = await pool.getJson(
            '/api/packages/$package/score',
            slot: worker,
          );
          if (response.statusCode != 200 || response.json == null) {
            throw Exception(
              'Package score request failed for $package (${response.statusCode})',
            );
          }
          scores[index] = _parseScore(response.json! as JsPackageScore);

          fetched++;
          if (fetched % _printInterval == 0) {
            print('Fetched $fetched/${packages.length} packages');
          }
        } catch (e, s) {
          print('Error fetching data for $package: $e');
          print(s);
        }
      },
    );
  }

  LatestPackage _parseLatest(JsLatestPackage latest) {
    final pubspec = latest.pubspec;
    Set<String>? deps;

    void collect(String key) {
      final raw = pubspec[key];
      if (raw == null || !raw.isA<JSObject>() || raw.isA<JSArray<JSAny?>>()) {
        return;
      }
      final keys = objectKeys(raw as JSObject);
      final length = keys.length;
      if (length == 0) return;
      final target = deps ??= {};
      for (var i = 0; i < length; i++) {
        target.add(keys[i].toDart);
      }
    }

    collect('dependencies');
    collect('dev_dependencies');

    return LatestPackage(
      version: latest.version,
      dependencies: deps ?? const {},
    );
  }

  ParsedScore _parseScore(JsPackageScore raw) {
    final popularityScore = raw.popularityScore?.toDartDouble;
    final legacyPopularityScore = popularityScore == null
        ? null
        : (popularityScore * 100).round();

    String? publisher;
    var isFlutterFavorite = false;
    var isDiscontinued = false;
    var isUnlisted = false;
    final tags = raw.tags;
    if (tags != null) {
      final length = tags.length;
      for (var i = 0; i < length; i++) {
        final tag = tags[i].toDart;
        if (publisher == null && tag.startsWith('publisher:')) {
          publisher = tag.substring('publisher:'.length);
        } else if (tag == 'is:flutter-favorite') {
          isFlutterFavorite = true;
        } else if (tag == 'is:discontinued') {
          isDiscontinued = true;
        } else if (tag == 'is:unlisted') {
          isUnlisted = true;
        }
      }
    }

    return ParsedScore(
      grantedPoints: raw.grantedPoints?.toDartInt,
      maxPoints: raw.maxPoints?.toDartInt,
      likeCount: raw.likeCount,
      legacyPopularityScore: legacyPopularityScore,
      downloadCount: raw.downloadCount30Days?.toDartInt,
      publisher: publisher,
      isFlutterFavorite: isFlutterFavorite,
      isDiscontinued: isDiscontinued,
      isUnlisted: isUnlisted,
    );
  }
}
