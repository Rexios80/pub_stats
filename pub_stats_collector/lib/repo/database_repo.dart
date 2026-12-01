import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_js_interop/admin.dart';
import 'package:firebase_js_interop/admin/database.dart';
import 'package:firebase_js_interop/extensions.dart';
import 'package:pub_stats_collector/model/js_package_data.dart';
import 'package:pub_stats_collector/repo/database_batcher.dart';
import 'package:pub_stats_collector/util/js_utils.dart';
import 'package:pub_stats_core/pub_stats_core.dart';

class DatabaseRepo {
  final _database = FirebaseAdmin.database.getDatabase();

  DatabaseRepo();

  DatabaseBatcher createBatcher() => DatabaseBatcher(_database.ref());

  Future<Map<String, PackageData>> readPackageData() async {
    final snapshot = await _database
        .ref()
        .child('data')
        .once(EventType.value)
        .toDart;
    final raw = snapshot.val();
    if (raw == null || !raw.isA<JSObject>()) return {};

    final root = raw as JSObject;
    final keys = objectKeys(root);
    final result = <String, PackageData>{};
    final length = keys.length;

    for (var i = 0; i < length; i++) {
      final pkg = keys[i].toDart;
      final entryRaw = root[pkg];
      if (entryRaw == null || !entryRaw.isA<JSObject>()) continue;
      final entry = entryRaw as JsPackageData;

      final jsDeps = entry.d;
      final depLen = jsDeps?.length ?? 0;
      final deps = depLen == 0
          ? const <String>{}
          : {for (var j = 0; j < depLen; j++) jsDeps![j].toDart};

      result[pkg] = PackageData(
        publisher: entry.p?.toDart,
        version: entry.v,
        likeCount: entry.lc,
        legacyPopularityScore: entry.ps?.toDartInt,
        popularityScore: entry.ps2?.toDartInt,
        downloadCount: entry.dc?.toDartInt,
        isDiscontinued: entry.id,
        isUnlisted: entry.iu,
        isFlutterFavorite: entry.iff,
        dependents: deps,
        overallRank: entry.n?.toDartInt,
        numDependents: entry.nd?.toDartInt,
      );
    }

    return result;
  }

  Future<void> writeGlobalStats(GlobalStats stats) {
    final batch = JSObject()
      ..['global_stats'] = stats.toJson().toJS
      ..['package_counts/${DateTime.timestamp().secondsSinceEpoch}'] =
          stats.packageCount.toJS;
    return _database.ref().update(batch).toDart;
  }

  /// Map of `uid` to their list of [AlertConfig]s
  Future<Map<String, List<AlertConfig>>> readAlertConfigs() async {
    final data = await _database
        .ref()
        .child('alerts')
        .once(EventType.value)
        .toDart;
    final value = data.val()?.toJson();
    if (value == null) return {};

    return value.map(
      (key, value) => MapEntry(
        key,
        (value as List)
            .cast<Map>()
            .map((e) => e.cast<String, dynamic>())
            .map(AlertConfig.fromJson)
            .toList(),
      ),
    );
  }
}
