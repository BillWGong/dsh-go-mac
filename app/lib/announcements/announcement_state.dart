// Announcement state: cached feed, per-revision read / closed / muted / popped
// records, throttled refresh with failure backoff.
//
// All network work is asynchronous and best-effort; a failure keeps the cached
// feed and never blocks or interrupts the rest of the app. Nothing is reported
// to Insights or anywhere else.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../state/app_info.dart';
import '../update/version.dart';
import 'announcement_feed.dart';
import 'announcements.dart';

/// Injectable clock (tests pin "now"; production reads the local clock).
final announcementClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The app version announcements are filtered against.
final announcementVersionProvider = Provider<AppVersion>((ref) => announcementAppVersion(AppInfo.version));

class AnnouncementsState {
  const AnnouncementsState({
    this.loaded = false,
    this.items = const [],
    this.read = const {},
    this.closed = const {},
    this.muted = const {},
    this.popped = const {},
    this.fetchedAt,
    this.lastAttemptAt,
    this.failures = 0,
    this.refreshing = false,
    this.error,
  });

  /// Local records (cache + read/closed/muted/popped) have been read.
  final bool loaded;

  /// Every validated item in the feed, newest first (including expired ones).
  final List<Announcement> items;

  /// id → highest revision the person has read / closed / muted / seen popped.
  final Map<String, int> read;
  final Map<String, int> closed;
  final Map<String, int> muted;
  final Map<String, int> popped;

  final DateTime? fetchedAt;
  final DateTime? lastAttemptAt;

  /// Consecutive failed refresh attempts (drives the backoff).
  final int failures;
  final bool refreshing;
  final String? error;

  bool isRead(Announcement a) => (read[a.id] ?? 0) >= a.revision;
  bool isClosed(Announcement a) => (closed[a.id] ?? 0) >= a.revision;
  bool isMuted(Announcement a) => (muted[a.id] ?? 0) >= a.revision;
  bool hasPopped(Announcement a) => (popped[a.id] ?? 0) >= a.revision;

  /// Active, not closed, not muted and not read at this revision.
  bool isUnread(Announcement a, {required DateTime now, required AppVersion version}) =>
      a.appliesTo(now: now, version: version) && !isClosed(a) && !isMuted(a) && !isRead(a);

  /// In-window announcements still on the board (muted ones stay visible, just
  /// without an unread mark).
  List<Announcement> active({required DateTime now, required AppVersion version}) => [
    for (final a in items)
      if (a.appliesTo(now: now, version: version) && !isClosed(a)) a,
  ];

  /// Expired / out-of-window announcements plus the ones the person closed.
  List<Announcement> history({required DateTime now, required AppVersion version}) => [
    for (final a in items)
      if (!a.appliesTo(now: now, version: version) || isClosed(a)) a,
  ];

  int unreadCount({required DateTime now, required AppVersion version}) {
    var n = 0;
    for (final a in items) {
      if (isUnread(a, now: now, version: version)) n++;
    }
    return n;
  }

  AnnouncementsState copyWith({
    bool? loaded,
    List<Announcement>? items,
    Map<String, int>? read,
    Map<String, int>? closed,
    Map<String, int>? muted,
    Map<String, int>? popped,
    DateTime? fetchedAt,
    DateTime? lastAttemptAt,
    int? failures,
    bool? refreshing,
    String? error,
    bool clearError = false,
  }) => AnnouncementsState(
    loaded: loaded ?? this.loaded,
    items: items ?? this.items,
    read: read ?? this.read,
    closed: closed ?? this.closed,
    muted: muted ?? this.muted,
    popped: popped ?? this.popped,
    fetchedAt: fetchedAt ?? this.fetchedAt,
    lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
    failures: failures ?? this.failures,
    refreshing: refreshing ?? this.refreshing,
    error: clearError ? null : (error ?? this.error),
  );
}

class AnnouncementsController extends Notifier<AnnouncementsState> {
  static const cacheKey = 'announcements_cache_v1';
  static const fetchedAtKey = 'announcements_fetched_at_v1';
  static const readKey = 'announcements_read_v1';
  static const closedKey = 'announcements_closed_v1';
  static const mutedKey = 'announcements_muted_v1';
  static const poppedKey = 'announcements_popped_v1';

  /// Automatic refresh interval; a cached feed is shown meanwhile.
  static const refreshInterval = Duration(minutes: 30);

  /// Backoff after consecutive failures (then keep the last step).
  static const backoff = <Duration>[Duration(minutes: 1), Duration(minutes: 5), Duration(minutes: 30)];

  Future<void>? _load;
  Future<void>? _refresh;
  bool _localLoaded = false;
  DateTime? _lastAttempt;

