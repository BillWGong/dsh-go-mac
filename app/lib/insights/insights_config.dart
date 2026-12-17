// DSH Insights: DSH Go Mac's own, opt-in product analytics.
//
// Completely independent from the upstream usage statistics: separate consent,
// separate install id, separate queue, separate transport and separate server.
// Nothing is collected or sent until the person explicitly joins.

import '../state/app_info.dart';

const insightsDefaultOrigin = 'https://dshgomac.lz-s.cn';
const insightsPrivacyVersion = '2026-12-17';
const insightsSchemaVersion = 1;
const insightsClientId = 'dsh-go-mac/${AppInfo.telemetryVersion}';

/// `--dart-define=DSH_INSIGHTS_ENDPOINT=https://…` (or loopback HTTP for tests).
const _endpointDefine = String.fromEnvironment('DSH_INSIGHTS_ENDPOINT');

Uri? insightsOriginFrom(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null || uri.host.isEmpty) return null;
  final loopback = uri.host == 'localhost' || uri.host == '127.0.0.1';
  if (uri.scheme != 'https' && !(uri.scheme == 'http' && loopback)) return null;
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null);
}

/// The Insights origin: build override when valid, else production.
Uri get insightsOrigin => insightsOriginFrom(_endpointDefine) ?? Uri.parse(insightsDefaultOrigin);

Uri insightsBatchUrl(Uri origin) => origin.resolve('/api/insights/v1/batch');
Uri insightsInstallUrl(Uri origin) => origin.resolve('/api/insights/v1/install');
Uri insightsMetaUrl(Uri origin) => origin.resolve('/api/insights/v1/meta');
