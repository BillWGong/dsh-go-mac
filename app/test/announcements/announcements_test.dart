// Announcements: feed validation, source fallback, cache/backoff, read state,
// the one-shot dialog for important items and the 公告中心 page.

import 'dart:convert';

import 'package:dsh_app/announcements/announcement_feed.dart';
import 'package:dsh_app/announcements/announcement_host.dart';
import 'package:dsh_app/announcements/announcement_state.dart';
import 'package:dsh_app/announcements/announcements.dart';
import 'package:dsh_app/announcements/announcements_page.dart';
import 'package:dsh_app/state/notify_state.dart' show FlagController, launchNoticeShownProvider;
import 'package:dsh_app/state/onboarding_state.dart';
import 'package:dsh_app/update/version.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart' show FakeOnboardingPrefs, goldenApp, usePhoneSurface;

final _now = DateTime.utc(2026, 12, 28, 12);
const _v240 = AppVersion(2, 4, 0);

Map<String, Object?> _item({
  String id = 'welcome',
  int revision = 1,
  String? type = 'general',
  String? level = 'low',
  String publishedAt = '2026-12-28T00:00:00Z',
  String? startsAt,
  String? expiresAt,
  String? minVersion,
  String? maxVersion,
  List<String>? platforms,
  bool dismissible = true,
  Object? action,
  String zhTitle = '欢迎',
  String enTitle = 'Welcome',
  String zhBody = '正文内容',
  String enBody = 'Body text',
}) => {
  'id': id,
  'revision': revision,
  'title': {'zh': zhTitle, 'en': enTitle},
  'body': {'zh': zhBody, 'en': enBody},
  'publishedAt': publishedAt,
  if (startsAt != null) 'startsAt': startsAt,
  if (expiresAt != null) 'expiresAt': expiresAt,
  if (minVersion != null) 'minVersion': minVersion,
  if (maxVersion != null) 'maxVersion': maxVersion,
  if (platforms != null) 'platforms': platforms,
  'type': type,
  'level': level,
  'dismissible': dismissible,
  if (action != null) 'action': action,
};

Map<String, Object?> _feed(List<Object?> items) => {'schema': 1, 'announcements': items};

class _FakeSource implements AnnouncementSource {
  _FakeSource(this.result);

  AnnouncementFetch Function() result;
  int calls = 0;

  @override
  Future<AnnouncementFetch> fetch() async {
    calls++;
    return result();
  }
}

