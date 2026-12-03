// SPDX-License-Identifier: Apache-2.0
import 'dart:async';

/// A simple async mutex (FIFO). Not reentrant.
class Mutex {
  Future<void> _last = Future.value();

  Future<T> run<T>(Future<T> Function() body) {
    final prev = _last;
    final done = Completer<void>();
    _last = done.future;
    return prev.then((_) => body()).whenComplete(done.complete);
  }
}

/// Runs [body] after [delay]; calling [trigger] again before it fires restarts the delay.
class Debouncer {
  Debouncer(this.delay, this.body);

  final Duration delay;
  final void Function() body;
  Timer? _t;

  void trigger() {
    _t?.cancel();
    _t = Timer(delay, body);
  }

  void cancel() => _t?.cancel();
}
