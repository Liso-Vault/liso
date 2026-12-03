import 'dart:convert';
import 'dart:typed_data';

import 'bytes.dart';
import 'secp256k1.dart';

/// EIP-191 `personal_sign` digest: keccak256("\x19Ethereum Signed Message:\n"
/// ‖ decimal byte length ‖ message).
Uint8List personalMessageHash(List<int> message) => keccak256([
      ...ascii.encode('\u0019Ethereum Signed Message:\n${message.length}'),
      ...message,
    ]);

/// eth_sig_util 0.0.9 `signPersonalMessage`, returning the `0x…` RPC string.
String legacyPersonalSign(Uint8List privateKey, List<int> message) =>
    signHash(personalMessageHash(message), privateKey).toRpcHex();

/// Lowercase `0x` address for a 32-byte private key.
String addressFromPrivateKey(Uint8List privateKey) =>
    addressFromPublicKey64(publicKeyUncompressed64(privateKey));

String addressFromPublicKey64(Uint8List publicKey64) =>
    '0x${bytesToHex(keccak256(publicKey64).sublist(12))}';

/// EIP-55 mixed-case checksum encoding (`0x` prefixed).
String toEip55(String address) {
  final lower = (address.startsWith('0x') || address.startsWith('0X')
          ? address.substring(2)
          : address)
      .toLowerCase();
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(lower)) {
    throw FormatException('Invalid address', address);
  }
  final hash = bytesToHex(keccak256(ascii.encode(lower)));
  final sb = StringBuffer('0x');
  for (var i = 0; i < 40; i++) {
    final c = lower[i];
    sb.write(int.parse(hash[i], radix: 16) >= 8 ? c.toUpperCase() : c);
  }
  return sb.toString();
}

/// Recovers the lowercase `0x` address that produced a personal_sign
/// [signature] over [message]. Returns null if recovery fails.
String? recoverPersonalSignAddress(String signature, List<int> message) {
  final EcdsaSignature sig;
  try {
    sig = EcdsaSignature.fromRpcHex(signature);
  } on FormatException {
    return null;
  }
  final recId = sig.v - 27;
  if (recId != 0 && recId != 1) return null;
  if (sig.r <= BigInt.zero || sig.r >= secp256k1.n) return null;
  if (sig.s <= BigInt.zero || sig.s >= secp256k1.n) return null;
  final pub = recoverPublicKey(recId, sig.r, sig.s, personalMessageHash(message));
  return pub == null ? null : addressFromPublicKey64(pub);
}
