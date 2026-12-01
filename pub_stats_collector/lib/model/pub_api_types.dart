import 'dart:js_interop';

extension type JsCatalogPage._(JSObject _) implements JSObject {
  external JSArray<JsCatalogPackage> get packages;
}

extension type JsCatalogPackage._(JSObject _) implements JSObject {
  external String get name;
  external JsLatestPackage get latest;
}

extension type JsLatestPackage._(JSObject _) implements JSObject {
  external String get version;
  external JSObject get pubspec;
}

extension type JsPackageScore._(JSObject _) implements JSObject {
  external JSNumber? get grantedPoints;
  external JSNumber? get maxPoints;
  external int get likeCount;
  external JSNumber? get popularityScore;
  external JSNumber? get downloadCount30Days;
  external JSArray<JSString>? get tags;
}

class LatestPackage({
  required final String version,
  required final Set<String> dependencies,
});

class ParsedScore({
  required final int? grantedPoints,
  required final int? maxPoints,
  required final int likeCount,
  required final int? legacyPopularityScore,
  required final int? downloadCount,
  required final String? publisher,
  required final bool isFlutterFavorite,
  required final bool isDiscontinued,
  required final bool isUnlisted,
});
