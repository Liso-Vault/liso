// SPDX-License-Identifier: Apache-2.0
// Windows security helpers over dart:ffi (advapi32, kernel32, user32), with no package
// dependency: memory comes from LocalAlloc/LocalFree. Every native call is made lazily and only
// when `Platform.isWindows`, so the library loads (and its pure parts are tested) on macOS and
// Linux too.
//
// - [currentUserSid]: the SID of this process's user (`S-1-5-21-...`).
// - [restrictToCurrentUser]: the Windows equivalent of chmod 600 / 700: owner = this user and a
//   protected DACL that grants only this user full control (directories: inherited by children).
// - [windowsPathTrusted]: the equivalent of the "no group/other bits, owned by me" check.
// - [windowsMessageBox]: a native Yes/No dialog that gives up after a timeout.
import 'dart:ffi' as ffi;
import 'dart:io';

// ---------------------------------------------------------------- SDDL (pure Dart)

/// SIDs that may hold access to a private file besides its owner: LocalSystem and the local
/// Administrators group (both can take any file anyway, like root on POSIX), and OWNER RIGHTS.
const Set<String> _alwaysAllowed = {
  'SY',
  'S-1-5-18',
  'BA',
  'S-1-5-32-544',
  'OW',
  'S-1-3-4',
};

/// Splits an SDDL string into its sections (`O`, `G`, `D`, `S`) at top level.
Map<String, String> _sddlSections(String sddl) {
  final out = <String, String>{};
  String? tag;
  var start = 0;
  var depth = 0;
  for (var i = 0; i < sddl.length; i++) {
    final c = sddl[i];
    if (c == '(') depth++;
    if (c == ')') depth--;
    if (depth == 0 &&
        i + 1 < sddl.length &&
        sddl[i + 1] == ':' &&
        'OGDS'.contains(c)) {
      if (tag != null) out[tag] = sddl.substring(start, i);
      tag = c;
      start = i + 2;
      i++;
    }
  }
  if (tag != null) out[tag] = sddl.substring(start);
  return out;
}

/// The ACE strings (without the outer parentheses) of a `D:` or `S:` section value.
List<String>? _aces(String section) {
  final aces = <String>[];
  var depth = 0;
  var start = -1;
  for (var i = 0; i < section.length; i++) {
    final c = section[i];
    if (c == '(') {
      if (depth == 0) start = i + 1;
      depth++;
    } else if (c == ')') {
      depth--;
      if (depth < 0) return null;
      if (depth == 0) aces.add(section.substring(start, i));
    }
  }
  return depth == 0 ? aces : null;
}

