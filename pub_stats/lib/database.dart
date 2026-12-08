import 'dart:async';
import 'dart:js_interop';

import 'package:pub_stats_core/pub_stats_core.dart';

import 'firebase.dart';
import 'http_client.dart';
import 'models.dart';

class StatsDatabase {
  final _historyPrefetches = <String, Future<HistoryPage>>{};

  String get _apiBase => isLocalhost ? 'http://127.0.0.1:5001/pub-stats-collector/us-central1/api' : '/api';

  DatabaseReference _ref(String path) => firebase.database().ref(path);

  Future<HomeData> home(TimeSpan span) async {
    final json = await fetchJsonMap('$_apiBase/home/${span.name}');
    final globalMap = asStringMap(json['global']);
    if (globalMap.isEmpty) throw Exception('Global stats are unavailable');
    final countsMap = asStringMap(json['counts']);
    final counts = [
      for (final entry in countsMap.entries)
        PackageCount(
          timestamp: DateTimeExtension.fromSecondsSinceEpoch(int.parse(entry.key)),
          count: (entry.value as num).toInt(),
        ),
    ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return HomeData(global: GlobalStats.fromJson(globalMap), counts: counts);
  }

  Future<PackageStats> package(String package, TimeSpan span) async {
    final json = await fetchJsonMap('$_apiBase/package/${Uri.encodeComponent(package)}/${span.name}');
    final scoresMap = asStringMap(json['scores']);
    final snapshots = [
      for (final entry in scoresMap.entries) ScoreSnapshot.fromEntry(entry.key, entry.value),
    ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final badge = PackageBadgeData.fromJson(asStringMap(json['badge']));
    return PackageStats(package: package, stats: snapshots, data: badge);
  }

  void prefetchHistory(String package) {
    if (_historyPrefetches.containsKey(package)) return;
    late final Future<HistoryPage> future;
    future = _fetchHistory(package);
    unawaited(
      future.then(
        (_) {},
        onError: (_) {
          if (identical(_historyPrefetches[package], future)) {
            _historyPrefetches.remove(package);
          }
        },
      ),
    );
    _historyPrefetches[package] = future;
  }

  Future<HistoryPage> history(String package, {String? endBefore}) {
    if (endBefore == null) {
      final prefetched = _historyPrefetches.remove(package);
      if (prefetched != null) return prefetched;
    }
    return _fetchHistory(package, endBefore: endBefore);
  }

  Future<HistoryPage> _fetchHistory(String package, {String? endBefore}) async {
    final encoded = Uri.encodeComponent(package);
    final url = endBefore == null ? '$_apiBase/history/$encoded' : '$_apiBase/history/$encoded/$endBefore';
    final json = await fetchJsonMap(url);
    final diffsMap = asStringMap(json['diffs']);
    final entries = diffsMap.entries.map((entry) {
      final changes = PackageDataDiffExtension.fromJson(asStringMap(entry.value))
        ..removeWhere((_, diff) => diff is SetDiff && !diff.different);
      return HistoryEntry(
        timestamp: DateTimeExtension.fromSecondsSinceEpoch(int.parse(entry.key)),
        changes: changes,
      );
    }).toList()..sort((a, b) => b.timestamp.compareTo(a.timestamp));

    final firstScanRaw = json['firstScan']?.toString();
    final firstScan = firstScanRaw == null || firstScanRaw.isEmpty ? null : timeFromStatKey(firstScanRaw);
    return HistoryPage(entries: entries, firstScan: firstScan);
  }

  Future<List<AlertConfig>> alerts(String uid) async {
    final value = await readValue(_ref('alerts/$uid').once('value'));
    final items = switch (value) {
      List() => value,
      Map() =>
        (value.entries.toList()..sort((a, b) => a.key.toString().compareTo(b.key.toString())))
            .map((entry) => entry.value)
            .toList(),
      _ => const [],
    };
    return [
      for (final item in items)
        if (item is Map) AlertConfig.fromJson(item.cast<String, dynamic>()),
    ];
  }

  Future<void> writeAlerts(String uid, List<AlertConfig> configs) {
    final payload = configs.map((config) => config.toJson()).toList().jsify();
    return _ref('alerts/$uid').set(payload).toDart;
  }
}
