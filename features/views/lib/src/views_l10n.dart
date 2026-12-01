import 'package:flutter/widgets.dart';

import '../generated/l10n/views_localizations.dart';

/// The views copy in [localeName], outside a widget tree: the exact locale
/// when supported, else its language, else English.
ViewsLocalizations viewsCopy(String localeName) {
  final tag = localeName.replaceAll('_', '-').toLowerCase();
  const supported = ViewsLocalizations.supportedLocales;
  for (final locale in supported) {
    if (locale.toLanguageTag().toLowerCase() == tag) {
      return lookupViewsLocalizations(locale);
    }
  }
  final language = Locale(tag.split('-').first);
  return lookupViewsLocalizations(
    supported.contains(language) ? language : const Locale('en'),
  );
}
