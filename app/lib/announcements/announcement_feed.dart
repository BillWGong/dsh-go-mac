// Fetches the static announcement feed. Plain HTTPS GET, no cookies, no
// identifiers, no tracking: the request carries nothing but a fixed User-Agent.
// Sources are tried in order; the first valid document wins. Failures never
// touch the chat, the engine or the rest of the app.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'announcements.dart';

/// One successful fetch: parsed items and the raw document (for the cache).
class AnnouncementFetch {
  const AnnouncementFetch({required this.items, required this.raw});

  final List<Announcement> items;
  final String raw;
}

class AnnouncementFetchException implements Exception {
  const AnnouncementFetchException(this.message);

  final String message;

  @override
  String toString() => 'AnnouncementFetchException: $message';
}

abstract interface class AnnouncementSource {
  Future<AnnouncementFetch> fetch();
}

/// Where the official feed lives. The first address is the project's own
/// GitHub Pages site (custom domain, served from `main` `docs/`); the others
/// are fallbacks for the same file on `main`.
class AnnouncementEndpoints {
  static final list = <Uri>[
    Uri.parse('https://dsh.billw.top/announcements/announcements.json'),
    Uri.parse('https://raw.githubusercontent.com/BillWGong/dsh-go-mac/main/docs/announcements/announcements.json'),
    Uri.parse('https://cdn.jsdelivr.net/gh/BillWGong/dsh-go-mac@main/docs/announcements/announcements.json'),
  ];
}

class HttpAnnouncementSource implements AnnouncementSource {
  HttpAnnouncementSource({
    http.Client? client,
    List<Uri>? endpoints,
    this.timeout = const Duration(seconds: 8),
    this.maxBytes = 256 * 1024,
  }) : _client = client ?? http.Client(),
       _endpoints = endpoints ?? AnnouncementEndpoints.list;

  static const userAgent = 'dsh-go-mac-announcements/1';

  final http.Client _client;
  final List<Uri> _endpoints;
  final Duration timeout;
  final int maxBytes;

  @override
  Future<AnnouncementFetch> fetch() async {
    Object? last;
    for (final uri in _endpoints) {
      try {
        final response = await _client
            .get(uri, headers: const {'accept': 'application/json', 'user-agent': userAgent})
            .timeout(timeout);
        if (response.statusCode != 200) throw HttpException('HTTP ${response.statusCode}', uri: uri);
        if (response.bodyBytes.length > maxBytes) throw FormatException('feed larger than $maxBytes bytes');
        final raw = utf8.decode(response.bodyBytes, allowMalformed: false);
        final items = parseAnnouncementFeed(jsonDecode(raw));
        return AnnouncementFetch(items: items, raw: raw);
      } on Object catch (e) {
        last = e;
      }
    }
    throw AnnouncementFetchException(last == null ? 'no announcement source' : '${last.runtimeType}: $last');
  }
}

/// Swapped in tests; the real source is used everywhere else.
final announcementSourceProvider = Provider<AnnouncementSource>((ref) {
  final source = HttpAnnouncementSource();
  ref.onDispose(source._client.close);
  return source;
});
