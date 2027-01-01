// Daily aggregated local queue for DSH Insights: bounded, offline-first, and
// typed. It only ever holds whitelisted enums and counts.

import 'dart:convert';

import '../diagnostics/diagnostic_codes.dart';
import 'insights_config.dart';
import 'insights_models.dart';

class InsightsQueuedEvent {
  InsightsQueuedEvent({required this.type, required this.name, required this.version, required this.count});

  final String type;
  final String name;
  final String version;
  int count;

  String get key => '$type:$name:$version';

  Map<String, Object?> toJson() => {'t': type, 'n': name, 'v': version, 'c': count};

  static InsightsQueuedEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['t'];
    final name = raw['n'];
    final version = raw['v'];
    final count = raw['c'];
    if (type is! String || name is! String || version is! String || count is! int || count < 1) return null;
    if (type != 'model_use' && type != 'feature_use' && type != 'update_event' && type != 'stability') return null;
    return InsightsQueuedEvent(type: type, name: name, version: version, count: count);
  }
}

class InsightsDay {
  InsightsDay({
    required this.day,
    required this.version,
    required this.active,
    required this.macos,
    required this.arch,
    this.hardwareArch = '',
    this.processArch = '',
    this.translation = '',
    Map<String, InsightsQueuedEvent>? events,
    this.dirty = true,
  }) : events = events ?? <String, InsightsQueuedEvent>{};

  final String day;
  String version;
  bool active;
  String macos;
  String arch;

  /// Native-detected facts (optional; empty for queues written by older builds).
  String hardwareArch;
  String processArch;
  String translation;
  final Map<String, InsightsQueuedEvent> events;
  bool dirty;

  // A response acknowledges only the revision actually sent over the wire.
  int revision = 0;
  void changed() {
    dirty = true;
    revision++;
  }

  Map<String, Object?> toJson() => {
    'version': version,
    'active': active,
    'macos': macos,
    'arch': arch,
    if (hardwareArch.isNotEmpty) 'hardware_arch': hardwareArch,
    if (processArch.isNotEmpty) 'process_arch': processArch,
    if (translation.isNotEmpty) 'translation': translation,
    'dirty': dirty,
    'events': {for (final entry in events.entries) entry.key: entry.value.toJson()},
  };

  static const _archValues = {'arm64', 'x64', 'unknown'};
  static const _translationValues = {'native', 'rosetta', 'unknown'};

  static String _optional(Object? raw, Set<String> allowed) =>
      raw is String && allowed.contains(raw) ? raw : '';

  static InsightsDay? fromJson(String day, Object? raw) {
    if (raw is! Map) return null;
    final version = raw['version'];
    final macos = raw['macos'];
    final arch = raw['arch'];
    if (version is! String || macos is! String || arch is! String) return null;
    if (arch != 'arm64' && arch != 'x64' && arch != 'unknown') return null;
    final events = <String, InsightsQueuedEvent>{};
    if (raw['events'] case final Map<Object?, Object?> map) {
      for (final value in map.values) {
        final event = InsightsQueuedEvent.fromJson(value);
        if (event != null) events[event.key] = event;
      }
    }
    return InsightsDay(
      day: day,
      version: version,
      active: raw['active'] == true,
      macos: macos,
      arch: arch,
      hardwareArch: _optional(raw['hardware_arch'], _archValues),
      processArch: _optional(raw['process_arch'], _archValues),
      translation: _optional(raw['translation'], _translationValues),
      events: events,
      dirty: raw['dirty'] != false,
    );
  }
}

class InsightsQueue {
  InsightsQueue();

  /// How many UTC days stay queued while offline; the oldest drop first.
  static const int maxDays = 14;

  /// Upper bound per day on distinct event keys.
  static const int maxEventsPerDay = 96;

  final Map<String, InsightsDay> days = <String, InsightsDay>{};

  // Only three local flags survive day pruning. Revoking consent drops them
  // with the rest of the queue. They add no fields to the wire payload.
  static const _milestones = {InsightsFeature.firstSend, InsightsFeature.firstReply, InsightsFeature.firstTaskDone};
  final _seen = <InsightsFeature>{};

  bool hasMilestone(InsightsFeature feature) => _seen.contains(feature);

  /// Failure/backoff bookkeeping persists with the queue.
  DateTime? lastAttemptAt;
  int failures = 0;

  bool get isEmpty => days.isEmpty;

  int get eventCount => days.values.fold(0, (sum, d) => sum + d.events.length);

  List<String> dirtyDays() {
    final list = days.values.where((d) => d.dirty).map((d) => d.day).toList()..sort();
    return list;
  }

  InsightsDay _day(String day, String appVersion, String macos, String arch) {
    final existing = days[day];
    if (existing != null) return existing;
    final created = InsightsDay(day: day, version: appVersion, active: false, macos: macos, arch: arch);
    days[day] = created;
    return created;
  }

  void recordActive({
    required String day,
    required String version,
    required String macos,
    required String arch,
    String hardwareArch = '',
    String processArch = '',
    String translation = '',
  }) {
    final entry = _day(day, version, macos, arch);
    final changed =
        !entry.active ||
        entry.version != version ||
        entry.macos != macos ||
        entry.arch != arch ||
        entry.hardwareArch != hardwareArch ||
        entry.processArch != processArch ||
        entry.translation != translation;
    entry
      ..version = version
      ..macos = macos
      ..arch = arch
      ..hardwareArch = hardwareArch
      ..processArch = processArch
      ..translation = translation
      ..active = true;
    if (changed) entry.changed();
  }

