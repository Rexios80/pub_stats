import 'dart:math' as math;

Future<void> runWorkers(
  int count, {
  required int concurrency,
  required Future<void> Function(int index, int worker) task,
}) async {
  if (count <= 0) return;
  final workerCount = math.min(concurrency, count);
  var next = 0;

  await Future.wait([
    for (var worker = 0; worker < workerCount; worker++)
      () async {
        while (next < count) {
          await task(next++, worker);
        }
      }(),
  ]);
}
