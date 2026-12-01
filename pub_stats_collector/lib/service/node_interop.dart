import 'dart:js_interop';

import 'package:firebase_js_interop/node.dart';

final http2 = require('node:http2') as Http2Module;
final zlib = require('node:zlib') as ZlibModule;

@JS('Buffer.concat')
external NodeBuffer bufferConcat(JSArray<NodeBuffer> list);

extension type Http2Module._(JSObject _) implements JSObject {
  external ClientHttp2Session connect(String authority);
}

extension type ZlibModule._(JSObject _) implements JSObject {
  external void gunzip(NodeBuffer buffer, JSFunction callback);
}

extension type ClientHttp2Session._(JSObject _) implements JSObject {
  external bool get closed;
  external bool get destroyed;
  external ClientHttp2Stream request(JSObject headers);
  external void on(String event, JSFunction listener);
  external void close([JSFunction callback]);
  external void destroy([JSAny? error, int code]);
}

extension type ClientHttp2Stream._(JSObject _) implements JSObject {
  external void on(String event, JSFunction listener);
  external void close([int code, JSFunction callback]);
  external void setTimeout(int msecs, [JSFunction callback]);
}

extension type NodeBuffer._(JSObject _) implements JSObject {
  @JS('toString')
  external JSString toUtf8();
}