  void _addEvent(String day, String appVersion, String type, String name, String version, {int count = 1}) {
    final entry = _day(day, appVersion, '0', 'unknown');
    if (entry.events.length >= maxEventsPerDay && !entry.events.containsKey('$type:$name:$version')) return;
    final key = '$type:$name:$version';
    final existing = entry.events[key];
    if (existing == null) {
      entry.events[key] = InsightsQueuedEvent(type: type, name: name, version: version, count: count);
    } else {
      existing.count += count;
    }
    entry.changed();
  }

  void recordModel(String day, String appVersion, String category) {
    _addEvent(day, appVersion, 'model_use', category, '');
  }

  void recordFeature(String day, String appVersion, InsightsFeature feature, {int count = 1}) {
    if (_milestones.contains(feature)) {
      if (hasMilestone(feature)) return;
      _addEvent(day, appVersion, 'feature_use', feature.wire, '');
      if (days[day]!.events.containsKey('feature_use:${feature.wire}:')) _seen.add(feature);
      return;
    }
    _addEvent(day, appVersion, 'feature_use', feature.wire, '', count: count);
  }

  void recordUpdate(String day, String appVersion, InsightsUpdateStage stage, String targetVersion) {
    _addEvent(day, appVersion, 'update_event', stage.wire, targetVersion);
  }

  void recordStability(String day, String appVersion, InsightsErrorCategory category, {int count = 1}) {
    _addEvent(day, appVersion, 'stability', category.wire, appVersion, count: count);
  }

  void recordStabilityName(String day, String appVersion, String name, {int count = 1}) {
    _addEvent(day, appVersion, 'stability', name, appVersion, count: count);
  }

  /// A fixed diagnostic code with the number of occurrences it stands for.
  void recordDiagnostic(String day, String appVersion, DiagnosticCode code, {int count = 1}) {
    _addEvent(day, appVersion, 'stability', code.wire, appVersion, count: count);
  }

  /// Drops days older than [today] minus [maxDays] - 1; keeps order stable.
  void prune(String today) {
    final cutoff = _dayOffset(today, -(maxDays - 1));
    days.removeWhere((day, _) => day.compareTo(cutoff) < 0);
  }

  void markSent(String day, {required int revision}) {
    final entry = days[day];
    if (entry != null && entry.revision == revision) entry.dirty = false;
  }

  /// Builds the exact wire payload for one day (see services/insights/src/schema.ts).
  Map<String, Object?> batchFor(
    String day, {
    required String installId,
    required String deleteToken,
    required String appVersion,
    required String privacyVersion,
  }) {
    final entry = days[day]!;
    final compactDay = day.replaceAll('-', '');
    final events = <Map<String, Object?>>[
      for (final event in entry.events.values)
        {
          // The UTC day is part of the idempotency key so the same metric on
          // another day is a distinct server row instead of a collision.
          'key': '${event.key}$compactDay',
          'day': day,
          'type': event.type,
          'name': event.name,
          if (event.count > 1) 'count': event.count,
          if (event.version.isNotEmpty) 'version': event.version,
        },
    ];
    return {
      'schema': insightsSchemaVersion,
      'client': insightsClientId,
      'appVersion': appVersion,
      'installId': installId,
      'deleteToken': deleteToken,
      'privacyVersion': privacyVersion,
      if (entry.active)
        'active': {
          'day': day,
          'version': entry.version,
          'macos': entry.macos,
          'arch': entry.arch,
          if (entry.hardwareArch.isNotEmpty) 'hardware_arch': entry.hardwareArch,
          if (entry.processArch.isNotEmpty) 'process_arch': entry.processArch,
          if (entry.translation.isNotEmpty) 'translation': entry.translation,
        },
      if (events.isNotEmpty) 'events': events,
    };
  }

  String encode() => jsonEncode({
    if (_seen.isNotEmpty) 'milestones': [for (final feature in _seen) feature.wire],
    'days': {for (final entry in days.entries) entry.key: entry.value.toJson()},
    'lastAttemptAt': lastAttemptAt?.millisecondsSinceEpoch,
    'failures': failures,
  });

  static InsightsQueue decode(String? raw) {
    final queue = InsightsQueue();
    if (raw == null || raw.isEmpty) return queue;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return queue;
      if (json['lastAttemptAt'] case final int ms) {
        queue.lastAttemptAt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      }
      if (json['failures'] case final int count when count >= 0) queue.failures = count;
      if (json['days'] case final Map<Object?, Object?> map) {
        for (final entry in map.entries) {
          final day = entry.key;
          if (day is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)) continue;
          final parsed = InsightsDay.fromJson(day, entry.value);
          if (parsed != null) queue.days[day] = parsed;
        }
      }
      final stored = json['milestones'];
      for (final feature in _milestones) {
        final key = 'feature_use:${feature.wire}:';
        // Older queues still contain the original milestone events.
        if ((stored is List && stored.contains(feature.wire)) || queue.days.values.any((d) => d.events.containsKey(key))) {
          queue._seen.add(feature);
        }
      }
      // Keep only the newest maxDays days if a corrupt/old file carries more.
      final keys = queue.days.keys.toList()..sort();
      while (keys.length > maxDays) {
        queue.days.remove(keys.removeAt(0));
      }
    } catch (_) {
      return InsightsQueue();
    }
    return queue;
  }

  static String _dayOffset(String day, int delta) {
    final date = DateTime.parse('${day}T00:00:00Z').add(Duration(days: delta));
    return '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }
}

/// UTC calendar day (`YYYY-MM-DD`), the only day format Insights uses.
String insightsUtcDay(DateTime now) {
  final utc = now.toUtc();
  return '${utc.year.toString().padLeft(4, '0')}-${utc.month.toString().padLeft(2, '0')}-${utc.day.toString().padLeft(2, '0')}';
}
