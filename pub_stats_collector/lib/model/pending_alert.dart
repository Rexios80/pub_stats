import 'package:pub_stats_core/pub_stats_core.dart';

class PendingAlert({
  required final String package,
  required final AlertConfig config,
  required final Map<PackageDataField, Diff> changes,
  required final Map<PackageDataField, String> warnings,
});
