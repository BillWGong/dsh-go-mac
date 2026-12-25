// The one import for UI text: `import '../../l10n/l10n.dart';`
//
//  - In widgets: `context.l10n.chatComposerHint`.
//  - Without a BuildContext (state, services, error mapping): `appL10n.xxx`,
//    which always follows the language the app is showing.
//
// Strings live in lib/l10n/parts/<area>_{zh,en}.arb; tool/l10n_merge.py
// merges them and regenerates lib/l10n/gen/.

import 'package:flutter/foundation.dart' show SynchronousFuture, defaultTargetPlatform, kIsWeb;
import 'package:flutter/widgets.dart';

import '../macos/mac_localizations.dart';
import 'gen/app_localizations.dart';

export 'gen/app_localizations.dart';

/// Some things are called something else on iOS: 「文件」, not 「下载」.
bool get wordsForIos => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// The language the app shows: what [AppLocale.resolve] picked from the
/// user's choice and the system languages.
abstract final class AppLocale {
  static const zhCN = Locale('zh', 'CN');
  static const en = Locale('en');
  static const ja = Locale('ja');
  static const ru = Locale('ru');
  static const es = Locale('es');
  static const ko = Locale('ko');

  /// Canonical list of all locales the app knows.
  // The Mac port ships zh/en only; the other catalogs are not generated.
  static const all = [zhCN, en];

  /// Locales MaterialApp offers: generated [L10n] catalogs mapped cleanly so
  /// `zh` keeps `zh_CN` (keeping CJK glyphs Chinese on non-Chinese systems,
  /// typography.dart「汉字字形」) and newly generated catalogs join automatically.
  static final List<Locale> supported = List<Locale>.unmodifiable([
    for (final l in all)
      if (L10n.delegate.isSupported(l)) l,
  ]);

  static Locale _locale = zhCN;
  static L10n _l10n = l10nFor(zhCN);

  /// The generated catalog, or the Mac wording on macOS (see lib/macos/mac_localizations.dart).
  static L10n l10nFor(Locale locale) {
    if (macTextActive) {
      return locale.languageCode == 'en' ? MacL10nEn() : MacL10nZh();
    }
    return lookupL10n(locale);
  }

  /// The locale in use (zh_CN until the app resolves one; tests keep it).
  static Locale get current => _locale;

  static bool get isChinese => _locale.languageCode == 'zh';

  static bool get isEnglish => _locale.languageCode == 'en';

  /// True when bilingual-only (zh/en) content should fall back to English.
  static bool get usesEnglishFallback => !isChinese;

  static L10n get l10n => _l10n;

  // DSH Go Mac ships Simplified Chinese and English only; other system
  // languages fall back to English rather than to an untranslated catalog.
  static Locale? _match(Locale locale) => switch (locale.languageCode) {
    'zh' => zhCN,
    'en' => en,
    _ => null,
  };

  /// Maps [locale] to one of [all] (falling back to [en] for unsupported languages).
  static Locale canonicalize(Locale locale) => _match(locale) ?? en;

  /// Locale handed to [MaterialApp] / [lookupL10n]: [locale] when [L10n] ships
  /// a catalog for it, else English (never Chinese for non-Chinese locales).
  static Locale delegateLocale(Locale locale) {
    final next = canonicalize(locale);
    if (L10n.delegate.isSupported(next)) return next;
    return next.languageCode == 'zh' ? zhCN : en;
  }

  /// Looks up [L10n] for [locale], falling back to English if its catalog is
  /// not generated yet.
  static L10n lookup(Locale locale) => lookupL10n(delegateLocale(locale));

  /// Explicit CJK glyph locale for [ThemeData]: pins Japanese and Korean glyphs
  /// to their own shapes, keeps Chinese content legible in English UI, and lets
  /// Chinese / Russian / Spanish follow the active MaterialApp locale.
  static Locale? glyphLocaleFor(Locale locale) => switch (locale.languageCode) {
    'ja' => const Locale('ja', 'JP'),
    'ko' => const Locale('ko', 'KR'),
    'en' => zhCN,
    _ => null,
  };

  /// Switches [appL10n] to [locale].
  static void use(Locale locale) {
    final next = canonicalize(locale);
    if (next == _locale) return;
    _locale = next;
    _l10n = l10nFor(next);
  }

  /// Picks the first matching locale from [chosen] or [system].
  /// Empty [system] keeps [zhCN]; unsupported system languages fall back to [en].
  static Locale resolve(Locale? chosen, List<Locale>? system) {
    if (chosen != null) return canonicalize(chosen);
    for (final l in system ?? const <Locale>[]) {
      if (_match(l) case final matched?) return matched;
    }
    return (system == null || system.isEmpty) ? zhCN : en;
  }
}

/// `Localizations` delegate like the generated [L10n.delegate], except that it
/// returns the Mac wording on macOS. Tests and other platforms are unaffected.
class AppL10nDelegate extends LocalizationsDelegate<L10n> {
  const AppL10nDelegate();

  @override
  bool isSupported(Locale locale) => L10n.delegate.isSupported(locale);

  @override
  Future<L10n> load(Locale locale) => SynchronousFuture<L10n>(AppLocale.l10nFor(locale));

  @override
  bool shouldReload(AppL10nDelegate old) => false;
}

/// UI text for code without a BuildContext. Follows the app language.
L10n get appL10n => AppLocale.l10n;

extension L10nContext on BuildContext {
  /// UI text in the app language. Falls back to [appL10n] where the tree has
  /// no L10n delegate (bare MaterialApps in tests).
  L10n get l10n => Localizations.of<L10n>(this, L10n) ?? AppLocale.l10n;
}

extension L10nFormat on L10n {
  /// 「3月5日」/「Mar 5」.
  String monthDay(DateTime d) => commonMonthDay('${d.month}', d.day);
}
