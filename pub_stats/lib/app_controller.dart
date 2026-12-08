import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:pub_stats_core/pub_stats_core.dart';
import 'package:web/web.dart' as web;

import 'database.dart';
import 'firebase.dart';
import 'http_client.dart';
import 'models.dart';
import 'pub_client.dart';

final _discordWebhook = RegExp(r'https:\/\/discord\.com\/api\/webhooks\/(.+)\/(.+)');

bool isDiscordWebhook(String value) => _discordWebhook.hasMatch(value.trim());

bool isTelegramChatId(String value) => int.tryParse(value.trim()) != null;

final _publisherId = RegExp(r'^([a-z0-9-]{1,63}\.)+[a-z0-9-]{1,63}$');
const _cacheKey = 'pubstats.cache.v2';
const _signedInKey = 'pubstats.signedIn';
const _cacheFresh = Duration(minutes: 5);
const _maxCachedPackages = 10;

bool isPublisherId(String value) {
  final name = value.trim().toLowerCase();
  return name.length <= 64 && _publisherId.hasMatch(name);
}

class _CachedPackage {
  const _CachedPackage({required this.stats, required this.coverage, required this.fetchedAt});

  final PackageStats stats;
  final TimeSpan coverage;
  final DateTime fetchedAt;
}

class AppController {
  AppController({StatsDatabase? database, PubClient? pub})
    : _database = database ?? StatsDatabase(),
      _pub = pub ?? PubClient();

  final StatsDatabase _database;
  final PubClient _pub;
  final _listeners = <void Function()>[];
  final _random = Random();
  final _namesByPrefix = <String, List<String>>{};
  final _cachedPackages = <String, _CachedPackage>{};

  var revision = 0;
  var loading = false;
  var namesReady = false;
  var homeFailed = false;
  var countsLoaded = false;
  ThemePreference theme = ThemePreference.system;
  TimeSpan timeSpan = TimeSpan.month;
  GlobalStats? globalStats;
  List<PackageCount> packageCounts = [];
  List<PackageStats> loadedStats = [];
  List<String> settledPackages = [];
  Account? account;
  List<AlertConfig> alerts = [];
  var alertsLoaded = false;
  var alertsFailed = false;
  SnackMessage? snackbar;
  var popularityInfo = false;
  var licensesOpen = false;
  List<String>? packageDialog;
  String? packageDialogTitle;

  var _request = 0;
  var _homeRequest = 0;
  var _alertsRequest = 0;
  var _loadingAlerts = false;
  var _authListenerAttached = false;
  Future<void>? _authInitTask;
  Timer? _snackTimer;
  StreamSubscription<web.Event>? _themeMedia;
  Future<void>? _namesTask;
  DateTime? _homeFetchedAt;
  TimeSpan? _countsCoverage;
  TimeSpan? _inflightHomeSpan;
  List<String> _inflightPackages = [];
  TimeSpan? _inflightPackagesSpan;

  bool get authLoaded => isFirebaseAuthLoaded;

  void addListener(void Function() listener) => _listeners.add(listener);

  void removeListener(void Function() listener) => _listeners.remove(listener);

  void notify() {
    revision++;
    for (final listener in List.of(_listeners)) {
      listener();
    }
  }

  void start() {
    _restoreTheme();
    _restoreCache();
    scheduleAnalytics();
    try {
      if (web.window.localStorage.getItem(_signedInKey) == '1') {
        unawaited(ensureAuth());
      }
    } catch (_) {}
  }

  void dispose() {
    _snackTimer?.cancel();
    unawaited(_themeMedia?.cancel());
  }

  bool settled(List<String> packages) => _samePackages(settledPackages, packages);

