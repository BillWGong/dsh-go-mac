// Opt-in live round-trip against the production DSH Insights endpoint:
//   DSH_INSIGHTS_LIVE_TEST=1 flutter test test/insights/insights_live_test.dart
// It uses a random install, exercises the real IoInsightsTransport over HTTPS,
// and deletes the install again so no test data stays in production.

import 'dart:io';

import 'package:dsh_app/insights/insights_controller.dart';
import 'package:dsh_app/insights/insights_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final live = Platform.environment['DSH_INSIGHTS_LIVE_TEST'] == '1';

  test('live: client joins, uploads over HTTPS, then deletes its data', () async {
    // Allow real sockets: the test binding normally answers HTTP with 400.
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        insightsResumesProvider.overrideWithValue((_) => () {}),
        insightsPlatformProvider.overrideWithValue(
          () => const InsightsPlatformFacts(appVersion: '2.0.0', macos: '15', arch: 'arm64'),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(insightsProvider.notifier);
    await controller.ready;
    await controller.start();

    try {
      await controller.enable();
      final state = container.read(insightsProvider);
      expect(state.consent, InsightsConsent.granted);
      expect(state.hasIdentity, isTrue);
      expect(state.deleteStatus, InsightsDeleteStatus.none, reason: 'upload should succeed: ${state.lastError}');

      controller.recordFeature(InsightsFeature.chat, count: 2);
      controller.recordModel('deepseek', 'deepseek-chat');
      controller.recordUpdate(InsightsUpdateStage.detected, '2.1.0');
      controller.recordErrorCategory(InsightsErrorCategory.network);
      await controller.flush(force: true);

      final after = container.read(insightsProvider);
      expect(after.lastError, isNull);
      expect(after.lastSentAt, isNotNull);
      expect(after.pendingEvents, 5);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(InsightsController.installIdKey), isNotNull);
    } finally {
      await controller.deleteData();
    }
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(InsightsController.installIdKey), isNull);
    expect(container.read(insightsProvider).hasIdentity, isFalse);
    expect(container.read(insightsProvider).consent, InsightsConsent.undecided);
    expect(controller.queuedItems(), isEmpty);
  }, skip: live ? false : 'set DSH_INSIGHTS_LIVE_TEST=1 to run the production round-trip');
}
