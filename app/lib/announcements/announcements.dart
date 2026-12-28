// DSH Go Mac — official announcements (model + validation).
//
// The feed is a static JSON document maintained in this repository
// (`docs/announcements/announcements.json`, served at
// https://dsh.billw.top/announcements/announcements.json). Everything here is
// pure data: no scripts, no remote code, no device identifiers. Invalid items
// are dropped instead of crashing the app, and every field has a hard limit.

import '../update/version.dart';

/// Supported announcement types.
enum AnnouncementType {
  general,
  important,
  update,
  maintenance,
  festival;

  static AnnouncementType parse(Object? wire) => switch (wire) {
    'important' => AnnouncementType.important,
    'update' => AnnouncementType.update,
    'maintenance' => AnnouncementType.maintenance,
    'festival' => AnnouncementType.festival,
    _ => AnnouncementType.general,
  };
}

/// How much attention an announcement deserves.
enum AnnouncementLevel {
  low,
  normal,
  high;

  static AnnouncementLevel parse(Object? wire) => switch (wire) {
    'low' => AnnouncementLevel.low,
    'high' => AnnouncementLevel.high,
    _ => AnnouncementLevel.normal,
  };
}

/// Optional action button: a label per language and an https link.
class AnnouncementAction {
  const AnnouncementAction({required this.zh, required this.en, required this.url});

  final String zh;
  final String en;
  final Uri url;

  String labelFor({required bool english}) => english ? en : zh;
}

/// One validated announcement.
class Announcement {
  const Announcement({
    required this.id,
    required this.revision,
    required this.titleZh,
    required this.titleEn,
    required this.bodyZh,
    required this.bodyEn,
    required this.publishedAt,
    required this.startsAt,
    required this.expiresAt,
    required this.minVersion,
    required this.maxVersion,
    required this.platforms,
    required this.type,
    required this.level,
    required this.dismissible,
    required this.action,
  });

  static const int maxTitle = 80;
  static const int maxBody = 2400;
  static const int maxActionLabel = 32;
  static const int maxItems = 50;
  static const Set<String> knownPlatforms = {'macos', 'windows', 'linux', 'android', 'ios', 'all'};

  final String id;
  final int revision;
  final String titleZh;
  final String titleEn;
  final String bodyZh;
  final String bodyEn;

  /// When the announcement was written (shown in the list).
  final DateTime publishedAt;

  /// Optional display window (UTC). Null means open on that side.
  final DateTime? startsAt;
  final DateTime? expiresAt;

  /// Optional inclusive version range.
  final AppVersion? minVersion;
  final AppVersion? maxVersion;

  /// Target platforms (`macos`, … or `all`).
  final Set<String> platforms;
  final AnnouncementType type;
  final AnnouncementLevel level;

  /// False: the popup offers only "知道了" (still closable); no "不再提醒".
  final bool dismissible;
  final AnnouncementAction? action;

  String titleFor({required bool english}) => english ? titleEn : titleZh;
  String bodyFor({required bool english}) => english ? bodyEn : bodyZh;

  /// Important announcements open a dialog once per revision; everything else
  /// stays non-blocking (unread badge + 公告中心).
  bool get wantsPopup => type == AnnouncementType.important || level == AnnouncementLevel.high;

  /// Within the display window, target platform and version range.
  bool appliesTo({required DateTime now, required AppVersion version, String platform = 'macos'}) {
    final t = now.toUtc();
    if (publishedAt.isAfter(t)) return false;
    final from = startsAt;
    if (from != null && t.isBefore(from)) return false;
    final until = expiresAt;
    if (until != null && !t.isBefore(until)) return false;
    if (!platforms.contains('all') && !platforms.contains(platform)) return false;
    final min = minVersion;
    if (min != null && version.compareTo(min) < 0) return false;
    final max = maxVersion;
    if (max != null && version.compareTo(max) > 0) return false;
    return true;
  }