/// Whether the security descriptor [sddl] (owner and DACL, as printed by
/// `ConvertSecurityDescriptorToStringSecurityDescriptorW`) keeps a file private to [userSid]:
/// the owner is [userSid], the DACL exists, and every allow entry that applies to the object
/// names [userSid], LocalSystem, Administrators or OWNER RIGHTS. Deny entries and inherit-only
/// entries are ignored. A missing (null) DACL means everyone has access: not private.
bool sddlPrivateTo(String sddl, String userSid) {
  final s = _sddlSections(sddl.trim());
  final owner = s['O'];
  final dacl = s['D'];
  if (owner == null || owner.toUpperCase() != userSid.toUpperCase()) {
    return false;
  }
  if (dacl == null || dacl.contains('NO_ACCESS_CONTROL')) return false;
  final aces = _aces(dacl);
  if (aces == null) return false;
  for (final ace in aces) {
    final f = ace.split(';');
    if (f.length < 6) return false;
    final type = f[0].toUpperCase();
    final flags = f[1].toUpperCase();
    final sid = f[5].toUpperCase();
    // A, OA, XA, ZA (allow, object allow, callback allow): check; D, OD, XD (deny): fine;
    // audit/alarm entries do not belong in a DACL.
    if (type == 'D' || type == 'OD' || type == 'XD') continue;
    if (type != 'A' && type != 'OA' && type != 'XA' && type != 'ZA') {
      return false;
    }
    if (flags.contains('IO')) {
      continue; // inherit-only: does not apply to this object
    }
    if (sid == userSid.toUpperCase() || _alwaysAllowed.contains(sid)) continue;
    return false;
  }
  return true;
}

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
typedef _SdToStringC = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Uint32,
  ffi.Uint32,
  ffi.Pointer<ffi.Pointer<ffi.Uint16>>,
  ffi.Pointer<ffi.Uint32>,
);
typedef _SdToStringD = int Function(
  ffi.Pointer<ffi.Void>,
  int,
  int,
  ffi.Pointer<ffi.Pointer<ffi.Uint16>>,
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
typedef _GetNamedSecurityInfoC = ffi.Uint32 Function(
  ffi.Pointer<ffi.Uint16>,
  ffi.Int32,
  ffi.Uint32,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
);
typedef _GetNamedSecurityInfoD = int Function(
  ffi.Pointer<ffi.Uint16>,
  int,
  int,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
);
typedef _MessageBoxTimeoutC = ffi.Int32 Function(
  ffi.IntPtr,
  ffi.Pointer<ffi.Uint16>,
  ffi.Pointer<ffi.Uint16>,
  ffi.Uint32,
  ffi.Uint16,
  ffi.Uint32,
);
typedef _MessageBoxTimeoutD = int Function(
  int,
  ffi.Pointer<ffi.Uint16>,
  ffi.Pointer<ffi.Uint16>,
  int,
  int,
  int,
);

const int _lptr = 0x0040; // LMEM_FIXED | LMEM_ZEROINIT
const int _ownerInfo = 0x00000001; // OWNER_SECURITY_INFORMATION
const int _daclInfo = 0x00000004; // DACL_SECURITY_INFORMATION
const int _protectedDacl = 0x80000000; // PROTECTED_DACL_SECURITY_INFORMATION
const int _sddlRevision1 = 1;
const int _seFileObject = 1;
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
  late final sdToString = advapi32.lookupFunction<_SdToStringC, _SdToStringD>(
    'ConvertSecurityDescriptorToStringSecurityDescriptorW',
  );
  late final setFileSecurity = advapi32
      .lookupFunction<_SetFileSecurityC, _SetFileSecurityD>('SetFileSecurityW');
  late final getNamedSecurityInfo = advapi32
      .lookupFunction<_GetNamedSecurityInfoC, _GetNamedSecurityInfoD>(
        'GetNamedSecurityInfoW',
      );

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

/// The owner and DACL of [path] as SDDL, or null.
String? fileSecuritySddl(String path) {
  final w = _api();
  if (w == null) return null;
  try {
    final name = w.wide(path);
    final sd = w.alloc<ffi.Pointer<ffi.Void>>(8);
    final str = w.alloc<ffi.Pointer<ffi.Uint16>>(8);
    try {
      final info = _ownerInfo | _daclInfo;
      final rc = w.getNamedSecurityInfo(
        name,
        _seFileObject,
        info,
        ffi.nullptr,
        ffi.nullptr,
        ffi.nullptr,
        ffi.nullptr,
        sd,
      );
      if (rc != 0) return null;
      try {
        if (w.sdToString(sd.value, _sddlRevision1, info, str, ffi.nullptr) ==
            0) {
          return null;
        }
        final s = _readWide(str.value);
        w.free(str.value);
        return s;
      } finally {
        w.free(sd.value);
      }
    } finally {
      w
        ..free(name)
        ..free(sd)
        ..free(str);
    }
  } on Object {
    return null;
  }
}

/// Whether [path] is owned by the current user and readable by no one else (see
/// [sddlPrivateTo]). False when it cannot be checked.
bool windowsPathTrusted(String path) {
  final sid = currentUserSid();
  final sddl = sid == null ? null : fileSecuritySddl(path);
  return sid != null && sddl != null && sddlPrivateTo(sddl, sid);
}

// ---------------------------------------------------------------- message box

/// `MessageBox` flags: Yes/No, warning icon, "No" is the default button, in front.
const int messageBoxYesNoDenyDefault =
    0x00000004 | 0x00000030 | 0x00000100 | 0x00010000 | 0x00040000;
const int messageBoxYes = 6;
const int messageBoxNo = 7;
const int messageBoxTimedOut = 32000;

/// Shows a modal message box that gives up after [timeoutMs] (`MessageBoxTimeoutW`, exported by
/// user32 since Windows XP). Blocks the calling thread: run it in a helper isolate. Returns the
/// button id ([messageBoxYes], [messageBoxNo]), [messageBoxTimedOut], or 0 when no box could be
/// shown (also off Windows).
int windowsMessageBox(
  String text,
  String caption,
  int timeoutMs, {
  int flags = messageBoxYesNoDenyDefault,
}) {
  if (!Platform.isWindows) return 0;
  try {
    final w = _Win();
    final user32 = ffi.DynamicLibrary.open('user32.dll');
    final box = user32.lookupFunction<_MessageBoxTimeoutC, _MessageBoxTimeoutD>(
      'MessageBoxTimeoutW',
    );
    final t = w.wide(text);
    final c = w.wide(caption);
    try {
      return box(0, t, c, flags, 0, timeoutMs);
    } finally {
      w
        ..free(t)
        ..free(c);
    }
  } on Object {
    return 0;
  }
}
