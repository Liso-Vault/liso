// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/ui/field_input.dart';

void main() {
  group('FieldInputConfig.forItemField', () {
    test('maps typed fields to proper keyboards and capitalization', () {
      final email = FieldInputConfig.forItemField(type: 'email');
      expect(email.keyboardType, TextInputType.emailAddress);
      expect(email.textCapitalization, TextCapitalization.none);
      expect(email.autocorrect, isFalse);
      expect(email.enableSuggestions, isFalse);

      final url = FieldInputConfig.forItemField(type: 'url');
      expect(url.keyboardType, TextInputType.url);
      expect(url.textCapitalization, TextCapitalization.none);
      expect(url.autocorrect, isFalse);

      final phone = FieldInputConfig.forItemField(type: 'phone');
      expect(phone.keyboardType, TextInputType.phone);
      expect(phone.autocorrect, isFalse);

      final number = FieldInputConfig.forItemField(type: 'number');
      expect(number.keyboardType, TextInputType.number);
      expect(number.autocorrect, isFalse);

      final card = FieldInputConfig.forItemField(type: 'cardNumber');
      expect(card.keyboardType, TextInputType.number);

      final passport = FieldInputConfig.forItemField(type: 'passport');
      expect(passport.textCapitalization, TextCapitalization.characters);
      expect(passport.autocorrect, isFalse);
      expect(passport.monospace, isTrue);

      final seed = FieldInputConfig.forItemField(
        type: 'mnemonicSeed',
        sensitive: true,
      );
      expect(seed.keyboardType, TextInputType.multiline);
      expect(seed.textCapitalization, TextCapitalization.none);
      expect(seed.autocorrect, isFalse);
      expect(seed.enableSuggestions, isFalse);
      expect(seed.enableIMEPersonalizedLearning, isFalse);
      expect(seed.monospace, isTrue);

      final area = FieldInputConfig.forItemField(type: 'textArea');
      expect(area.keyboardType, TextInputType.multiline);
      expect(area.textCapitalization, TextCapitalization.sentences);
      expect(area.textInputAction, TextInputAction.newline);
    });

    test('uses numeric keyboard for sensitive PIN and number fields', () {
      final pin = FieldInputConfig.forItemField(type: 'pin', sensitive: true);
      expect(pin.keyboardType, TextInputType.number);
      expect(pin.enableIMEPersonalizedLearning, isFalse);

      final acctNum = FieldInputConfig.forItemField(
        type: 'number',
        key: 'account_number',
        sensitive: true,
      );
      expect(acctNum.keyboardType, TextInputType.number);
      expect(acctNum.enableIMEPersonalizedLearning, isFalse);

      final password = FieldInputConfig.forItemField(
        type: 'password',
        sensitive: true,
      );
      expect(password.keyboardType, TextInputType.visiblePassword);
      expect(password.enableIMEPersonalizedLearning, isFalse);

      final passport = FieldInputConfig.forItemField(
        type: 'passport',
        sensitive: true,
      );
      expect(passport.textCapitalization, TextCapitalization.characters);
      expect(passport.enableIMEPersonalizedLearning, isFalse);
      expect(passport.monospace, isTrue);
    });

    test('classifies textField keys accurately', () {
      final firstName = FieldInputConfig.forItemField(
        type: 'textField',
        key: 'first_name',
        label: 'First Name',
      );
      expect(firstName.keyboardType, TextInputType.name);
      expect(firstName.textCapitalization, TextCapitalization.words);
      expect(firstName.autocorrect, isFalse);

      final bank = FieldInputConfig.forItemField(
        type: 'textField',
        key: 'bank_name',
        label: 'Bank Name',
      );
      expect(bank.textCapitalization, TextCapitalization.words);

      final username = FieldInputConfig.forItemField(
        type: 'textField',
        key: 'username',
        label: 'Username',
      );
      expect(username.textCapitalization, TextCapitalization.none);
      expect(username.autocorrect, isFalse);
      expect(username.enableSuggestions, isFalse);

      final iban = FieldInputConfig.forItemField(
        type: 'textField',
        key: 'iban',
        label: 'IBAN',
      );
      expect(iban.textCapitalization, TextCapitalization.characters);
      expect(iban.monospace, isTrue);

      final port = FieldInputConfig.forItemField(
        type: 'textField',
        key: 'port',
        label: 'Port',
      );
      expect(port.keyboardType, TextInputType.number);

      final cryptoAddress = FieldInputConfig.forItemField(
        type: 'textField',
        key: 'address',
        label: 'Public address',
      );
      expect(cryptoAddress.textCapitalization, TextCapitalization.none);
      expect(cryptoAddress.autocorrect, isFalse);

      final varName = FieldInputConfig.forItemField(
        type: 'textField',
        key: 'name',
        label: 'Variable name',
      );
      expect(varName.textCapitalization, TextCapitalization.none);
      expect(varName.autocorrect, isFalse);
    });
  });

  group('FieldInputConfig.forAddressPart', () {
    test('uses streetAddress, title case, and uppercase postal code', () {
      final street = FieldInputConfig.forAddressPart('street1');
      expect(street.keyboardType, TextInputType.streetAddress);
      expect(street.textCapitalization, TextCapitalization.words);

      final city = FieldInputConfig.forAddressPart('city');
      expect(city.textCapitalization, TextCapitalization.words);

      final zip = FieldInputConfig.forAddressPart('zip');
      expect(zip.textCapitalization, TextCapitalization.characters);
      expect(zip.autocorrect, isFalse);
    });
  });
}