  DateTime _now() => ref.read(announcementClockProvider)();
  AnnouncementSource get _source => ref.read(announcementSourceProvider);

  @override
  AnnouncementsState build() {
    _load = null;
    _refresh = null;
    _localLoaded = false;
    _lastAttempt = null;
    ref.onDispose(() {
      _load = null;
      _refresh = null;
    });
    return const AnnouncementsState();
  }

  Future<void> _loadLocal() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      List<Announcement> items = const [];
      final raw = prefs.getString(cacheKey);
      if (raw != null && raw.isNotEmpty) {
        try {
          items = parseAnnouncementFeed(jsonDecode(raw));
        } catch (_) {
          items = const [];
        }
      }
      final fetched = prefs.getInt(fetchedAtKey);
      state = state.copyWith(
        loaded: true,
        items: items,
        read: _decodeMap(prefs.getString(readKey)),
        closed: _decodeMap(prefs.getString(closedKey)),
        muted: _decodeMap(prefs.getString(mutedKey)),
        popped: _decodeMap(prefs.getString(poppedKey)),
        fetchedAt: fetched == null ? null : DateTime.fromMillisecondsSinceEpoch(fetched, isUtc: true),
      );
    } catch (_) {
      // No preferences backend (tests / first launch): empty, still usable.
      state = state.copyWith(loaded: true);
    }
  }

  /// Loads the cached feed and records once, then refreshes when due. Never
  /// throws: a failed refresh leaves the cache in place.
  Future<void> ensureLoaded({bool refresh = true}) async {
    if (!_localLoaded) {
      _localLoaded = true;
      _load ??= _loadLocal();
      await _load;
    }
    if (refresh && _due()) await this.refresh();
  }

  bool _due() {
    if (state.refreshing) return false;
    final now = _now().toUtc();
    final lastAttempt = state.lastAttemptAt ?? _lastAttempt;
    if (state.failures > 0 && lastAttempt != null) {
      final wait = backoff[(state.failures - 1).clamp(0, backoff.length - 1)];
      if (now.difference(lastAttempt) < wait) return false;
    }
    final fetched = state.fetchedAt;
    return fetched == null || now.difference(fetched) >= refreshInterval;
  }

  /// Fetches the feed. Concurrent calls share one request; without [force]
  /// the interval and the failure backoff are honoured.
  Future<void> refresh({bool force = false}) {
    if (_refresh case final pending?) return pending;
    if (!force && !_due()) return Future.value();
    final task = _refreshOnce();
    _refresh = task;
    return task.whenComplete(() {
      if (identical(_refresh, task)) _refresh = null;
    });
  }

  Future<void> _refreshOnce() async {
    final attemptAt = _now().toUtc();
    _lastAttempt = attemptAt;
    state = state.copyWith(refreshing: true, lastAttemptAt: attemptAt);
    try {
      final result = await _source.fetch();
      if (!ref.mounted) return;
      state = state.copyWith(
        loaded: true,
        items: result.items,
        fetchedAt: attemptAt,
        failures: 0,
        refreshing: false,
        clearError: true,
      );
      await _persistFetch(result.raw, attemptAt);
    } on Object catch (e) {
      if (!ref.mounted) return;
      final message = e is AnnouncementFetchException ? e.message : e.runtimeType.toString();
      state = state.copyWith(refreshing: false, failures: state.failures + 1, error: message.length > 160 ? message.substring(0, 160) : message);
    }
  }

  Future<void> markRead(Announcement a) => _record(state.read, a, (next) => state = state.copyWith(read: next), readKey);
  Future<void> close(Announcement a) => _record(state.closed, a, (next) => state = state.copyWith(closed: next), closedKey);
  Future<void> mute(Announcement a) => _record(state.muted, a, (next) => state = state.copyWith(muted: next), mutedKey);
  Future<void> markPopped(Announcement a) => _record(state.popped, a, (next) => state = state.copyWith(popped: next), poppedKey);

  Future<void> _record(Map<String, int> current, Announcement a, void Function(Map<String, int>) apply, String key) async {
    if ((current[a.id] ?? 0) >= a.revision) return;
    final next = {...current, a.id: a.revision};
    apply(next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(next));
    } catch (_) {
      // Kept for this run only.
    }
  }

  Future<void> _persistFetch(String raw, DateTime at) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(cacheKey, raw);
      await prefs.setInt(fetchedAtKey, at.millisecondsSinceEpoch);
    } catch (_) {}
  }

  static Map<String, int> _decodeMap(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is int) entry.key as String: entry.value as int,
      };
    } catch (_) {
      return const {};
    }
  }
}

final announcementsProvider = NotifierProvider<AnnouncementsController, AnnouncementsState>(AnnouncementsController.new);
