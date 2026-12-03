// Argon2id benchmark for liso_crypto (package:sodium, native libsodium).
// Run from dart/liso_crypto: dart run tool/bench_argon2.dart [runs]
import 'dart:io';

import 'package:liso_crypto/liso_crypto.dart';

Future<void> main(List<String> args) async {
  final runs = args.isEmpty ? 5 : int.parse(args.first);
  await ready();
  stdout.writeln(
    'liso_crypto Argon2id benchmark: Dart ${Platform.version.split(' ').first}, '
    '${Platform.operatingSystem} ${Platform.operatingSystemVersion}, ${Platform.numberOfProcessors} CPUs',
  );
  for (final (memKib, iterations) in [(65536, 3), (65536, 2)]) {
    final params = KdfParams(
      memKib: memKib,
      iterations: iterations,
      salt: randomBytes(16),
    );
    deriveArgon2idKey('warm-up', params);
    final times = <int>[];
    for (var i = 0; i < runs; i++) {
      final sw = Stopwatch()..start();
      deriveArgon2idKey('benchmark password', params);
      times.add(sw.elapsedMilliseconds);
    }
    times.sort();
    stdout.writeln(
      'm=${memKib ~/ 1024}MiB t=$iterations p=1: median ${times[times.length ~/ 2]} ms, '
      'min ${times.first} ms, max ${times.last} ms ($runs runs)',
    );
  }
}
