import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

const firebaseApiKey = 'AIzaSyD5P5WcinsZrqMMKw4F-GQcjfqvSZbkuf4';
const firebaseAppId = '1:602612349235:web:bc801073a0f4599a252646';
const firebaseMessagingSenderId = '602612349235';
const firebaseProjectId = 'pub-stats-collector';
const firebaseDatabaseUrl = 'https://pub-stats-collector-default-rtdb.firebaseio.com';
const firebaseStorageBucket = 'pub-stats-collector.appspot.com';
const firebaseMeasurementId = 'G-SVB0V0S48E';
const recaptchaSiteKey = '6LeVDcodAAAAAFLXdyTIcFjcEGN-Gjl2nWrU08q5';

const _firebaseCdn = 'https://www.gstatic.com/firebasejs/11.10.0';

bool get isLocalhost {
  final host = web.window.location.hostname;
  return host == 'localhost' || host == '127.0.0.1';
}

@JS('firebase')
external Firebase get firebase;

extension type Firebase._(JSObject _) implements JSObject {
  external JSAny? initializeApp(JSAny? options);
  external FirebaseAuth auth();
  external FirebaseDatabase database();
  external FirebaseAppCheck appCheck();
  external FirebaseAnalytics analytics();
}

extension type FirebaseAuth._(JSObject _) implements JSObject {
  external FirebaseUser? get currentUser;
  external void useEmulator(String url);
  external JSPromise signInWithPopup(JSAny provider);
  external JSPromise signOut();
  external void onAuthStateChanged(JSFunction callback);
}

extension type FirebaseUser(JSObject _) implements JSObject {
  external String get uid;
  external String? get displayName;
  external String? get photoURL;
  external bool get isAnonymous;
}

@JS('firebase.auth.GoogleAuthProvider')
extension type GoogleAuthProvider._(JSObject _) implements JSObject {
  external GoogleAuthProvider();
}

extension type FirebaseDatabase._(JSObject _) implements JSObject {
  external void useEmulator(String host, int port);
  external DatabaseReference ref(String path);
}

extension type DatabaseReference._(JSObject _) implements JSObject {
  external DatabaseQuery orderByKey();
  external JSPromise once(String eventType);
  external JSPromise set(JSAny? value);
}

extension type DatabaseQuery._(JSObject _) implements JSObject {
  external DatabaseQuery startAt(String value);
  external DatabaseQuery endAt(String value);
  external DatabaseQuery limitToFirst(int limit);
  external DatabaseQuery limitToLast(int limit);
  external JSPromise once(String eventType);
}

extension type DataSnapshot._(JSObject _) implements JSObject {
  external bool exists();
  external JSAny? val();
}

extension type FirebaseAppCheck._(JSObject _) implements JSObject {
  external void activate(JSAny provider, bool isTokenAutoRefreshEnabled);
}

@JS('firebase.appCheck.ReCaptchaV3Provider')
extension type ReCaptchaV3Provider._(JSObject _) implements JSObject {
  external ReCaptchaV3Provider(String siteKey);
}

extension type FirebaseAnalytics._(JSObject _) implements JSObject {
  external void logEvent(String name, JSAny? params);
}

final _scriptTasks = <String, Future<void>>{};
Future<void>? _appTask;
Future<void>? _authTask;
var _authLoaded = false;
var _analyticsReady = false;
var _analyticsScheduled = false;
final _pendingSearches = <String>[];

bool get isFirebaseAuthLoaded => _authLoaded;

Future<void> _loadScript(String src) {
  return _scriptTasks[src] ??= () {
    final completer = Completer<void>();
    final script = web.document.createElement('script') as web.HTMLScriptElement
      ..src = src
      ..async = true;
    late final JSFunction onLoad;
    late final JSFunction onError;
    onLoad = (web.Event _) {
      script.removeEventListener('load', onLoad);
      script.removeEventListener('error', onError);
      if (!completer.isCompleted) completer.complete();
    }.toJS;
    onError = (web.Event _) {
      script.removeEventListener('load', onLoad);
      script.removeEventListener('error', onError);
      _scriptTasks.remove(src);
      if (!completer.isCompleted) completer.completeError(Exception('Failed to load $src'));
    }.toJS;
    script.addEventListener('load', onLoad);
    script.addEventListener('error', onError);
    (web.document.head ?? web.document.documentElement)?.append(script);
    return completer.future;
  }();
}

