// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:collection';

/// A simple async mutex (FIFO). Not reentrant.
///
/// A waiter only ever awaits a future it created itself, never one left behind by an earlier
/// holder. Futures schedule their callbacks in the zone they were created in, so chaining onto
/// another caller's future would stall whenever that caller's zone stops running microtasks
/// (for example a test's fake-async zone while real async work is awaited).
class Mutex {
  bool _locked = false;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() body) async {
    if (_locked) {
      final turn = Completer<void>();
      _waiters.add(turn);
      // The releasing holder hands the lock straight to us (it stays locked).
      await turn.future;
    } else {
      _locked = true;
      // Keep [body] asynchronous, as it was when it ran behind a completed future.
      await Future<void>.value();
    }
    try {
      return await body();
    } finally {
      if (_waiters.isEmpty) {
        _locked = false;
      } else {
        _waiters.removeFirst().complete();
      }
    }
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
