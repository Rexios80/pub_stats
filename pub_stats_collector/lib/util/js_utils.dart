import 'dart:js_interop';

@JS('JSON.parse')
external JSAny? jsonParse(JSString text);

@JS('Object.keys')
external JSArray<JSString> objectKeys(JSObject obj);