Future<void> _ensureApp() {
  return _appTask ??=
      () async {
        await _loadScript('$_firebaseCdn/firebase-app-compat.js');
        final options = {
          'apiKey': firebaseApiKey,
          'authDomain': web.window.location.hostname,
          'databaseURL': firebaseDatabaseUrl,
          'projectId': firebaseProjectId,
          'storageBucket': firebaseStorageBucket,
          'messagingSenderId': firebaseMessagingSenderId,
          'appId': firebaseAppId,
          'measurementId': firebaseMeasurementId,
        }.jsify();

        try {
          firebase.initializeApp(options);
        } catch (_) {}
      }().catchError((Object error, StackTrace stackTrace) {
        _appTask = null;
        Error.throwWithStackTrace(error, stackTrace);
      });
}

Future<FirebaseUser?> ensureFirebaseAuth() {
  if (_authTask case final task?) {
    return task.then((_) => firebase.auth().currentUser);
  }
  final task = () async {
    await _ensureApp();
    await Future.wait([
      _loadScript('$_firebaseCdn/firebase-auth-compat.js'),
      _loadScript('$_firebaseCdn/firebase-database-compat.js'),
      if (!isLocalhost) _loadScript('$_firebaseCdn/firebase-app-check-compat.js'),
    ]);

    final auth = firebase.auth();
    if (isLocalhost) {
      try {
        auth.useEmulator('http://127.0.0.1:9099');
        firebase.database().useEmulator('127.0.0.1', 9000);
      } catch (_) {}
    } else {
      try {
        firebase.appCheck().activate(ReCaptchaV3Provider(recaptchaSiteKey), true);
      } catch (_) {}
    }

    if (auth.currentUser == null) {
      final firstUser = Completer<JSAny?>();
      auth.onAuthStateChanged(
        (JSAny? user) {
          if (!firstUser.isCompleted) firstUser.complete(user);
        }.toJS,
      );
      await firstUser.future.timeout(const Duration(seconds: 10), onTimeout: () => null);
    }
    _authLoaded = true;
  }();
  _authTask = task.catchError((Object error, StackTrace stackTrace) {
    _authTask = null;
    Error.throwWithStackTrace(error, stackTrace);
  });
  return _authTask!.then((_) => firebase.auth().currentUser);
}

void scheduleAnalytics() {
  if (isLocalhost || _analyticsScheduled) return;
  _analyticsScheduled = true;
  Timer(const Duration(seconds: 3), () => unawaited(_initAnalytics()));
}

Future<void> _initAnalytics() async {
  try {
    await _ensureApp();
    await _loadScript('$_firebaseCdn/firebase-analytics-compat.js');
    // First call starts automatic page and session collection.
    firebase.analytics().logEvent('app_open', {}.jsify());
    _analyticsReady = true;
    for (final term in _pendingSearches) {
      firebase.analytics().logEvent('search', {'search_term': term}.jsify());
    }
    _pendingSearches.clear();
  } catch (_) {}
}

void logSearch(String term) {
  if (isLocalhost) return;
  if (_analyticsReady) {
    try {
      firebase.analytics().logEvent('search', {'search_term': term}.jsify());
    } catch (_) {}
    return;
  }
  if (_pendingSearches.length < 20) {
    _pendingSearches.add(term);
  }
}

Object? normalizeJson(Object? value) {
  return switch (value) {
    Map() => {for (final entry in value.entries) entry.key.toString(): normalizeJson(entry.value)},
    List() => [for (final item in value) normalizeJson(item)],
    _ => value,
  };
}

Future<Object?> readValue(JSPromise promise) async {
  final result = await promise.toDart;
  final snapshot = DataSnapshot._(result as JSObject);
  if (!snapshot.exists()) return null;
  return normalizeJson(snapshot.val()?.dartify());
}
