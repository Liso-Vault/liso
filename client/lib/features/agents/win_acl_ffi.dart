// SPDX-License-Identifier: AGPL-3.0-only
// Windows ACL helpers over dart:ffi for the approval endpoint (same as `dart/cli/lib/src/windows.dart`;
// copied because the client must not depend on the CLI). No package dependency: memory comes
// from LocalAlloc/LocalFree, and nothing native is touched unless `Platform.isWindows`.
// Imported only where dart:ffi exists (see win_acl.dart).
import 'dart:ffi' as ffi;
import 'dart:io';

/// SDDL that makes an object private to [userSid] (protected DACL, one full-control entry).
String privateSddl(String userSid, {bool directory = false}) =>
    'O:${userSid}D:P(A;${directory ? 'OICI' : ''};FA;;;$userSid)';

// ---------------------------------------------------------------- FFI plumbing

typedef _LocalAllocC = ffi.Pointer<ffi.Void> Function(ffi.Uint32, ffi.IntPtr);
typedef _LocalAllocD = ffi.Pointer<ffi.Void> Function(int, int);
typedef _LocalFreeC = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
typedef _LocalFreeD = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
typedef _HandleC = ffi.IntPtr Function();
typedef _HandleD = int Function();
typedef _CloseHandleC = ffi.Int32 Function(ffi.IntPtr);
typedef _CloseHandleD = int Function(int);
typedef _OpenProcessTokenC = ffi.Int32 Function(
  ffi.IntPtr,
  ffi.Uint32,
  ffi.Pointer<ffi.IntPtr>,
);
typedef _OpenProcessTokenD = int Function(int, int, ffi.Pointer<ffi.IntPtr>);
typedef _GetTokenInformationC = ffi.Int32 Function(
  ffi.IntPtr,
  ffi.Int32,
  ffi.Pointer<ffi.Void>,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint32>,
);
typedef _GetTokenInformationD = int Function(
  int,
  int,
  ffi.Pointer<ffi.Void>,
  int,
  ffi.Pointer<ffi.Uint32>,
);
typedef _SidToStringC = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Pointer<ffi.Uint16>>,
);
typedef _SidToStringD = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Pointer<ffi.Uint16>>,
);
typedef _StringToSdC = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Uint32,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _StringToSdD = int Function(
  ffi.Pointer<ffi.Uint16>,
  int,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _SetFileSecurityC = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Uint32,
  ffi.Pointer<ffi.Void>,
);
typedef _SetFileSecurityD = int Function(
  ffi.Pointer<ffi.Uint16>,
  int,
  ffi.Pointer<ffi.Void>,
);

const int _lptr = 0x0040; // LMEM_FIXED | LMEM_ZEROINIT
const int _ownerInfo = 0x00000001; // OWNER_SECURITY_INFORMATION
const int _daclInfo = 0x00000004; // DACL_SECURITY_INFORMATION
const int _protectedDacl = 0x80000000; // PROTECTED_DACL_SECURITY_INFORMATION
const int _sddlRevision1 = 1;
const int _tokenQuery = 0x0008;
const int _tokenUser = 1;

class _Win {
  _Win()
    : kernel32 = ffi.DynamicLibrary.open('kernel32.dll'),
      advapi32 = ffi.DynamicLibrary.open('advapi32.dll');

  final ffi.DynamicLibrary kernel32;
  final ffi.DynamicLibrary advapi32;

  late final localAlloc = kernel32.lookupFunction<_LocalAllocC, _LocalAllocD>(
    'LocalAlloc',
  );
  late final localFree = kernel32.lookupFunction<_LocalFreeC, _LocalFreeD>(
    'LocalFree',
  );
  late final getCurrentProcess = kernel32.lookupFunction<_HandleC, _HandleD>(
    'GetCurrentProcess',
  );
  late final closeHandle = kernel32
      .lookupFunction<_CloseHandleC, _CloseHandleD>('CloseHandle');
  late final openProcessToken = advapi32
      .lookupFunction<_OpenProcessTokenC, _OpenProcessTokenD>(
        'OpenProcessToken',
      );
  late final getTokenInformation = advapi32
      .lookupFunction<_GetTokenInformationC, _GetTokenInformationD>(
        'GetTokenInformation',
      );
  late final sidToString = advapi32
      .lookupFunction<_SidToStringC, _SidToStringD>('ConvertSidToStringSidW');
  late final stringToSd = advapi32.lookupFunction<_StringToSdC, _StringToSdD>(
    'ConvertStringSecurityDescriptorToSecurityDescriptorW',
  );
  late final setFileSecurity = advapi32
      .lookupFunction<_SetFileSecurityC, _SetFileSecurityD>('SetFileSecurityW');