  bool _samePackages(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  bool _isFresh(DateTime? fetchedAt) => fetchedAt != null && DateTime.now().difference(fetchedAt) < _cacheFresh;

  Iterable<String> complete(String pattern) {
    final query = pattern.trim();
    if (query.isEmpty) return const [];
    final source = _namesByPrefix[query[0].toLowerCase()];
    if (source == null) return const [];
    final lower = query.toLowerCase();
    return source.where((name) => name.startsWith(lower)).take(5);
  }

  void ensureNames() {
    _namesTask ??= _loadNames();
  }

  List<PackageStats>? statsFor(List<String> packages) {
    if (settled(packages)) return loadedStats;
    return _cachedStats(packages);
  }

  List<PackageStats>? _cachedStats(List<String> packages) {
    if (packages.isEmpty) return null;
    final stats = <PackageStats>[];
    for (final package in packages) {
      final cached = _cachedPackages[package];
      if (cached == null || !_covers(cached.coverage, timeSpan)) return null;
      stats.add(cached.stats);
    }
    return stats;
  }

  Future<void> ensureHome({bool force = false}) async {
    final span = timeSpan;
    final hasValidCache = globalStats != null && _covers(_countsCoverage, span) && countsLoaded;
    if (!force && hasValidCache && _isFresh(_homeFetchedAt)) return;
    if (_inflightHomeSpan == span) return;

    final request = ++_homeRequest;
    _inflightHomeSpan = span;
    if (!_covers(_countsCoverage, span) && countsLoaded) {
      countsLoaded = false;
      notify();
    }

    try {
      final data = await _database.home(span);
      if (request != _homeRequest) return;
      globalStats = data.global;
      packageCounts = data.counts;
      _countsCoverage = span;
      _homeFetchedAt = DateTime.now();
      countsLoaded = true;
      homeFailed = false;
      _persistCache();
      notify();
    } catch (_) {
      if (request != _homeRequest) return;
      if (globalStats == null) {
        homeFailed = true;
        notify();
      } else if (!countsLoaded) {
        countsLoaded = true;
        snack('Unable to load package counts');
        notify();
      }
    } finally {
      if (request == _homeRequest) _inflightHomeSpan = null;
    }
  }

  Future<void> loadPackages(List<String> packages, {bool refresh = false}) async {
    if (!refresh && settled(packages)) return;
    if (packages.length > chartColors.length) {
      snack('Cannot add more packages to compare');
      return;
    }
    if (packages.isEmpty) {
      _finishEarly();
      loadedStats = [];
      settledPackages = [];
      notify();
      return;
    }

    final cached = !refresh ? _cachedStats(packages) : null;
    if (cached != null) {
      _finishEarly();
      for (final package in packages) {
        final entry = _cachedPackages.remove(package);
        if (entry != null) _cachedPackages[package] = entry;
      }
      loadedStats = cached;
      settledPackages = List.of(packages);
      for (final stats in cached) {
        logSearch(stats.package);
      }
      if (packages.length == 1) {
        _database.prefetchHistory(packages.single);
      }
      notify();

      final anyStale = packages.any((package) => !_isFresh(_cachedPackages[package]?.fetchedAt));
      if (anyStale) {
        unawaited(_refreshPackagesInBackground(packages, timeSpan));
      }
      return;
    }

    final span = timeSpan;
    if (!refresh && _inflightPackagesSpan == span && _samePackages(_inflightPackages, packages)) return;

    final request = ++_request;
    loading = true;
    _inflightPackages = List.of(packages);
    _inflightPackagesSpan = span;
    if (packages.length == 1 && !refresh) {
      _database.prefetchHistory(packages.single);
    }
    notify();
    try {
      final fetched = await Future.wait([
        for (final package in packages) _fetch(package, allowEmpty: refresh, span: span),
      ]);
      if (request != _request) return;
      final results = <PackageStats>[];
      for (final stats in fetched) {
        if (stats == null) continue;
        results.add(stats);
        if (!refresh) logSearch(stats.package);
      }
      if (results.isNotEmpty) {
        _upsertCachedPackages(results, span);
        _persistCache();
        loadedStats = results;
        settledPackages = List.of(packages);
      } else if (!refresh) {
        loadedStats = [];
        settledPackages = List.of(packages);
      }
    } finally {
      if (request == _request) {
        _inflightPackages = [];
        _inflightPackagesSpan = null;
        loading = false;
        notify();
      }
    }
  }

  Future<void> _refreshPackagesInBackground(List<String> packages, TimeSpan span) async {
    final request = _request;
    try {
      final results = await Future.wait([
        for (final package in packages) _database.package(package, span),
      ]);
      if (request != _request || span != timeSpan) return;
      _upsertCachedPackages(results, span);
      _persistCache();
      if (_samePackages(settledPackages, packages)) {
        loadedStats = results;
        notify();
      }
    } catch (_) {}
  }

  void _upsertCachedPackages(List<PackageStats> results, TimeSpan span) {
    final now = DateTime.now();
    for (final stats in results) {
      _cachedPackages.remove(stats.package);
      _cachedPackages[stats.package] = _CachedPackage(stats: stats, coverage: span, fetchedAt: now);
    }
    while (_cachedPackages.length > _maxCachedPackages) {
      _cachedPackages.remove(_cachedPackages.keys.first);
    }
  }

  void _finishEarly() {
    ++_request;
    _inflightPackages = [];
    _inflightPackagesSpan = null;
    loading = false;
  }

  Future<void> setTimeSpan(TimeSpan span) async {
    if (span == timeSpan) return;
    timeSpan = span;
    final packages = _packageNames();
    if (packages.isEmpty) {
      final needCounts = !_covers(_countsCoverage, span);
      if (!needCounts) {
        notify();
        return;
      }
      countsLoaded = false;
      notify();
      await ensureHome(force: true);
      return;
    }

    final cached = _cachedStats(packages);
    if (cached != null) {
      loadedStats = cached;
      settledPackages = List.of(packages);
      notify();
      return;
    }

    notify();
    await loadPackages(packages, refresh: true);
  }

  Future<String?> randomPackage() async {
    ensureNames();
    await _namesTask;
    final names = _namesByPrefix.values.expand((names) => names).toList();
    if (names.isEmpty) {
      snack(namesReady ? 'No packages are available' : 'Package list is still loading');
      return null;
    }
    return names[_random.nextInt(names.length)];
  }

  Future<HistoryPage> history(String package, {String? endBefore}) {
    return _database.history(package, endBefore: endBefore);
  }

  List<String> _packageNames() {
    if (loadedStats.isNotEmpty) return [for (final stats in loadedStats) stats.package];
    if (settledPackages.isNotEmpty) return List.of(settledPackages);
    return List.of(_inflightPackages);
  }

  bool _covers(TimeSpan? loaded, TimeSpan requested) {
    final loadedDays = loaded?.days;
    if (loaded == null) return false;
    if (loadedDays == null) return true;
    final requestedDays = requested.days;
    return requestedDays != null && loadedDays >= requestedDays;
  }

  Future<PackageStats?> _fetch(String package, {required bool allowEmpty, required TimeSpan span}) async {
    try {
      final stats = await _database.package(package, span);
      if (stats.stats.isEmpty && !allowEmpty) {
        snack('No stats for $package in the selected time span');
        return null;
      }
      return stats;
    } on HttpStatusException catch (error) {
      if (error.status == 404) {
        if (!allowEmpty) snack('No stats for $package');
        return null;
      }
      snack(
        'Unable to get stats for $package',
        actionLabel: 'COPY ERROR',
        action: () {
          unawaited(copy('Unable to get stats for $package\n$error'));
        },
      );
      return null;
    } catch (error, stackTrace) {
      snack(
        'Unable to get stats for $package',
        actionLabel: 'COPY ERROR',
        action: () {
          unawaited(copy('Unable to get stats for $package\n$error\n$stackTrace'));
        },
      );
      return null;
    }
  }

  Future<void> _loadNames() async {
    try {
      final names = await _pub.packageNames();
      _namesByPrefix.clear();
      for (final name in names) {
        if (name.isEmpty) continue;
        (_namesByPrefix[name[0]] ??= []).add(name);
      }
      namesReady = true;
    } catch (_) {
      namesReady = true;
    }
    notify();
  }

  void _restoreCache() {
    try {
      final raw = web.window.localStorage.getItem(_cacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final json = asStringMap(decoded);

      final homeAtRaw = json['homeAt'];
      if (homeAtRaw is String) _homeFetchedAt = DateTime.tryParse(homeAtRaw);

      final global = json['global'];
      if (global is Map) globalStats = GlobalStats.fromJson(asStringMap(global));

      final counts = json['counts'];
      if (counts is Map) {
        final body = asStringMap(counts);
        final span = TimeSpan.values.asNameMap()[body['span']];
        final points = body['points'];
        if (span != null && points is List) {
          packageCounts = [
            for (final point in points)
              if (point is Map)
                PackageCount(
                  timestamp: DateTime.fromMillisecondsSinceEpoch((asStringMap(point)['t'] as num).toInt()),
                  count: (asStringMap(point)['c'] as num).toInt(),
                ),
          ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
          _countsCoverage = span;
          countsLoaded = _covers(span, timeSpan);
        }
      }

      final packages = json['packages'];
      if (packages is Map) {
        for (final entry in packages.entries) {
          if (entry.value is! Map) continue;
          final item = asStringMap(entry.value);
          final span = TimeSpan.values.asNameMap()[item['span']];
          final fetchedAtRaw = item['fetchedAt'];
          final fetchedAt = fetchedAtRaw is String ? DateTime.tryParse(fetchedAtRaw) : null;
          final data = item['data'];
          final points = item['points'];
          if (span == null || fetchedAt == null || data is! Map || points is! List) continue;
          final name = entry.key.toString();
          _cachedPackages[name] = _CachedPackage(
            coverage: span,
            fetchedAt: fetchedAt,
            stats: PackageStats(
              package: name,
              data: PackageBadgeData.fromJson(asStringMap(data)),
              stats: [
                for (final point in points)
                  if (point is Map) ScoreSnapshot.fromJson(asStringMap(point)),
              ]..sort((a, b) => a.timestamp.compareTo(b.timestamp)),
            ),
          );
        }
        while (_cachedPackages.length > _maxCachedPackages) {
          _cachedPackages.remove(_cachedPackages.keys.first);
        }
      }
    } catch (_) {}
  }

  void _persistCache() {
    try {
      final payload = <String, Object?>{
        if (_homeFetchedAt case final homeAt?) 'homeAt': homeAt.toIso8601String(),
        if (globalStats case final stats?) 'global': stats.toJson(),
        if (_countsCoverage case final span?)
          'counts': {
            'span': span.name,
            'points': [
              for (final count in packageCounts) {'t': count.timestamp.millisecondsSinceEpoch, 'c': count.count},
            ],
          },
        if (_cachedPackages.isNotEmpty)
          'packages': {
            for (final entry in _cachedPackages.entries)
              entry.key: {
                'span': entry.value.coverage.name,
                'fetchedAt': entry.value.fetchedAt.toIso8601String(),
                'data': entry.value.stats.data.toJson(),
                'points': [for (final point in entry.value.stats.stats) point.toJson()],
              },
          },
      };
      web.window.localStorage.setItem(_cacheKey, jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> ensureAuth() {
    return _authInitTask ??=
        () async {
          final user = await ensureFirebaseAuth();
          if (!_authListenerAttached) {
            _authListenerAttached = true;
            firebase.auth().onAuthStateChanged(
              (JSAny? nextUser) {
                unawaited(_onAuth(nextUser));
              }.toJS,
            );
          }
          await _onAuth(user);
        }().catchError((Object error, StackTrace stackTrace) {
          _authInitTask = null;
          Error.throwWithStackTrace(error, stackTrace);
        });
  }

  void _setSignedInFlag(bool value) {
    try {
      if (value) {
        web.window.localStorage.setItem(_signedInKey, '1');
      } else {
        web.window.localStorage.removeItem(_signedInKey);
      }
    } catch (_) {}
  }

  Future<void> _onAuth(JSAny? user) async {
    if (user == null) {
      _setSignedInFlag(false);
      _resetAccount();
      return;
    }
    final current = FirebaseUser(user as JSObject);
    if (current.isAnonymous) {
      _setSignedInFlag(false);
      _resetAccount();
      return;
    }
    _setSignedInFlag(true);
    await _adopt(Account(uid: current.uid, name: current.displayName, photoUrl: current.photoURL));
  }

  void _resetAccount() {
    _alertsRequest++;
    _loadingAlerts = false;
    account = null;
    alerts = [];
    alertsLoaded = false;
    alertsFailed = false;
    notify();
  }

  Future<void> _adopt(Account next) async {
    _setSignedInFlag(true);
    final sameUser = account?.uid == next.uid;
    account = next;
    if (sameUser && (alertsLoaded || _loadingAlerts)) {
      notify();
      return;
    }
    final request = ++_alertsRequest;
    _loadingAlerts = true;
    alerts = [];
    alertsLoaded = false;
    notify();
    try {
      final loaded = await _database.alerts(next.uid);
      if (request != _alertsRequest) return;
      alerts = loaded;
      alertsLoaded = true;
      alertsFailed = false;
    } catch (error) {
      if (request != _alertsRequest) return;
      alertsLoaded = true;
      alertsFailed = true;
      snack('Unable to load alerts');
      return;
    } finally {
      if (request == _alertsRequest) _loadingAlerts = false;
    }
    notify();
  }

  void _commitAlerts(List<AlertConfig> next) {
    _alertsRequest++;
    _loadingAlerts = false;
    alerts = next;
    alertsLoaded = true;
    alertsFailed = false;
    notify();
  }

  Future<bool> signIn() async {
    try {
      await ensureAuth();
      if (account != null) return true;
      await firebase.auth().signInWithPopup(GoogleAuthProvider()).toDart;
      final user = firebase.auth().currentUser;
      if (user == null || user.isAnonymous) return false;
      await _adopt(Account(uid: user.uid, name: user.displayName, photoUrl: user.photoURL));
      return account != null;
    } catch (error) {
      final message = error.toString();
      if (message.contains('popup-closed') || message.contains('cancelled')) return false;
      snack('Sign-in failed');
      return false;
    }
  }

  Future<void> signOut() async {
    _setSignedInFlag(false);
    if (!authLoaded) {
      _resetAccount();
      return;
    }
    await firebase.auth().signOut().toDart;
  }

  Future<bool> addAlert({
    required String slug,
    required AlertConfigType type,
    required String extra,
    required Set<PackageDataField> ignore,
  }) async {
    final uid = account?.uid;
    if (uid == null || !alertsLoaded || alertsFailed) return false;
    final trimmed = slug.trim().toLowerCase();
    if (trimmed != '.system' && ignore.length >= PackageDataField.values.length) {
      snack('Choose at least one change');
      return false;
    }
    if (!await _validSlug(trimmed)) return false;

    final AlertConfig config;
    switch (type) {
      case AlertConfigType.telegram:
        final chatId = extra.trim();
        if (!isTelegramChatId(chatId)) {
          snack('Enter a numeric Telegram chat ID');
          return false;
        }
        config = TelegramAlertConfig(slug: trimmed, ignore: ignore, chatId: chatId);
      case AlertConfigType.discord:
        final match = _discordWebhook.firstMatch(extra.trim());
        if (match == null) {
          snack('Paste a discord.com/api/webhooks URL');
          return false;
        }
        config = DiscordAlertConfig(slug: trimmed, ignore: ignore, id: match.group(1)!, token: match.group(2)!);
    }

    if (alerts.contains(config)) {
      snack('That alert already exists');
      return false;
    }

    final next = [...alerts, config];
    try {
      await _database.writeAlerts(uid, next);
    } catch (error) {
      snack('Unable to save alert');
      return false;
    }
    _commitAlerts(next);
    return true;
  }

  Future<void> removeAlert(int index) async {
    final uid = account?.uid;
    if (uid == null || index < 0 || index >= alerts.length) return;
    final removed = alerts[index];
    final next = [...alerts]..removeAt(index);
    try {
      await _database.writeAlerts(uid, next);
    } catch (error) {
      snack('Unable to delete alert');
      return;
    }
    _commitAlerts(next);
    snack(
      'Alert removed',
      actionLabel: 'Undo',
      action: () {
        dismissSnack();
        unawaited(_restoreAlert(removed, index));
      },
    );
  }

  Future<void> _restoreAlert(AlertConfig config, int index) async {
    final uid = account?.uid;
    if (uid == null) return;
    final next = [...alerts];
    next.insert(index.clamp(0, next.length), config);
    try {
      await _database.writeAlerts(uid, next);
    } catch (error) {
      snack('Unable to restore alert');
      return;
    }
    _commitAlerts(next);
  }

  Future<bool> _validSlug(String slug) async {
    if (slug.isEmpty) {
      snack('Enter a package or publisher');
      return false;
    }
    if (slug == '.system') return true;
    final parts = slug.split(':');
    if (parts.length == 1) {
      final exists = await _pub.packageExists(parts[0]);
      if (!exists) snack('Package does not exist');
      return exists;
    }
    if (parts.length == 2 && parts[1].isNotEmpty) {
      // pub.dev's publisher lookup sends no CORS headers, so the browser cannot read it.
      if (isPublisherId(parts[1])) return true;
      snack('Enter a publisher, like dart.dev');
      return false;
    }
    snack('Enter a package or publisher');
    return false;
  }

  void snack(String text, {String? actionLabel, void Function()? action}) {
    snackbar = SnackMessage(text: text, actionLabel: actionLabel, action: action);
    notify();
    _snackTimer?.cancel();
    _snackTimer = Timer(const Duration(seconds: 4), () {
      snackbar = null;
      notify();
    });
  }

  void dismissSnack() {
    _snackTimer?.cancel();
    snackbar = null;
    notify();
  }

  Future<void> copy(String text) async {
    await web.window.navigator.clipboard.writeText(text).toDart;
  }

  void showPopularityInfo() {
    popularityInfo = true;
    notify();
  }

  void showLicenses() {
    licensesOpen = true;
    notify();
  }

  void showPackages(String title, List<String> packages) {
    packageDialogTitle = title;
    packageDialog = packages;
    notify();
  }

  void closeDialog() {
    popularityInfo = false;
    licensesOpen = false;
    packageDialog = null;
    packageDialogTitle = null;
    notify();
  }

  void cycleTheme() {
    theme = switch (theme) {
      ThemePreference.system => ThemePreference.dark,
      ThemePreference.dark => ThemePreference.light,
      ThemePreference.light => ThemePreference.system,
    };
    web.window.localStorage.setItem('themeMode', theme.name);
    _applyTheme();
    notify();
  }

  void _restoreTheme() {
    final stored = web.window.localStorage.getItem('themeMode');
    theme = ThemePreference.values.asNameMap()[stored] ?? ThemePreference.system;
    _applyTheme();
    final media = web.window.matchMedia('(prefers-color-scheme: dark)');
    _themeMedia = web.EventStreamProviders.changeEvent.forTarget(media).listen((_) => _applyTheme());
  }

  void _applyTheme() {
    final dark = switch (theme) {
      ThemePreference.dark => true,
      ThemePreference.light => false,
      ThemePreference.system => web.window.matchMedia('(prefers-color-scheme: dark)').matches,
    };
    web.document.documentElement?.setAttribute('data-theme', dark ? 'dark' : 'light');
  }
}