AnnouncementFetch _fetch(List<Object?> items) {
  final raw = jsonEncode(_feed(items));
  return AnnouncementFetch(items: parseAnnouncementFeed(jsonDecode(raw)), raw: raw);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugAnnouncementsEnabled = false;
  });
  tearDown(() => debugAnnouncementsEnabled = false);

  group('feed validation', () {
    test('parses valid items, drops broken ones and keeps the highest revision', () {
      final items = parseAnnouncementFeed(
        _feed([
          _item(id: 'a', publishedAt: '2026-12-27T00:00:00Z'),
          _item(id: 'a', revision: 2, publishedAt: '2026-12-27T00:00:00Z'),
          _item(id: 'a', revision: 1, publishedAt: '2026-12-27T00:00:00Z'),
          _item(id: 'Bad Id'),
          _item(id: 'no-title', zhTitle: '', enTitle: ''),
          _item(id: 'long-title', zhTitle: 'x' * 81),
          _item(id: 'zero-rev', revision: 0),
          _item(id: 'bad-date', publishedAt: 'yesterday'),
          _item(id: 'bad-window', startsAt: '2026-12-28T00:00:00Z', expiresAt: '2026-12-27T00:00:00Z'),
          _item(id: 'bad-version', minVersion: 'not-a-version'),
          _item(id: 'bad-platform', platforms: ['beos']),
          _item(id: 'b', publishedAt: '2026-12-26T00:00:00Z'),
        ]),
      );
      expect(items.map((a) => a.id), ['a', 'b']);
      expect(items.first.revision, 2);
    });

    test('only https action links survive', () {
      final items = parseAnnouncementFeed(
        _feed([
          _item(id: 'ok', action: {'zh': '详情', 'en': 'More', 'url': 'https://example.com/x'}),
          _item(id: 'js', action: {'zh': '详情', 'en': 'More', 'url': 'javascript:alert(1)'}),
          _item(id: 'http', action: {'zh': '详情', 'en': 'More', 'url': 'http://example.com/'}),
          _item(id: 'empty', action: {'zh': '详情', 'en': 'More', 'url': 'https://'}),
        ]),
      );
      expect(items.firstWhere((a) => a.id == 'ok').action?.url.toString(), 'https://example.com/x');
      for (final id in ['js', 'http', 'empty']) {
        expect(items.firstWhere((a) => a.id == id).action, isNull);
      }
    });

    test('rejects documents with another schema or no list', () {
      expect(() => parseAnnouncementFeed({'schema': 2, 'announcements': []}), throwsFormatException);
      expect(() => parseAnnouncementFeed({'schema': 1}), throwsFormatException);
      expect(() => parseAnnouncementFeed('nope'), throwsFormatException);
    });

    test('applies the display window, platform and version range', () {
      final a = Announcement.tryParse(
        _item(
          startsAt: '2026-12-28T10:00:00Z',
          expiresAt: '2026-12-28T14:00:00Z',
          minVersion: '2.4.0',
          maxVersion: '2.5.0',
        ),
      )!;
      expect(a.appliesTo(now: _now, version: _v240), isTrue);
      expect(a.appliesTo(now: DateTime.utc(2026, 12, 28, 9), version: _v240), isFalse);
      expect(a.appliesTo(now: DateTime.utc(2026, 12, 28, 14), version: _v240), isFalse);
      expect(a.appliesTo(now: _now, version: const AppVersion(2, 3, 9)), isFalse);
      expect(a.appliesTo(now: _now, version: const AppVersion(2, 5, 1)), isFalse);
      expect(a.appliesTo(now: _now, version: _v240, platform: 'windows'), isFalse);
    });

    test('wantsPopup only for important or high level', () {
      expect(Announcement.tryParse(_item(id: 'n'))!.wantsPopup, isFalse);
      expect(Announcement.tryParse(_item(id: 'i', type: 'important'))!.wantsPopup, isTrue);
      expect(Announcement.tryParse(_item(id: 'h', level: 'high'))!.wantsPopup, isTrue);
    });
  });

  group('source', () {
    test('falls through to the next endpoint and sends no identifiers', () async {
      final seen = <http.BaseRequest>[];
      final client = MockClient((request) async {
        seen.add(request);
        if (request.url.host == 'dsh.billw.top') return http.Response('down', 503);
        return http.Response.bytes(
          utf8.encode(jsonEncode(_feed([_item(id: 'from-raw')]))),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final source = HttpAnnouncementSource(
        client: client,
        endpoints: [Uri.parse('https://dsh.billw.top/announcements/announcements.json'), Uri.parse('https://raw.example/announcements.json')],
      );
      final fetch = await source.fetch();
      expect(fetch.items.single.id, 'from-raw');
      expect(seen, hasLength(2));
      for (final request in seen) {
        expect(request.headers['cookie'], isNull);
        expect(request.headers['user-agent'], HttpAnnouncementSource.userAgent);
        expect(request.headers.containsKey('authorization'), isFalse);
      }
    });

    test('all endpoints failing throws and oversized feeds are rejected', () async {
      final down = HttpAnnouncementSource(
        client: MockClient((_) async => http.Response('nope', 500)),
        endpoints: [Uri.parse('https://a.example/f.json')],
      );
      await expectLater(down.fetch(), throwsA(isA<AnnouncementFetchException>()));

      final huge = HttpAnnouncementSource(
        client: MockClient((_) async => http.Response('x' * 300000, 200)),
        endpoints: [Uri.parse('https://a.example/f.json')],
        maxBytes: 1024,
      );
      await expectLater(huge.fetch(), throwsA(isA<AnnouncementFetchException>()));
    });
  });

  group('controller', () {
    ProviderContainer container(_FakeSource source, {DateTime Function()? clock}) {
      final c = ProviderContainer(
        overrides: [
          announcementSourceProvider.overrideWithValue(source),
          announcementClockProvider.overrideWithValue(clock ?? () => _now),
          announcementVersionProvider.overrideWithValue(_v240),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('caches the feed and respects the refresh interval', () async {
      final source = _FakeSource(() => _fetch([_item(id: 'a')]));
      final c = container(source);
      final ctrl = c.read(announcementsProvider.notifier);
      await ctrl.ensureLoaded();
      expect(c.read(announcementsProvider).items.single.id, 'a');
      expect(source.calls, 1);
      await ctrl.ensureLoaded();
      expect(source.calls, 1, reason: 'fresh cache is not refetched');
      await ctrl.refresh(force: true);
      expect(source.calls, 2);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AnnouncementsController.cacheKey), contains('"a"'));
    });

    test('a failure keeps the cached feed and backs off', () async {
      var fail = false;
      final source = _FakeSource(() {
        if (fail) throw const AnnouncementFetchException('offline');
        return _fetch([_item(id: 'a')]);
      });
      var now = _now;
      final c = container(source, clock: () => now);
      final ctrl = c.read(announcementsProvider.notifier);
      await ctrl.ensureLoaded();
      expect(c.read(announcementsProvider).items, hasLength(1));

      fail = true;
      now = now.add(const Duration(hours: 1));
      await ctrl.ensureLoaded();
      final afterFail = c.read(announcementsProvider);
      expect(afterFail.items.single.id, 'a', reason: 'cache survives');
      expect(afterFail.error, contains('offline'));
      expect(afterFail.failures, 1);
      expect(source.calls, 2);

      // Within the 1-minute backoff: no new request.
      now = now.add(const Duration(seconds: 30));
      await ctrl.ensureLoaded();
      expect(source.calls, 2);

      // After the backoff it retries; success clears the error.
      fail = false;
      now = now.add(const Duration(seconds: 40));
      await ctrl.ensureLoaded();
      expect(source.calls, 3);
      expect(c.read(announcementsProvider).error, isNull);
      expect(c.read(announcementsProvider).failures, 0);
    });

    test('a cached feed is shown without any network', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AnnouncementsController.cacheKey, jsonEncode(_feed([_item(id: 'cached')])));
      await prefs.setInt(AnnouncementsController.fetchedAtKey, _now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch);
      final source = _FakeSource(() => throw StateError('should not fetch'));
      final c = container(source);
      await c.read(announcementsProvider.notifier).ensureLoaded();
      expect(c.read(announcementsProvider).items.single.id, 'cached');
      expect(source.calls, 0);
    });

    test('read, close, mute and revision bumps', () async {
      final source = _FakeSource(() => _fetch([_item(id: 'a', revision: 1, type: 'important')]));
      final c = container(source);
      final ctrl = c.read(announcementsProvider.notifier);
      await ctrl.ensureLoaded();
      final a = c.read(announcementsProvider).items.single;
      expect(c.read(announcementsProvider).unreadCount(now: _now, version: _v240), 1);

      await ctrl.markRead(a);
      expect(c.read(announcementsProvider).unreadCount(now: _now, version: _v240), 0);

      // A newer revision is unread again and may pop again.
      final bumped = Announcement.tryParse(_item(id: 'a', revision: 2, type: 'important'))!;
      source.result = () => _fetch([_item(id: 'a', revision: 2, type: 'important')]);
      await ctrl.refresh(force: true);
      final s = c.read(announcementsProvider);
      expect(s.isRead(bumped), isFalse);
      expect(s.unreadCount(now: _now, version: _v240), 1);

      await ctrl.mute(bumped);
      expect(c.read(announcementsProvider).isMuted(bumped), isTrue);
      expect(c.read(announcementsProvider).unreadCount(now: _now, version: _v240), 0);
      expect(c.read(announcementsProvider).active(now: _now, version: _v240), hasLength(1), reason: 'muted stays on the board');

      await ctrl.close(bumped);
      final closed = c.read(announcementsProvider);
      expect(closed.active(now: _now, version: _v240), isEmpty);
      expect(closed.history(now: _now, version: _v240).single.id, 'a');

      // Persisted across a fresh container.
      final c2 = container(source);
      await c2.read(announcementsProvider.notifier).ensureLoaded(refresh: false);
      final s2 = c2.read(announcementsProvider);
      expect(s2.isClosed(bumped), isTrue);
      expect(s2.isMuted(bumped), isTrue);
      expect(s2.isRead(a), isTrue);
    });
  });

  group('dialog host', () {
    ProviderScope hostScope(_FakeSource source, Widget child, {bool welcomeSeen = true}) => ProviderScope(
      overrides: [
        announcementSourceProvider.overrideWithValue(source),
        announcementClockProvider.overrideWithValue(() => _now),
        announcementVersionProvider.overrideWithValue(_v240),
        onboardingPrefsProvider.overrideWith(
          () => FakeOnboardingPrefs(
            OnboardingPrefs(loaded: true, welcomeSeen: welcomeSeen, officialChannelsSeen: welcomeSeen),
          ),
        ),
      ],
      child: MaterialApp(home: AnnouncementHost(firstDelay: Duration.zero, child: child)),
    );

    testWidgets('important announcement pops once per revision and can be closed', (tester) async {
      debugAnnouncementsEnabled = true;
      final source = _FakeSource(() => _fetch([_item(id: 'maint', type: 'important', level: 'high', zhTitle: '维护通知', enTitle: 'Maintenance')]));
      await tester.pumpWidget(hostScope(source, const Scaffold(body: Text('home'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('announcement-dialog-ok')), findsOneWidget);
      expect(find.text('维护通知'), findsOneWidget);

      // Closing with × marks it as seen (popped) but keeps it unread.
      await tester.tap(find.byKey(const ValueKey('announcement-dialog-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('announcement-dialog-ok')), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AnnouncementsController.poppedKey), contains('"maint"'));
      expect(prefs.getString(AnnouncementsController.readKey), isNull);
    });

    testWidgets('a popped important announcement does not pop again on the next launch', (tester) async {
      debugAnnouncementsEnabled = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AnnouncementsController.poppedKey, jsonEncode({'maint': 1}));
      final source = _FakeSource(() => _fetch([_item(id: 'maint', type: 'important', level: 'high')]));
      await tester.pumpWidget(hostScope(source, const Scaffold(body: Text('home'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('announcement-dialog-ok')), findsNothing);
    });

    testWidgets('normal announcements never pop; onboarding and the update sheet postpone the popup', (tester) async {
      debugAnnouncementsEnabled = true;
      final normal = _FakeSource(() => _fetch([_item(id: 'n', type: 'general')]));
      await tester.pumpWidget(hostScope(normal, const Scaffold(body: Text('home'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('announcement-dialog-ok')), findsNothing);

      final important = _FakeSource(() => _fetch([_item(id: 'i', type: 'important', level: 'high')]));
      await tester.pumpWidget(hostScope(important, const Scaffold(body: Text('home')), welcomeSeen: false));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('announcement-dialog-ok')), findsNothing, reason: 'first-run onboarding');

      // Another launch notice (the update sheet) already took this launch.
      final c = ProviderContainer(
        overrides: [
          announcementSourceProvider.overrideWithValue(important),
          announcementClockProvider.overrideWithValue(() => _now),
          announcementVersionProvider.overrideWithValue(_v240),
          onboardingPrefsProvider.overrideWith(
            () => FakeOnboardingPrefs(const OnboardingPrefs(loaded: true, welcomeSeen: true, officialChannelsSeen: true)),
          ),
          launchNoticeShownProvider.overrideWith(() => FlagController(true)),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(home: AnnouncementHost(firstDelay: Duration.zero, child: const Scaffold(body: Text('home')))),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('announcement-dialog-ok')), findsNothing);
    });

    testWidgets('the disabled flag keeps the host inert', (tester) async {
      final source = _FakeSource(() => _fetch([_item(id: 'i', type: 'important', level: 'high')]));
      await tester.pumpWidget(hostScope(source, const Scaffold(body: Text('home'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('announcement-dialog-ok')), findsNothing);
      expect(source.calls, 0);
    });
  });

  group('公告中心 page', () {
    testWidgets('lists current and history, and marks read / mutes / closes', (tester) async {
      usePhoneSurface(tester);
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode(
        _feed([
          _item(id: 'active', zhTitle: '当前公告标题', enTitle: 'Active title', publishedAt: '2026-12-27T00:00:00Z'),
          _item(id: 'old', zhTitle: '历史公告标题', enTitle: 'Old title', publishedAt: '2026-11-01T00:00:00Z', expiresAt: '2026-12-01T00:00:00Z'),
        ]),
      );
      await prefs.setString(AnnouncementsController.cacheKey, raw);
      await prefs.setInt(AnnouncementsController.fetchedAtKey, _now.millisecondsSinceEpoch);
      final source = _FakeSource(() => throw StateError('cached feed is fresh'));
      await tester.pumpWidget(
        goldenApp(
          home: ProviderScope(
            overrides: [
              announcementSourceProvider.overrideWithValue(source),
              announcementClockProvider.overrideWithValue(() => _now),
              announcementVersionProvider.overrideWithValue(_v240),
            ],
            child: const AnnouncementsPage(),
          ),
          brightness: Brightness.light,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('announcement-unread-active')), findsOneWidget);
      expect(find.text('当前公告标题'), findsOneWidget);
      expect(find.text('历史公告标题'), findsOneWidget);
      expect(find.byKey(const ValueKey('announcement-read-old')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('announcement-read-active')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('announcement-unread-active')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('announcement-close-active')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('announcement-unread-active')), findsNothing);
      expect(find.byKey(const ValueKey('announcement-read-active')), findsNothing);
    });

    testWidgets('settings tile shows an unread badge', (tester) async {
      usePhoneSurface(tester);
      debugAnnouncementsEnabled = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AnnouncementsController.cacheKey, jsonEncode(_feed([_item(id: 'a')])));
      await prefs.setInt(AnnouncementsController.fetchedAtKey, _now.millisecondsSinceEpoch);
      final source = _FakeSource(() => throw StateError('cached feed is fresh'));
      await tester.pumpWidget(
        goldenApp(
          home: ProviderScope(
            overrides: [
              announcementSourceProvider.overrideWithValue(source),
              announcementClockProvider.overrideWithValue(() => _now),
              announcementVersionProvider.overrideWithValue(_v240),
            ],
            child: const Scaffold(body: AnnouncementsSettingsTile(icon: Icons.campaign_outlined, tint: 0)),
          ),
          brightness: Brightness.dark,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('settings-announcements')), findsOneWidget);
      expect(find.textContaining('1 条未读'), findsOneWidget);
    });
  });
}