  ffi.Pointer<T> alloc<T extends ffi.NativeType>(int bytes) {
    final p = localAlloc(_lptr, bytes);
    if (p.address == 0) throw StateError('LocalAlloc failed');
    return p.cast<T>();
  }

  void free(ffi.Pointer<ffi.NativeType> p) {
    if (p.address != 0) localFree(p.cast());
  }

  /// A NUL-terminated UTF-16 copy of [s] (free with [free]).
  ffi.Pointer<ffi.Uint16> wide(String s) {
    final units = s.codeUnits;
    final p = alloc<ffi.Uint16>((units.length + 1) * 2);
    final view = p.asTypedList(units.length + 1);
    view.setAll(0, units);
    view[units.length] = 0;
    return p;
  }
}

/// Reads a NUL-terminated UTF-16 string.
String _readWide(ffi.Pointer<ffi.Uint16> p) {
  final units = <int>[];
  for (var i = 0; ; i++) {
    final u = (p + i).value;
    if (u == 0) break;
    units.add(u);
  }
  return String.fromCharCodes(units);
}

_Win? _win;
_Win? _api() {
  if (!Platform.isWindows) return null;
  try {
    return _win ??= _Win();
  } on Object {
    return null;
  }
}

String? _sid;

/// The string SID of the user this process runs as, or null when it cannot be read (or not on
/// Windows).
String? currentUserSid() {
  if (_sid != null) return _sid;
  final w = _api();
  if (w == null) return null;
  try {
    final token = w.alloc<ffi.IntPtr>(8);
    final info = w.alloc<ffi.Void>(512);
    final len = w.alloc<ffi.Uint32>(4);
    final str = w.alloc<ffi.Pointer<ffi.Uint16>>(8);
    try {
      if (w.openProcessToken(w.getCurrentProcess(), _tokenQuery, token) == 0) {
        return null;
      }
      try {
        if (w.getTokenInformation(token.value, _tokenUser, info, 512, len) ==
            0) {
          return null;
        }
      } finally {
        w.closeHandle(token.value);
      }
      // TOKEN_USER { SID_AND_ATTRIBUTES User { PSID Sid; DWORD Attributes; } }
      final sid = info.cast<ffi.Pointer<ffi.Void>>().value;
      if (w.sidToString(sid, str) == 0) return null;
      final s = _readWide(str.value);
      w.free(str.value);
      return _sid = s.startsWith('S-1-') ? s : null;
    } finally {
      w
        ..free(token)
        ..free(info)
        ..free(len)
        ..free(str);
    }
  } on Object {
    return null;
  }
}

/// Makes [path] private to the current user (owner and a protected DACL with one entry). Returns
/// false when that failed or this is not Windows.
bool restrictToCurrentUser(String path, {bool directory = false}) {
  final w = _api();
  final sid = currentUserSid();
  if (w == null || sid == null) return false;
  try {
    final sddl = w.wide(privateSddl(sid, directory: directory));
    final name = w.wide(path);
    final sd = w.alloc<ffi.Pointer<ffi.Void>>(8);
    try {
      if (w.stringToSd(sddl, _sddlRevision1, sd, ffi.nullptr) == 0) {
        return false;
      }
      try {
        // owner + DACL; when setting the owner is refused, the DACL alone
        if (w.setFileSecurity(
              name,
              _ownerInfo | _daclInfo | _protectedDacl,
              sd.value,
            ) !=
            0) {
          return true;
        }
        return w.setFileSecurity(name, _daclInfo | _protectedDacl, sd.value) !=
            0;
      } finally {
        w.free(sd.value);
      }
    } finally {
      w
        ..free(sddl)
        ..free(name)
        ..free(sd);
    }
  } on Object {
    return false;
  }
}
