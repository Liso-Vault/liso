// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';

Future<void> main(List<String> args) async {
  final code = await runLiso(args);
  await stdout.flush();
  await stderr.flush();
  exit(code);
}
