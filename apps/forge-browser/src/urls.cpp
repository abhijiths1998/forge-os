#include "urls.h"

#include <QHostAddress>
#include <QStringList>

#include <libpsl.h>

namespace urls {

QString registrableDomain(const QString& host) {
  if (!QHostAddress(host).isNull()) return host;
  const QByteArray h = host.toLower().toUtf8();
  const char* found = psl_registrable_domain(psl_builtin(), h.constData());
  return found ? QString::fromUtf8(found) : host.toLower();
}

bool isLocalHost(const QString& host) {
  const QString h = host.toLower();
  if (h.isEmpty()) return true;
  const QHostAddress ip(h);
  if (!ip.isNull()) {
    return ip.isLoopback() || ip.isLinkLocal() || ip.isPrivateUse() ||
           ip.isUniqueLocalUnicast() || ip == QHostAddress::AnyIPv4;
  }
  if (!h.contains('.')) return true;
  for (const char* tail : {".localhost", ".local", ".lan", ".home.arpa", ".internal"}) {
    if (h.endsWith(QLatin1String(tail))) return true;
  }
  return false;
}

QUrl stripTracking(const QUrl& url) {
  if (!url.hasQuery()) return url;
  static const QStringList names = {
      "fbclid",  "gclid",   "gclsrc",    "dclid",     "gbraid",   "wbraid",
      "msclkid", "twclid",  "ttclid",    "yclid",     "igshid",   "mc_eid",
      "_hsenc",  "_hsmi",   "mkt_tok",   "oly_enc_id", "oly_anon_id",
      "vero_id", "wickedid", "srsltid",  "li_fat_id", "_openstat"};
  const QStringList parts = url.query(QUrl::FullyEncoded).split('&');
  QStringList kept;
  for (const QString& part : parts) {
    const QString name = part.section('=', 0, 0).toLower();
    if (name.startsWith("utm_") || names.contains(name)) continue;
    kept << part;
  }
  if (kept.size() == parts.size()) return url;
  QUrl out = url;
  out.setQuery(kept.isEmpty() ? QString() : kept.join('&'), QUrl::StrictMode);
  return out;
}

namespace {

// Cyrillic, Greek and Armenian letters that look like Latin ones: a label made
// only of these reads as an ASCII name (the "all-Cyrillic apple.com" trick).
bool looksLatin(const QString& label) {
  static const QString lookalikes =
      QString::fromUtf8("аеорсухѕіјԛԝһӏЬьпгкмтвнαορνικυτօոսհզգցյո");
  bool any = false;
  for (const QChar c : label) {
    if (!c.isLetter()) continue;
    if (!lookalikes.contains(c)) return false;
    any = true;
  }
  return any;
}

// The Latin letters ordinary accented names use. The rest of the script is
// mostly phonetic and historic letters that pass for ASCII ones (ɡ, ɑ, ı).
bool ordinaryLatin(uint cp) {
  if (cp == 0x131 || cp == 0x138 || cp == 0x17F) return false;  // ı ĸ ſ
  return (cp >= 0xC0 && cp <= 0x17F) ||    // Latin-1 and Extended-A
         (cp >= 0x218 && cp <= 0x21B) ||   // Romanian ș ț
         cp == 0x1A1 || cp == 0x1B0 ||     // Vietnamese ơ ư
         (cp >= 0x1E00 && cp <= 0x1EF9);   // Vietnamese and other accents
}

bool safeLabel(const QString& label) {
  QChar::Script script = QChar::Script_Unknown;
  bool east = false;
  bool mark = false;
  for (const uint cp : label.toUcs4()) {
    if (cp < 0x80) {
      if (QChar::isLetter(cp)) {
        if (script != QChar::Script_Unknown && script != QChar::Script_Latin) return false;
        script = QChar::Script_Latin;
      }
      continue;
    }
    if (!QChar::isLetterOrNumber(cp) && !QChar::isMark(cp)) return false;
    mark = mark || QChar::isMark(cp);
    const QChar::Script s = QChar::script(cp);
    if (s == QChar::Script_Latin && !ordinaryLatin(cp)) return false;
    if (s == QChar::Script_Common || s == QChar::Script_Inherited) continue;
    // Japanese and Korean mix scripts legitimately.
    if (s == QChar::Script_Han || s == QChar::Script_Hiragana ||
        s == QChar::Script_Katakana || s == QChar::Script_Hangul) {
      east = true;
      continue;
    }
    if (script != QChar::Script_Unknown && script != s) return false;
    script = s;
  }
  if (east && script != QChar::Script_Unknown && script != QChar::Script_Latin) return false;
  // Accented Latin comes precomposed: a loose mark on it is a disguise.
  if (mark && script == QChar::Script_Latin) return false;
  // Latin with accents passes; other scripts must not imitate Latin.
  return !looksLatin(label);
}

}  // namespace

QString visible(const QString& text) {
  QString out;
  for (const char32_t cp : text.toStdU32String()) {
    const auto category = QChar::category(cp);
    const bool hidden =
        category == QChar::Other_Control || category == QChar::Other_Format ||
        category == QChar::Other_Surrogate || category == QChar::Other_NotAssigned ||
        category == QChar::Separator_Line || category == QChar::Separator_Paragraph ||
        (category == QChar::Separator_Space && cp != ' ') ||
        // Letters and symbols that draw nothing; variation selectors.
        cp == 0x34F || cp == 0x115F || cp == 0x1160 || cp == 0x17B4 || cp == 0x17B5 ||
        cp == 0x2800 || cp == 0x3164 || cp == 0xFFA0 || (cp >= 0xFE00 && cp <= 0xFE0F) ||
        (cp >= 0xE0000 && cp <= 0xE0FFF);
    const QString one = QString::fromUcs4(&cp, 1);
    out += hidden ? QString::fromLatin1(one.toUtf8().toPercentEncoding()) : one;
  }
  return out;
}

QString displayHost(const QString& host) {
  QStringList out;
  const QString ace = QString::fromLatin1(QUrl::toAce(host, QUrl::IgnoreIDNWhitelist));
  for (const QString& label : (ace.isEmpty() ? host : ace).toLower().split('.')) {
    if (!label.startsWith("xn--")) {
      out << label;
      continue;
    }
    // Decode this one label: fromAce only does so under a listed TLD.
    const QString u = QUrl::fromAce((label + ".com").toLatin1()).section('.', 0, 0);
    out << (safeLabel(u) ? u : label);
  }
  return visible(out.join('.'));
}

QString displayUrl(const QUrl& url) {
  if (url.host().isEmpty()) return visible(url.toDisplayString());
  // Put a stand-in where the host goes, so QUrl can't re-decode it.
  QUrl u = url.adjusted(QUrl::RemoveUserInfo);
  u.setHost("forge-host-placeholder");
  QString text = visible(u.toDisplayString());
  QString host = displayHost(url.host());
  if (host.contains(':')) host = "[" + host + "]";
  return text.replace(text.indexOf("forge-host-placeholder"), 22, host);
}

bool allowedExternally(const QUrl& url) {
  if (!url.isValid()) return false;
  const QString s = url.scheme();
  if (s == "http" || s == "https") return !url.host().isEmpty();
  if (s == "file") return true;
  return s == "forge" && url.host() == "newtab";
}

}  // namespace urls
