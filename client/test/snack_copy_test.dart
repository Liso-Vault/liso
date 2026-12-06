// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/ui/snack.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('errorReport has the message, details, version and platform', () {
    final r = errorReport('It broke.', details: 'StateError: bad state');
    final lines = r.split('\n');
    expect(lines[0], 'It broke.');
    expect(lines[1], 'Details: StateError: bad state');
    expect(lines[2], startsWith('Liso '));
  });

  test('errorReport skips empty or repeated details', () {
    expect(errorReport('Oops', details: 'Oops').split('\n'), hasLength(2));
    expect(errorReport('Oops').split('\n'), hasLength(2));
  });

  test('errorDetails names the error type once', () {
    expect(errorDetails(const LisoSdkException('nope')), contains('nope'));
    expect(errorDetails(StateError('x')), 'StateError: Bad state: x');
  });

  testWidgets('error toasts copy the report; info toasts have no copy button', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );

    showSnack(ctx, 'Saved');
    await tester.pumpAndSettle();
    expect(find.byType(IconButton), findsNothing);

    showSnack(ctx, 'It broke.', kind: SnackKind.error, details: 'E: detail');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(IconButton));
    await tester.pump();
    expect(copied, startsWith('It broke.\nDetails: E: detail\nLiso '));
    await tester.pump(const Duration(seconds: 6));
  });
}