  /// Parses one entry; null when the entry is not safe to show.
  static Announcement? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || !RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$').hasMatch(id)) return null;
    final revision = raw['revision'];
    if (revision is! int || revision < 1 || revision > 100000) return null;
    final title = _localized(raw['title'], maxTitle);
    if (title == null) return null;
    final body = _localized(raw['body'], maxBody);
    if (body == null) return null;
    final publishedAt = _time(raw['publishedAt']);
    if (publishedAt == null) return null;
    final startsAt = raw['startsAt'] == null ? null : _time(raw['startsAt']);
    if (raw['startsAt'] != null && startsAt == null) return null;
    final expiresAt = raw['expiresAt'] == null ? null : _time(raw['expiresAt']);
    if (raw['expiresAt'] != null && expiresAt == null) return null;
    if (startsAt != null && expiresAt != null && !expiresAt.isAfter(startsAt)) return null;
    final minVersion = _version(raw['minVersion']);
    if (raw['minVersion'] != null && minVersion == null) return null;
    final maxVersion = _version(raw['maxVersion']);
    if (raw['maxVersion'] != null && maxVersion == null) return null;
    if (minVersion != null && maxVersion != null && minVersion.compareTo(maxVersion) > 0) return null;
    final Set<String> platforms;
    final rawPlatforms = raw['platforms'];
    if (rawPlatforms == null) {
      platforms = const {'macos'};
    } else if (rawPlatforms is List && rawPlatforms.isNotEmpty && rawPlatforms.every((p) => p is String && knownPlatforms.contains(p))) {
      platforms = {for (final p in rawPlatforms) p as String};
    } else {
      return null;
    }
    final dismissible = raw['dismissible'] is bool ? raw['dismissible'] as bool : true;
    return Announcement(
      id: id,
      revision: revision,
      titleZh: title.$1,
      titleEn: title.$2,
      bodyZh: body.$1,
      bodyEn: body.$2,
      publishedAt: publishedAt,
      startsAt: startsAt,
      expiresAt: expiresAt,
      minVersion: minVersion,
      maxVersion: maxVersion,
      platforms: platforms,
      type: AnnouncementType.parse(raw['type']),
      level: AnnouncementLevel.parse(raw['level']),
      dismissible: dismissible,
      action: _action(raw['action']),
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'revision': revision,
    'title': {'zh': titleZh, 'en': titleEn},
    'body': {'zh': bodyZh, 'en': bodyEn},
    'publishedAt': publishedAt.toIso8601String(),
    if (startsAt != null) 'startsAt': startsAt!.toIso8601String(),
    if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
    if (minVersion != null) 'minVersion': minVersion!.name,
    if (maxVersion != null) 'maxVersion': maxVersion!.name,
    'platforms': platforms.toList()..sort(),
    'type': type.name,
    'level': level.name,
    'dismissible': dismissible,
    if (action != null) 'action': {'zh': action!.zh, 'en': action!.en, 'url': action!.url.toString()},
  };

  static (String, String)? _localized(Object? raw, int maxLength) {
    if (raw is! Map) return null;
    final zh = raw['zh'];
    final en = raw['en'];
    final z = zh is String ? zh.trim() : '';
    final e = en is String ? en.trim() : '';
    if (z.isEmpty && e.isEmpty) return null;
    final zhText = z.isEmpty ? e : z;
    final enText = e.isEmpty ? z : e;
    if (zhText.length > maxLength || enText.length > maxLength) return null;
    return (zhText, enText);
  }

  static DateTime? _time(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    return DateTime.tryParse(raw.trim())?.toUtc();
  }

  static AppVersion? _version(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    return AppVersion.tryParse(raw.trim());
  }

  static AnnouncementAction? _action(Object? raw) {
    if (raw is! Map) return null;
    final label = _localized(raw['zh'] == null && raw['en'] == null ? null : {'zh': raw['zh'], 'en': raw['en']}, maxActionLabel);
    if (label == null) return null;
    final url = raw['url'];
    if (url is! String) return null;
    final uri = Uri.tryParse(url.trim());
    // Only plain https links: no scripts, no custom schemes, no plain http.
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
    return AnnouncementAction(zh: label.$1, en: label.$2, url: uri);
  }
}

/// Reads the feed document (`{"schema": 1, "announcements": [...]}`).
/// Throws [FormatException] when the document itself is not usable; invalid
/// entries inside are skipped. Duplicate ids keep the highest revision.
List<Announcement> parseAnnouncementFeed(Object? json) {
  if (json is! Map) throw const FormatException('announcement feed is not an object');
  final schema = json['schema'];
  if (schema is! num || schema.toInt() != 1) throw FormatException('unsupported announcement feed schema: $schema');
  final raw = json['announcements'];
  if (raw is! List) throw const FormatException('announcement feed has no announcements list');
  final byId = <String, Announcement>{};
  for (final entry in raw.take(Announcement.maxItems * 2)) {
    final parsed = Announcement.tryParse(entry);
    if (parsed == null) continue;
    final existing = byId[parsed.id];
    if (existing == null || parsed.revision > existing.revision) byId[parsed.id] = parsed;
  }
  final items = byId.values.toList()..sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
  return items.length > Announcement.maxItems ? items.sublist(0, Announcement.maxItems) : items;
}

/// The version the announcement feed is evaluated against.
AppVersion announcementAppVersion(String version) => AppVersion.tryParse(version) ?? const AppVersion(2, 4, 0);
