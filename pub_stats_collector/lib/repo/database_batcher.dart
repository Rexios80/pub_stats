import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_js_interop/admin/database.dart';
import 'package:firebase_js_interop/extensions.dart';
import 'package:pub_stats_core/pub_stats_core.dart';

class DatabaseBatcher {
  static const _maxBatchEntries = 3000;
  static const _maxBatchWeight = 20000;

  static bool _setsEqual(Set<String> a, Set<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final item in a) {
      if (!b.contains(item)) return false;
    }
    return true;
  }

  final Reference _root;
  var _batch = JSObject();
  var _count = 0;
  var _weight = 0;
  final _inFlight = <Future<void>>[];

  DatabaseBatcher(this._root);

  void _set(String path, JSAny? value, {int weight = 1}) {
    if (_count > 0 &&
        (_count >= _maxBatchEntries || _weight + weight > _maxBatchWeight)) {
      _flushBatch();
    }
    _batch[path] = value;
    _count++;
    _weight += weight;
    if (_count >= _maxBatchEntries || _weight >= _maxBatchWeight) {
      _flushBatch();
    }
  }

  void _flushBatch() {
    if (_count == 0) return;
    _inFlight.add(_root.update(_batch).toDart);
    _batch = JSObject();
    _count = 0;
    _weight = 0;
  }

  void addPackageUpdate(
    String package, {
    required PackageData data,
    required PackageData? previousData,
    MiniPackageScore? score,
    PackageDataDiff? diff,
    required int hourKey,
    required int secondKey,
  }) {
    _addDataUpdates(package, data, previousData, writeDownloads: score != null);

    // Store as hours since epoch to save space
    if (score != null) {
      _set('stats/$package/$hourKey', score.toJson().toJS);
    }
    if (diff != null) {
      final dependentsDiff = diff[PackageDataField.dependents];
      final diffWeight = dependentsDiff is SetDiff
          ? 1 + dependentsDiff.added.length + dependentsDiff.removed.length
          : 1;
      _set('diffs/$package/$secondKey', diff.toJson().toJS, weight: diffWeight);
    }
  }

  void _addDataUpdates(
    String package,
    PackageData data,
    PackageData? previousData, {
    required bool writeDownloads,
  }) {
    if (previousData == null) {
      _set(
        'data/$package',
        data.toJson().toJS,
        weight: 1 + data.dependents.length,
      );
      return;
    }

    if (data.publisher != previousData.publisher) {
      _set('data/$package/p', data.publisher?.toJS);
    }
    if (data.version != previousData.version) {
      _set('data/$package/v', data.version.toJS);
    }
    if (data.likeCount != previousData.likeCount) {
      _set('data/$package/lc', data.likeCount.toJS);
    }
    if (data.legacyPopularityScore != previousData.legacyPopularityScore) {
      _set('data/$package/ps', data.legacyPopularityScore?.toJS);
    }
    if (data.popularityScore != previousData.popularityScore) {
      _set('data/$package/ps2', data.popularityScore?.toJS);
    }
    if (writeDownloads && data.downloadCount != previousData.downloadCount) {
      _set('data/$package/dc', data.downloadCount?.toJS);
    }
    if (data.isDiscontinued != previousData.isDiscontinued) {
      _set('data/$package/id', data.isDiscontinued.toJS);
    }
    if (data.isUnlisted != previousData.isUnlisted) {
      _set('data/$package/iu', data.isUnlisted.toJS);
    }
    if (data.isFlutterFavorite != previousData.isFlutterFavorite) {
      _set('data/$package/iff', data.isFlutterFavorite.toJS);
    }
    if (data.overallRank != previousData.overallRank) {
      _set('data/$package/n', data.overallRank?.toJS);
    }
    if (data.numDependents != previousData.numDependents) {
      _set('data/$package/nd', data.numDependents?.toJS);
    }

    final dataDeps = data.dependents;
    if (!_setsEqual(dataDeps, previousData.dependents)) {
      if (dataDeps.isEmpty) {
        _set('data/$package/d', null);
      } else {
        _set(
          'data/$package/d',
          [for (final dep in dataDeps) dep.toJS].toJS,
          weight: 1 + dataDeps.length,
        );
      }
    }
  }

  Future<void> flush() {
    _flushBatch();
    return Future.wait(_inFlight);
  }
}
