import 'http_client.dart';

const _pub = 'https://pub.dev/api';

class PubClient {
  Future<List<String>> packageNames() async {
    final json = await fetchJsonMap('$_pub/package-name-completion-data');
    return (json['packages'] as List).cast<String>();
  }

  Future<bool> packageExists(String name) async {
    final status = await fetchStatus('$_pub/packages/${Uri.encodeComponent(name)}');
    return status == 200;
  }
}
