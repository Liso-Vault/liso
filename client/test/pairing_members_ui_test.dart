// SPDX-License-Identifier: AGPL-3.0-only
// The new device's pairing code field and how shared-vault members are named.
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/onboarding/pair_screen.dart';
import 'package:liso/features/vault/vaults_screen.dart';
import 'package:liso_sdk/liso_sdk.dart';

void main() {
  group('pairing code field (new device)', () {
    test('shows once the approver joined, and after a wrong code', () {
      // The new device's session never reaches `waitingForCode` (the approver's status), so
      // keying on that alone hid the field and pairing could not finish.
      expect(pairingNeedsCode(PairingStatus.approverJoined), isTrue);
      expect(pairingNeedsCode(PairingStatus.codeRejected), isTrue);
      expect(pairingNeedsCode(PairingStatus.waitingForCode), isTrue);
    });

    test('hidden before the approver joins and once verified', () {
      for (final s in [
        PairingStatus.connecting,
        PairingStatus.waitingForApprover,
        PairingStatus.verified,
        PairingStatus.completed,
        PairingStatus.closed,
        PairingStatus.failed,
      ]) {
        expect(pairingNeedsCode(s), isFalse, reason: s.name);
      }
    });
  });

  group('shared vault member label', () {
    const accountId = '0190a5b0-0000-7000-8000-000000000001';
    const identity = PinnedIdentity(
      accountId: accountId,
      lisoId: 'abcdefghjkmnpqrstvwx',
      identityPubkey: 'AAAA',
      pqIdentityPubkey: 'CCCC',
      pqSharingPubkey: 'BBBB',
    );

    test('full formatted Liso ID when there is no nickname', () {
      final l = memberLabel(accountId: accountId, identity: identity);
      expect(l.title, 'ABCD-EFGH-JKMN-PQRS-TVWX');
      expect(l.lisoId, isNull);
    });

    test('nickname first, Liso ID as the subtitle', () {
      final l = memberLabel(
        accountId: accountId,
        nickname: 'Mom',
        identity: identity,
      );
      expect(l.title, 'Mom');
      expect(l.lisoId, 'ABCD-EFGH-JKMN-PQRS-TVWX');
    });

    test('short account id only while the identity is loading', () {
      final l = memberLabel(accountId: accountId);
      expect(l.title, '0190a5b0…');
    });
  });
}
