// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import '../core/errors.dart';
import '../keystore/secure_key_store.dart';
import 'passkey_unlock.dart';

/// Why a PIN was refused before any unlock attempt (see [PinPolicy.check]).
enum PinProblem {
  /// Something other than the digits 0-9.
  notDigits,

  /// Fewer than [PinPolicy.minLength] digits.
  tooShort,

  /// More than [PinPolicy.maxLength] digits.
  tooLong,

  /// All one digit, or an ascending/descending run such as 123456 or 987654.
  tooSimple,
}

/// The client policy for PINs and quick unlock (SPEC §4.5 client guidance, PLAN §5.7).
abstract final class PinPolicy {
  static const int minLength = 6;

  /// Minimum on devices whose secure store is not hardware-bound (Windows, Linux, the CLI's
  /// file store): a longer PIN makes offline guessing of a copied slot costlier.
  static const int minLengthSoftwareStore = 8;
  static const int maxLength = 12;

  /// Wrong PINs in a row before the PIN slot is deleted.
  static const int maxAttempts = 5;

  /// PIN, passkey and device-passcode unlock need the master password again after this long
  /// without a master-password (or recovery-phrase) unlock on this device. The default; the
  /// user can pick another value from [freshnessChoices] per device.
  static const Duration freshness = Duration(days: 14);

  /// The intervals a user can choose for [freshness] (Security settings).
  static const List<Duration> freshnessChoices = [
    Duration(days: 7),
    Duration(days: 14),
    Duration(days: 30),
  ];

  /// Null when [pin] is acceptable for a new PIN. [min] is [minLength], or
  /// [minLengthSoftwareStore] where the PIN slot is not in hardware-bound storage.
  static PinProblem? check(String pin, {int min = minLength}) {
    if (!RegExp(r'^[0-9]*$').hasMatch(pin)) return PinProblem.notDigits;
    if (pin.length < min) return PinProblem.tooShort;
    if (pin.length > maxLength) return PinProblem.tooLong;
    final d = pin.codeUnits.map((c) => c - 0x30).toList();
    bool run(int step) {
      for (var i = 1; i < d.length; i++) {
        if (d[i] != (d[i - 1] + step) % 10) return false;
      }
      return true;
    }

    // step 9 is a descending run (mod 10)
    if (run(0) || run(1) || run(9)) return PinProblem.tooSimple;
    return null;
  }
}

/// A new PIN does not meet [PinPolicy].
class LisoInvalidPinException extends LisoSdkException {
  const LisoInvalidPinException(this.problem)
    : super('PIN does not meet the policy');

  final PinProblem problem;
}

/// A wrong PIN. [attemptsLeft] is 0 when the PIN slot was deleted: unlock with the master
/// password from now on.
class LisoPinException extends LisoAuthException {
  const LisoPinException({required this.attemptsLeft}) : super('wrong PIN');

  final int attemptsLeft;

  bool get slotDeleted => attemptsLeft <= 0;
}

/// Device-local quick-unlock state in the [SecureKeyStore] (never in the LocalStore, never
/// synced): the PIN slot (SPEC §4.5), its failure counter, the passkey slots (SPEC §4.6) and the
/// time of the last master-password unlock. Values are cached after [load] so the UI can read them synchronously.
class QuickUnlockStore {
  QuickUnlockStore(this._keys, this.accountId);

  final SecureKeyStore _keys;
  final String accountId;

  bool _pinPresent = false;
  int _failures = 0;
  int? _passwordAtMs;
  Duration _freshness = PinPolicy.freshness;

  String get _pinKey => 'liso.quick.pin.$accountId';
  String get _failKey => 'liso.quick.pin_fail.$accountId';
  String get _pwKey => 'liso.quick.pw_at.$accountId';
  String get _passkeysKey => 'liso.quick.passkeys.$accountId';
  String get _freshKey => 'liso.quick.fresh_days.$accountId';

  List<PasskeySlotEntry> _passkeys = const [];

  /// Passkey slots on this device, oldest first (cached by [load]).
  List<PasskeySlotEntry> get passkeys => _passkeys;

  bool get pinPresent => _pinPresent;
  int get failures => _failures;
  int? get passwordAtMs => _passwordAtMs;

  /// How long PIN, passkey and device-passcode unlock work without the master password on
  /// this device: one of [PinPolicy.freshnessChoices], [PinPolicy.freshness] by default.
  Duration get freshness => _freshness;

