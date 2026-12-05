// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Terminal and process access for commands, replaceable in tests.
abstract class CliIo {
  StringSink get out;
  StringSink get err;
  Map<String, String> get env;
  bool get stdinIsTerminal;
  bool get stdoutIsTerminal;

  /// Reads one line from stdin (without the newline); null at end of input. With [hidden] the
  /// terminal echo is turned off (password prompts).
  Future<String?> readLine({bool hidden = false});

  /// Reads stdin to the end.
  Future<List<int>> readAllStdin();

  /// Turns terminal echo back on after a hidden read that was abandoned (for example a pairing
  /// code prompt that expired while waiting).
  void restoreEcho() {}
}

/// The real process stdio. Reads stdin asynchronously so sockets keep running while waiting
/// for input (QR pairing).
class StdIo implements CliIo {
  StdIo();

  StreamIterator<String>? _lines;

  @override
  StringSink get out => stdout;

  @override
  StringSink get err => stderr;

  @override
  Map<String, String> get env => Platform.environment;

  @override
  bool get stdinIsTerminal => stdin.hasTerminal;

  @override
  bool get stdoutIsTerminal => stdout.hasTerminal;

  @override
  Future<String?> readLine({bool hidden = false}) async {
    final it = _lines ??= StreamIterator(
      stdin.transform(utf8.decoder).transform(const LineSplitter()),
    );
    final restore = hidden && stdin.hasTerminal;
    var echo = true;
    if (restore) {
      echo = stdin.echoMode;
      stdin.echoMode = false;
    }
    try {
      return await it.moveNext() ? it.current : null;
    } finally {
      if (restore) {
        stdin.echoMode = echo;
        stderr.writeln();
      }
    }
  }

  @override
  void restoreEcho() {
    if (stdin.hasTerminal && !stdin.echoMode) {
      stdin.echoMode = true;
      stderr.writeln();
    }
  }

  @override
  Future<List<int>> readAllStdin() async {
    final it = _lines;
    if (it != null) {
      final b = StringBuffer();
      while (await it.moveNext()) {
        b.writeln(it.current);
      }
      return utf8.encode(b.toString());
    }
    final b = BytesBuilder(copy: false);
    await for (final chunk in stdin) {
      b.add(chunk);
    }
    return b.takeBytes();
  }
}

/// In-memory IO for tests.
class BufferIo implements CliIo {
  BufferIo({
    List<String>? input,
    Map<String, String>? env,
    this.stdinIsTerminal = false,
    this.stdoutIsTerminal = false,
    this.stdinBytes,
  }) : _input = [...?input],
       env = {...?env};

  final List<String> _input;
  final List<int>? stdinBytes;
  @override
  final Map<String, String> env;
  @override
  final StringBuffer out = StringBuffer();
  @override
  final StringBuffer err = StringBuffer();
  @override
  final bool stdinIsTerminal;
  @override
  final bool stdoutIsTerminal;

  /// Prompts that were answered with hidden input.
  int hiddenReads = 0;

  void addInput(String line) => _input.add(line);

  @override
  void restoreEcho() {}

  @override
  Future<String?> readLine({bool hidden = false}) async {
    if (hidden) hiddenReads++;
    return _input.isEmpty ? null : _input.removeAt(0);
  }

  @override
  Future<List<int>> readAllStdin() async =>
      stdinBytes ?? utf8.encode(_input.isEmpty ? '' : '${_input.join('\n')}\n');
}
