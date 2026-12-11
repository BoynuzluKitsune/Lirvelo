import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/core/backup_validator.dart';
import 'package:lirvelo/core/online_consent.dart';

void main() {
  test(
    'HTTP override rejects requests before obtaining a connection by default',
    () async {
      expect(onlineConsent.value, isFalse);
      final client = ConsentHttpOverrides().createHttpClient(null);
      client.findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
      await expectLater(
        client.getUrl(Uri.https('example.invalid')),
        throwsA(isA<HttpException>()),
      );
      await expectLater(
        client.getUrl(Uri.http('example.invalid')),
        throwsA(isA<HttpException>()),
      );
      expect(BackupValidator.allowedSettingsKeys, contains(onlineConsentKey));
    },
  );
}
