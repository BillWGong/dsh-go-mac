// Regression tests for issue #7: on ad-hoc signed macOS builds the default
// Data Protection Keychain answers -34018 (errSecMissingEntitlement), so
// AppSecureStorage must pass usesDataProtectionKeychain=false to the plugin.

import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async {
        calls.add(call);
        if (call.method == 'read') return 'secret-value';
        if (call.method == 'readAll') return <String, String>{'k': 'v'};
        return null;
      },
    );
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
  });

  test('macOS writes and reads without the Data Protection Keychain', () async {
    const storage = AppSecureStorage.forPlatform('macos');
    await storage.write(key: 'deepseek_api_key', value: 'sk-test');
    await storage.read(key: 'deepseek_api_key');
    await storage.delete(key: 'deepseek_api_key');

    expect(calls.map((c) => c.method), ['write', 'read', 'delete']);
    for (final call in calls) {
      final args = call.arguments as Map<Object?, Object?>;
      final options = (args['options'] as Map).cast<String, String>();
      expect(options['usesDataProtectionKeychain'], 'false', reason: '${call.method} must use the login keychain');
    }
  });

  test('macOS readAll keeps the login-keychain option too', () async {
    const storage = AppSecureStorage.forPlatform('macos');
    expect(await storage.readAll(), {'k': 'v'});
    final options = ((calls.single.arguments as Map<Object?, Object?>)['options'] as Map).cast<String, String>();
    expect(options['usesDataProtectionKeychain'], 'false');
  });

  test('write failure is rethrown with the underlying PlatformException intact', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      throw PlatformException(code: 'Unexpected security result code', message: '-34018');
    });
    const storage = AppSecureStorage.forPlatform('macos');
    await expectLater(
      storage.write(key: 'deepseek_api_key', value: 'sk-test'),
      throwsA(isA<PlatformException>().having((e) => e.message, 'message', '-34018')),
    );
  });
}
