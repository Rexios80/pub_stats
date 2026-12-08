import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_js_interop/admin/database.dart';
import 'package:firebase_js_interop/express.dart' as express;
import 'package:firebase_js_interop/functions/https.dart';
import 'package:pub_stats_collector/util/js_utils.dart';
import 'package:pub_stats_core/pub_stats_core.dart';

const _cacheOk =
    'public, max-age=300, s-maxage=3600, stale-while-revalidate=43200';
const _cacheNotFound = 'public, max-age=60, s-maxage=300';
const _cacheBadRequest = 'public, max-age=86400, s-maxage=86400';
const _cacheNoStore = 'no-store';

/// Hour keys stay below 1e9. This end bound keeps legacy unix-second keys out of
/// the hour-key query so a miss can fall back to the seconds format.
const _maxHourKey = '999999999';

const _spanDays = <String, int?>{
  'week': 7,
  'month': 30,
  'quarter': 90,
  'year': 365,
  'all': null,
};

final _homeRoute = RegExp(r'^/home/(week|month|quarter|year|all)$');
final _packageRoute = RegExp(
  r'^/package/([a-z0-9_]{1,64})/(week|month|quarter|year|all)$',
);
final _historyRoute = RegExp(r'^/history/([a-z0-9_]{1,64})(?:/(\d{1,12}))?$');

Future<void> handleApi(
  Database database,
  Request request,
  express.Response response,
) async {
  final method = request.method.toUpperCase();
  if (method != 'GET' && method != 'HEAD') {
    response
        .setHeader('Allow', 'GET, HEAD')
        .setHeader('Cache-Control', _cacheNoStore)
        .status(405)
        .json(_error('Method not allowed'));
    return;
  }

  final rawPath = request.path;
  final path = rawPath == '/api'
      ? '/'
      : rawPath.startsWith('/api/')
      ? rawPath.substring(4)
      : rawPath;

  try {
    if (_homeRoute.firstMatch(path) case final match?) {
      if (match[1] case final span?) {
        await _handleHome(database, response, _spanDays[span]);
        return;
      }
    }

    if (_packageRoute.firstMatch(path) case final match?) {
      if ((match[1], match[2]) case (final package?, final span?)) {
        await _handlePackage(database, response, package, _spanDays[span]);
        return;
      }
    }

    if (_historyRoute.firstMatch(path) case final match?) {
      if (match[1] case final package?) {
        await _handleHistory(database, response, package, endBefore: match[2]);
        return;
      }
    }

    response
        .setHeader('Cache-Control', _cacheBadRequest)
        .status(404)
        .json(_error('Not found'));
  } catch (e) {
    print('API error for $path: $e');
    response
        .setHeader('Cache-Control', _cacheNoStore)
        .status(500)
        .json(_error('Internal error'));
  }
}

Future<void> _handleHome(
  Database database,
  express.Response response,
  int? days,
) async {
  final start = _spanStart(days).secondsSinceEpoch.toString();
  final (globalSnap, countsSnap) = await (
    database.ref('global_stats'.toJS).once(EventType.value).toDart,
    database
        .ref('package_counts'.toJS)
        .orderByKey()
        .startAt(start.toJS)
        .once(EventType.value)
        .toDart,
  ).wait;

  if (!globalSnap.exists()) {
    response
        .setHeader('Cache-Control', _cacheNoStore)
        .status(503)
        .json(_error('Global stats are unavailable'));
    return;
  }

  final body = JSObject()
    ..['global'] = globalSnap.val()
    ..['counts'] = countsSnap.val() ?? JSObject();
  response.setHeader('Cache-Control', _cacheOk).status(200).json(body);
}

Future<void> _handlePackage(
  Database database,
  express.Response response,
  String package,
  int? days,
) async {
  final (scores, vSnap, ps2Snap, nSnap, ndSnap) = await (
    _readScores(database, package, days),
    database.ref('data/$package/v'.toJS).once(EventType.value).toDart,
    database.ref('data/$package/ps2'.toJS).once(EventType.value).toDart,
    database.ref('data/$package/n'.toJS).once(EventType.value).toDart,
    database.ref('data/$package/nd'.toJS).once(EventType.value).toDart,
  ).wait;

  if (!vSnap.exists()) {
    response
        .setHeader('Cache-Control', _cacheNotFound)
        .status(404)
        .json(_error('Package not found'));
    return;
  }

  final badge = JSObject()
    ..['ps2'] = ps2Snap.val()
    ..['n'] = nSnap.val()
    ..['nd'] = ndSnap.val();
  final body = JSObject()
    ..['scores'] = scores ?? JSObject()
    ..['badge'] = badge;
  response.setHeader('Cache-Control', _cacheOk).status(200).json(body);
}

Future<void> _handleHistory(
  Database database,
  express.Response response,
  String package, {
  String? endBefore,
}) async {
  var diffsQuery = database.ref('diffs/$package'.toJS).orderByKey();
  if (endBefore != null) {
    diffsQuery = diffsQuery.endAt(endBefore.toJS);
  }

  final diffsFuture = diffsQuery.limitToLast(20).once(EventType.value).toDart;
  final firstScanFuture = endBefore == null
      ? database
            .ref('stats/$package'.toJS)
            .orderByKey()
            .limitToFirst(1)
            .once(EventType.value)
            .toDart
      : Future<DataSnapshot?>.value(null);

  final (diffsSnap, firstScanSnap) = await (diffsFuture, firstScanFuture).wait;

  final body = JSObject()..['diffs'] = diffsSnap.val() ?? JSObject();
  if (firstScanSnap != null && firstScanSnap.exists()) {
    final val = firstScanSnap.val();
    if (val != null && val.isA<JSObject>()) {
      final keys = objectKeys(val as JSObject).toDart;
      if (keys.isNotEmpty) {
        body['firstScan'] = keys.first;
      }
    }
  }

  response.setHeader('Cache-Control', _cacheOk).status(200).json(body);
}

Future<JSAny?> _readScores(Database database, String package, int? days) async {
  final start = _spanStart(days);
  final statsRef = database.ref('stats/$package'.toJS);
  final rangedSnap = await statsRef
      .orderByKey()
      .startAt(start.hoursSinceEpoch.toString().toJS)
      .endAt(_maxHourKey.toJS)
      .once(EventType.value)
      .toDart;

  final rangedVal = rangedSnap.val();
  if (rangedVal != null &&
      rangedVal.isA<JSObject>() &&
      objectKeys(rangedVal as JSObject).toDart.isNotEmpty) {
    return rangedVal;
  }

  final firstSnap = await statsRef
      .orderByKey()
      .limitToFirst(1)
      .once(EventType.value)
      .toDart;
  final firstVal = firstSnap.val();
  if (firstVal == null || !firstVal.isA<JSObject>()) return null;

  final firstKeys = objectKeys(firstVal as JSObject).toDart;
  if (firstKeys.isEmpty) return null;

  final firstKey = int.tryParse(firstKeys.first.toDart);
  if (firstKey == null || firstKey < 1000000000) return null;

  final secondsSnap = await statsRef
      .orderByKey()
      .startAt(start.secondsSinceEpoch.toString().toJS)
      .once(EventType.value)
      .toDart;
  return secondsSnap.val();
}

DateTime _spanStart(int? days) {
  if (days == null) return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  final now = DateTime.timestamp();
  return DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).subtract(Duration(days: days + 1));
}

JSObject _error(String message) => JSObject()..['error'] = message.toJS;
