import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

class HttpStatusException implements Exception {
  const HttpStatusException(this.status, this.url);

  final int status;
  final String url;

  @override
  String toString() => 'HTTP $status for $url';
}

Future<String> fetchText(String url) async {
  final preMap = web.window.getProperty<JSAny?>('__psPre'.toJS);
  if (preMap != null && preMap.isA<JSObject>()) {
    final map = preMap as JSObject;
    final prefetched = map.getProperty<JSAny?>(url.toJS);
    if (prefetched != null && prefetched.isA<JSPromise>()) {
      map.delete(url.toJS);
      final result = await (prefetched as JSPromise<JSObject>).toDart;
      final ok = result.getProperty<JSBoolean>('ok'.toJS).toDart;
      if (!ok) {
        final status = result.getProperty<JSNumber>('status'.toJS).toDartInt;
        throw HttpStatusException(status, url);
      }
      return result.getProperty<JSString>('text'.toJS).toDart;
    }
  }

  final response = await web.window.fetch(url.toJS).toDart;
  if (!response.ok) {
    throw HttpStatusException(response.status, url);
  }
  final text = await response.text().toDart;
  return text.toDart;
}

Future<Map<String, dynamic>> fetchJsonMap(String url) async {
  final text = await fetchText(url);
  final decoded = jsonDecode(text);
  if (decoded is! Map) {
    throw FormatException('Expected JSON object from $url');
  }
  return decoded.cast<String, dynamic>();
}

Future<int> fetchStatus(String url) async {
  final response = await web.window.fetch(url.toJS).toDart;
  return response.status;
}
