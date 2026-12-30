// The languages words are checked in: the dictionaries installed here, and
// the one new documents are written in.
import 'dart:io';

/// Where the boxed engine finds spelling dictionaries (the box has /usr only).
const _folders = ['/usr/share/hunspell', '/usr/share/myspell/dicts'];

/// The installed dictionaries, as "en-GB".
List<String> dictionaries([List<String> folders = _folders]) {
  final out = <String>{};
  for (final folder in folders) {
    final dir = Directory(folder);
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync()) {
      final m = RegExp(r'/([a-z]{2,3})_([A-Z]{2})\.dic$').firstMatch(f.path);
      if (m != null) out.add('${m[1]}-${m[2]}');
    }
  }
  return out.toList()..sort();
}

/// The session's language, "en-IN"; US English when it names none.
String systemLanguage([Map<String, String>? environment]) {
  final e = environment ?? Platform.environment;
  for (final name in ['LC_ALL', 'LC_MESSAGES', 'LANG']) {
    final m = RegExp(r'^([a-z]{2,3})_([A-Z]{2})').firstMatch(e[name] ?? '');
    if (m != null) return '${m[1]}-${m[2]}';
  }
  return 'en-US';
}

/// The one new documents get: the system's if it has a dictionary, else the
/// nearest there is (British spelling for the countries that write it), else
/// the system's still.
String preferredLanguage({String? system, List<String>? installed}) {
  final want = system ?? systemLanguage(), have = installed ?? dictionaries();
  if (have.contains(want)) return want;
  final [language, country] = want.split('-');
  final near = [
    if (language == 'en' && const {'IN', 'AU', 'NZ', 'IE', 'ZA', 'SG', 'HK', 'PK', 'NG', 'KE'}.contains(country)) 'en-GB',
    '$language-${language.toUpperCase()}',
    if (language == 'en') 'en-US',
    ...have.where((d) => d.startsWith('$language-')),
  ];
  return near.where(have.contains).firstOrNull ?? want;
}

const _languages = {
  'en': 'English', 'de': 'German', 'fr': 'French', 'es': 'Spanish', 'it': 'Italian', 'pt': 'Portuguese', 'nl': 'Dutch',
  'sv': 'Swedish', 'da': 'Danish', 'nb': 'Norwegian', 'pl': 'Polish', 'ru': 'Russian', 'hi': 'Hindi', 'ml': 'Malayalam',
  'ta': 'Tamil', 'te': 'Telugu', 'kn': 'Kannada', 'bn': 'Bengali', 'mr': 'Marathi', 'ar': 'Arabic', 'ja': 'Japanese',
  'zh': 'Chinese', 'ko': 'Korean', 'tr': 'Turkish', 'el': 'Greek', 'cs': 'Czech', 'fi': 'Finnish', 'uk': 'Ukrainian',
};
const _countries = {
  'US': 'United States', 'GB': 'United Kingdom', 'IN': 'India', 'AU': 'Australia', 'CA': 'Canada', 'NZ': 'New Zealand',
  'IE': 'Ireland', 'ZA': 'South Africa', 'DE': 'Germany', 'AT': 'Austria', 'CH': 'Switzerland', 'FR': 'France',
  'ES': 'Spain', 'MX': 'Mexico', 'IT': 'Italy', 'PT': 'Portugal', 'BR': 'Brazil', 'NL': 'Netherlands',
};

/// "English (United Kingdom)".
String languageName(String tag) {
  final [language, ...rest] = tag.split('-');
  final name = _languages[language] ?? language;
  return rest.isEmpty || rest.first.isEmpty ? name : '$name (${_countries[rest.first] ?? rest.first})';
}