  Future<void> load() async {
    _pinPresent = await _keys.read(_pinKey) != null;
    _failures = _u32(await _keys.read(_failKey));
    final at = await _keys.read(_pwKey);
    _passwordAtMs = at == null || at.length != 8 ? null : _getU64(at);
    _freshness = _decodeFreshness(await _keys.read(_freshKey));
    _passkeys = List.unmodifiable(
      PasskeySlotEntry.decodeList(await _keys.read(_passkeysKey)),
    );
  }

  Future<List<PasskeySlotEntry>> readPasskeys() async =>
      _passkeys = List.unmodifiable(
        PasskeySlotEntry.decodeList(await _keys.read(_passkeysKey)),
      );

  Future<void> writePasskeys(List<PasskeySlotEntry> entries) async {
    if (entries.isEmpty) {
      await _keys.delete(_passkeysKey);
    } else {
      await _keys.write(_passkeysKey, PasskeySlotEntry.encodeList(entries));
    }
    _passkeys = List.unmodifiable(entries);
  }

  Future<void> deletePasskeys() async {
    await _keys.delete(_passkeysKey);
    _passkeys = const [];
  }

  /// True when the last master-password use is unknown, older than [PinPolicy.freshness], or
  /// in the future by more than a few minutes (the clock was moved back).
  bool needsPassword(int nowMs) {
    final at = _passwordAtMs;
    if (at == null) return true;
    if (at - nowMs > const Duration(minutes: 5).inMilliseconds) return true;
    return nowMs - at > _freshness.inMilliseconds;
  }

  /// Stores [value], which must be one of [PinPolicy.freshnessChoices].
  Future<void> setFreshness(Duration value) async {
    if (!PinPolicy.freshnessChoices.contains(value)) {
      throw ArgumentError.value(value, 'value', 'not a freshness choice');
    }
    if (value == PinPolicy.freshness) {
      await _keys.delete(_freshKey);
    } else {
      await _keys.write(
        _freshKey,
        (ByteData(4)..setUint32(0, value.inDays)).buffer.asUint8List(),
      );
    }
    _freshness = value;
  }

  /// Unknown or tampered values fall back to the default rather than a longer interval.
  static Duration _decodeFreshness(Uint8List? b) {
    final d = Duration(days: _u32(b));
    return PinPolicy.freshnessChoices.contains(d) ? d : PinPolicy.freshness;
  }

  Future<void> markPassword(int nowMs) async {
    await _keys.write(_pwKey, _u64Bytes(nowMs));
    _passwordAtMs = nowMs;
  }

  Future<Uint8List?> readPinSlot() async {
    final s = await _keys.read(_pinKey);
    _pinPresent = s != null;
    return s;
  }

  Future<void> writePinSlot(Uint8List slot) async {
    await _setFailures(0);
    await _keys.write(_pinKey, slot);
    _pinPresent = true;
  }

  /// Re-reads the counter and stores it plus one. Called before each attempt.
  Future<int> bumpFailures() async {
    final n = _u32(await _keys.read(_failKey)) + 1;
    await _setFailures(n);
    return n;
  }

  Future<int> readFailures() async =>
      _failures = _u32(await _keys.read(_failKey));

  Future<void> resetFailures() => _setFailures(0);

  Future<void> deletePin() async {
    await _keys.delete(_pinKey);
    await _keys.delete(_failKey);
    _pinPresent = false;
    _failures = 0;
  }

  /// Sign-out, account deletion, revocation: removes every quick-unlock key of the account.
  Future<void> wipe() async {
    await deletePin();
    await deletePasskeys();
    await _keys.delete(_pwKey);
    await _keys.delete(_freshKey);
    _passwordAtMs = null;
    _freshness = PinPolicy.freshness;
  }

  Future<void> _setFailures(int n) async {
    if (n == 0) {
      await _keys.delete(_failKey);
    } else {
      await _keys.write(
        _failKey,
        (ByteData(4)..setUint32(0, n)).buffer.asUint8List(),
      );
    }
    _failures = n;
  }

  // Two u32 halves: dart2js has no 64-bit ByteData accessors.
  static Uint8List _u64Bytes(int v) {
    final b = ByteData(8)
      ..setUint32(0, v ~/ 0x100000000)
      ..setUint32(4, v % 0x100000000);
    return b.buffer.asUint8List();
  }

  static int _getU64(Uint8List b) {
    final d = ByteData.sublistView(b);
    return d.getUint32(0) * 0x100000000 + d.getUint32(4);
  }

  static int _u32(Uint8List? b) =>
      b == null || b.length != 4 ? 0 : ByteData.sublistView(b).getUint32(0);
}
