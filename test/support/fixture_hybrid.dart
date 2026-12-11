// Runs on the VM next to a browser test (spawnHybridUri) and sends it the
// fixture file's text. Paths are relative to the package root (dart test's
// working directory).
import 'dart:io';

import 'package:stream_channel/stream_channel.dart';

Future<void> hybridMain(StreamChannel<Object?> channel) async {
  channel.sink.add(await File('fixtures/tax_cases.json').readAsString());
  await channel.sink.close();
}
