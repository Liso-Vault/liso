// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_sdk/liso_sdk.dart';

/// Platform passkey failures the UI explains instead of showing a raw plugin code.
enum PasskeyFailure {
  /// No passkey provider (Google Password Manager, Samsung Pass, ...) can save the passkey.
  noProvider,

  /// The OS refused the rp id: the site's Digital Asset Links do not list this build.
  domainNotAssociated,

  /// Creating failed for another platform reason.
  createFailed,
}

class PasskeyPlatformException extends LisoPasskeyException {
  const PasskeyPlatformException(this.failure, this.code)
    : super('passkey error: $code');

  final PasskeyFailure failure;

  /// The plugin's error code, shown for support.
  final String code;
}
