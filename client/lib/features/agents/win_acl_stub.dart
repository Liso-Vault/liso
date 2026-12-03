// SPDX-License-Identifier: AGPL-3.0-only
// No dart:ffi (web): nothing to restrict.

String? currentUserSid() => null;

bool restrictToCurrentUser(String path, {bool directory = false}) => false;
