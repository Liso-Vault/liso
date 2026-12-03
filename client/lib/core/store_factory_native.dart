// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_sdk/liso_sdk.dart';
import 'package:path_provider/path_provider.dart';

Future<LocalStore> openPlatformStore() async {
  final dir = await getApplicationSupportDirectory();
  return SqliteLocalStore('${dir.path}/liso2.db');
}
