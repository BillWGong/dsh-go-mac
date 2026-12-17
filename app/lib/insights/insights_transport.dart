import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Seam for tests; the real transport is [IoInsightsTransport].
abstract interface class InsightsTransport {
  Future<int> postJson(Uri url, String body, {Duration timeout});
  Future<int> deleteJson(Uri url, String body, {Duration timeout});
}

/// One short-lived request per call: no cookie jar, no redirects, no retries.
class IoInsightsTransport implements InsightsTransport {
  const IoInsightsTransport();

  @override
  Future<int> postJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) =>
      _send('POST', url, body, timeout);

  @override
  Future<int> deleteJson(Uri url, String body, {Duration timeout = const Duration(seconds: 8)}) =>
      _send('DELETE', url, body, timeout);

  Future<int> _send(String method, Uri url, String body, Duration timeout) async {
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 1)
      ..userAgent = 'dsh-go-mac';
    try {
      return await () async {
        final request = await client.openUrl(method, url);
        request.followRedirects = false;
        request.persistentConnection = false;
        final bytes = utf8.encode(body);
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        request.contentLength = bytes.length;
        request.add(bytes);
        final response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      }().timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }
}
