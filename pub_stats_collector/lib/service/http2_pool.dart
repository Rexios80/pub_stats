import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:pub_stats_collector/service/node_interop.dart';
import 'package:pub_stats_collector/util/js_utils.dart';

class Http2JsonResponse(final int statusCode, final JSAny? json);

class Http2Pool {
  static const _nghttp2Cancel = 8;
  static const _retryBaseDelay = Duration(milliseconds: 150);
  static final _gzipEncoding = 'gzip'.toJS;

  final String _authority;
  final JSString _userAgent;
  final List<ClientHttp2Session?> _sessions;
  var _closed = false;

  Http2Pool(
    this._authority, {
    required String userAgent,
    required int sessionCount,
  }) : _userAgent = userAgent.toJS,
       _sessions = List<ClientHttp2Session?>.filled(sessionCount, null);

  ClientHttp2Session _getSession(int slot) {
    final existing = _sessions[slot];
    if (existing != null && !existing.closed && !existing.destroyed) {
      return existing;
    }

    final session = http2.connect(_authority);
    _sessions[slot] = session;

    session.on(
      'goaway',
      (() {
        _retireSession(slot, session);
        if (!session.closed && !session.destroyed) {
          session.close();
        }
      }).toJS,
    );
    session.on(
      'close',
      (() {
        _retireSession(slot, session);
      }).toJS,
    );
    session.on(
      'error',
      ((JSAny? _) {
        _retireSession(slot, session);
        if (!session.destroyed) {
          session.destroy();
        }
      }).toJS,
    );

    return session;
  }

  void _retireSession(int slot, ClientHttp2Session session) {
    if (_sessions[slot] == session) {
      _sessions[slot] = null;
    }
  }

  Future<Http2JsonResponse> _requestOnce(
    String path, {
    required int slot,
    required bool gzip,
    required Duration timeout,
  }) {
    final session = _getSession(slot);
    final headers = JSObject()
      ..[':path'] = path.toJS
      ..['user-agent'] = _userAgent;
    if (gzip) headers['accept-encoding'] = _gzipEncoding;

    final ClientHttp2Stream stream;
    try {
      stream = session.request(headers);
    } catch (_) {
      _retireSession(slot, session);
      rethrow;
    }

    final completer = Completer<Http2JsonResponse>();
    var statusCode = 0;
    var isGzip = false;
    var ended = false;
    NodeBuffer? firstChunk;
    List<NodeBuffer>? extraChunks;

    void complete(Http2JsonResponse response) {
      if (!completer.isCompleted) {
        completer.complete(response);
      }
    }

    void fail(Object error, [StackTrace? stackTrace]) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }

    void finishWithBuffer(NodeBuffer buffer) {
      try {
        complete(Http2JsonResponse(statusCode, jsonParse(buffer.toUtf8())));
      } catch (e, s) {
        fail(e, s);
      }
    }

    stream.setTimeout(
      timeout.inMilliseconds,
      (() {
        if (!completer.isCompleted) {
          fail(TimeoutException('HTTP/2 request timed out for $path', timeout));
          stream.close(_nghttp2Cancel);
        }
      }).toJS,
    );

    stream.on(
      'response',
      ((JSObject responseHeaders) {
        final statusVal = responseHeaders[':status'];
        if (statusVal != null && statusVal.isA<JSNumber>()) {
          statusCode = (statusVal as JSNumber).toDartInt;
        }
        final encodingVal = responseHeaders['content-encoding'];
        if (encodingVal != null && encodingVal.isA<JSString>()) {
          isGzip = (encodingVal as JSString).toDart == 'gzip';
        }
      }).toJS,
    );

    stream.on(
      'data',
      ((NodeBuffer chunk) {
        if (statusCode != 200) return;
        if (firstChunk == null) {
          firstChunk = chunk;
        } else {
          (extraChunks ??= [firstChunk!]).add(chunk);
        }
      }).toJS,
    );

    stream.on(
      'end',
      (() {
        ended = true;
        final initial = firstChunk;
        if (statusCode != 200 || initial == null) {
          complete(Http2JsonResponse(statusCode, null));
          return;
        }

        final combined = extraChunks == null
            ? initial
            : bufferConcat(extraChunks!.toJS);

        if (!isGzip) {
          finishWithBuffer(combined);
          return;
        }

        zlib.gunzip(
          combined,
          ((JSAny? err, JSAny? result) {
            if (err != null) {
              fail(StateError('Gunzip failed for $path: $err'));
              return;
            }
            finishWithBuffer(result! as NodeBuffer);
          }).toJS,
        );
      }).toJS,
    );

    stream.on(
      'error',
      ((JSAny? err) {
        if (session.closed || session.destroyed) {
          _retireSession(slot, session);
        }
        fail(StateError('HTTP/2 stream error for $path: $err'));
      }).toJS,
    );

    stream.on(
      'close',
      (() {
        if (!ended) {
          fail(StateError('HTTP/2 stream closed before ending for $path'));
        }
      }).toJS,
    );

    return completer.future;
  }

  Future<Http2JsonResponse> getJson(
    String path, {
    required int slot,
    bool gzip = false,
    Duration timeout = const Duration(seconds: 30),
    int maxRetries = 3,
  }) async {
    var currentSlot = slot % _sessions.length;
    for (var attempt = 0; ; attempt++) {
      if (_closed) {
        throw StateError('Http2Pool is closed');
      }
      try {
        final response = await _requestOnce(
          path,
          slot: currentSlot,
          gzip: gzip,
          timeout: timeout,
        );
        final status = response.statusCode;
        if (status == 200 || (status >= 400 && status < 500 && status != 429)) {
          return response;
        }
        if (attempt >= maxRetries) {
          return response;
        }
      } catch (_) {
        if (_closed || attempt >= maxRetries) rethrow;
      }
      currentSlot = (currentSlot + 1) % _sessions.length;
      await Future<void>.delayed(_retryBaseDelay * (1 << attempt));
    }
  }

  void close() {
    _closed = true;
    for (var i = 0; i < _sessions.length; i++) {
      final session = _sessions[i];
      _sessions[i] = null;
      if (session != null && !session.destroyed) {
        session.destroy();
      }
    }
  }
}
