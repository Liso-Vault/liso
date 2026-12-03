// SPDX-License-Identifier: Apache-2.0
import 'package:args/command_runner.dart';

import 'context.dart';
import 'output.dart';

/// Base class: access to the invocation context and usage printed through [CliContext.io].
abstract class LisoCommand extends Command<int> {
  CliContext get ctx => (runner! as LisoRunnerBase).ctx;
  Printer get out => ctx.printer;

  List<String> get rest => argResults!.rest;
  String? opt(String name) => argResults![name] as String?;
  bool flag(String name) => argResults![name] as bool;
  List<String> multi(String name) => argResults![name] as List<String>;

  /// The single positional argument, or a usage error.
  String one(String what) {
    if (rest.length != 1) usageException('expected exactly one $what');
    return rest.single;
  }

  @override
  void printUsage() => ctx.io.out.writeln(usage);
}

/// A command group (only subcommands).
abstract class LisoGroup extends LisoCommand {
  @override
  void printUsage() {
    try {
      ctx.io.out.writeln(usage);
    } on Object {
      super.printUsage();
    }
  }
}

/// What commands need from the runner.
abstract class LisoRunnerBase extends CommandRunner<int> {
  LisoRunnerBase(super.executableName, super.description);
  CliContext get ctx;
}

/// Adds `--passwordenv` / `--passwordfile`.
void addPasswordOptions(Command<int> c, {String prefix = 'password', String what = 'master password'}) {
  c.argParser
    ..addOption('${prefix}env', help: 'Read the $what from this environment variable.', valueHelp: 'VAR')
    ..addOption('${prefix}file', help: 'Read the $what from the first line of this file.', valueHelp: 'PATH');
}
