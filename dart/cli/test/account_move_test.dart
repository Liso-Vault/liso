// SPDX-License-Identifier: Apache-2.0
import 'package:liso_cli/liso_cli.dart';
import 'package:liso_cli/src/output.dart' show mapError;
import 'package:liso_contracts/liso_contracts.dart' show ErrorCode;
import 'package:liso_sdk/liso_sdk.dart' show LisoApiException;
import 'package:test/test.dart';

import 'support.dart';

/// `liso account move|follow|remove-old-copy|move-status` without a server (the full flow
/// between two servers is in integration/cli_move_test.dart).
void main() {
  late CliHome home;
  late String phrase;
  setUp(() async {
    home = await CliHome.create();
    phrase = (await home.init(password: 'pw'))['recovery_phrase']! as String;
  });
  tearDown(() => home.dispose());

  test('help lists the account commands', () async {
    final r = await home.run(['account', '--help']);
    expect(r.code, 0, reason: '$r');
    for (final c in ['move', 'follow', 'remove-old-copy', 'move-status']) {
      expect(r.out, contains(c));
    }
  });

  test('move-status shows no move on a fresh account', () async {
    final r = await home.run(['--json', 'account', 'move-status']);
    expect(r.code, 0, reason: '$r');
    expect(r.map['move'], isNull);
    expect(r.map['notice'], isNull);
    expect(r.map['local_only'], true);
    expect(r.map['unlocked'], true);
    final locked = await home.run(['--json', 'account', 'move-status'], withSession: false);
    expect(locked.code, 0, reason: '$locked');
    expect(locked.map['unlocked'], false);
  });

  test('follow and remove-old-copy have nothing to do', () async {
    expect((await home.run(['account', 'follow', '--yes'])).code, ExitCodes.notFound);
    expect((await home.run(['account', 'remove-old-copy', '--yes'])).code, ExitCodes.notFound);
  });

  test('move --cancel without an unfinished move', () async {
    final r = await home.run(['--json', 'account', 'move', '--cancel']);
    expect(r.code, 0, reason: '$r');
    expect(r.map['cancelled'], false);
  });

  test('move checks its arguments before touching anything', () async {
    expect((await home.run(['account', 'move'])).code, ExitCodes.usage);
    expect((await home.run(['account', 'move', '--to', 'ftp://example.com'])).code, ExitCodes.usage);
    final bogus = await home.run(['account', 'move', '--to', 'https://example.invalid', '--skip-vault', 'nope']);
    expect(bogus.code, ExitCodes.usage, reason: '$bogus');
    expect((await home.run(['account', 'move', '--to', 'https://example.invalid'], withSession: false)).code,
        ExitCodes.locked);
  });

  test('move asks for confirmation and checks the recovery phrase locally', () async {
    // --phrase-stdin cannot answer the question, so --yes is required.
    final unconfirmed = await home.run(['account', 'move', '--to', 'https://example.invalid', '--phrase-stdin'],
        input: [phrase]);
    expect(unconfirmed.code, ExitCodes.denied, reason: '$unconfirmed');
    expect(unconfirmed.out, contains('this device only'));
    // a valid phrase of another account
    const other = 'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
    final wrong = await home.run(
        ['account', 'move', '--to', 'https://example.invalid', '--phrase-stdin', '--yes'],
        input: [other]);
    expect(wrong.code, ExitCodes.authFailed, reason: '$wrong');
    final invalid = await home.run(
        ['account', 'move', '--to', 'https://example.invalid', '--phrase-stdin', '--yes'],
        input: ['not a phrase']);
    expect(invalid.code, ExitCodes.authFailed, reason: '$invalid');
    // the account did not change
    final st = await home.run(['--json', 'account', 'move-status']);
    expect(st.map['move'], isNull);
    expect(st.map['local_only'], true);
  });

  test('a server account_moved refusal points at `liso account follow`', () {
    final e = mapError(const LisoApiException(
      status: 409,
      code: ErrorCode.accountMoved,
      wireCode: 'account_moved',
      message: 'moved',
    ));
    expect(e.exitCode, ExitCodes.conflict);
    expect(e.message, contains('liso account follow'));
  });
}
