#include "urls.h"

#include <QHostAddress>
#include <QStringList>
#include <QTextDocument>

#include <libpsl.h>
#include <unicode/uspoof.h>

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
  static const QString lookalikes = QString::fromUtf8(
      "аеорсухѕіјԛԝһӏЬьпгкмтвнαορνικυτօոսհզգցյո"
      "ыԁԍюԗъҽѵѡ");
  bool any = false;
  for (const QChar c : label) {
    if (!c.isLetter()) continue;
    if (!lookalikes.contains(c)) return false;
    any = true;
  }
  return any;
}

// The top-level domains where a label all in one of those scripts is ordinary.
bool scriptBelongs(QChar::Script script, const QString& tld) {
  for (const QChar c : tld) {
    if (c.unicode() >= 0x80) return c.script() == script;
  }
  static const QStringList cyrillic = {"ru", "su", "by", "ua", "bg", "rs",
                                       "kz", "mk", "mn", "kg", "tj", "uz"};
  if (script == QChar::Script_Cyrillic) return cyrillic.contains(tld);
  if (script == QChar::Script_Greek) return tld == "gr" || tld == "cy";
  return script == QChar::Script_Armenian && tld == "am";
}

// UTS 39 as Chromium applies it: only characters recommended for identifiers
// (so no Lisu, Coptic, Cherokee or the old Komi letters), and no mixing of
// scripts beyond the East Asian combinations.
bool identifierProfile(const QString& label) {
  static const USpoofChecker* checker = [] {
    UErrorCode status = U_ZERO_ERROR;
    USpoofChecker* c = uspoof_open(&status);
    uspoof_setRestrictionLevel(c, USPOOF_HIGHLY_RESTRICTIVE);
    uspoof_setChecks(c, USPOOF_RESTRICTION_LEVEL | USPOOF_INVISIBLE | USPOOF_MIXED_NUMBERS |
                            USPOOF_CHAR_LIMIT,
                     &status);
    USet* allowed = uset_cloneAsThawed(uspoof_getRecommendedSet(&status));
    uset_addAll(allowed, uspoof_getInclusionSet(&status));
    uspoof_setAllowedChars(c, allowed, &status);
    uset_close(allowed);
    return U_SUCCESS(status) ? c : nullptr;
  }();
  UErrorCode status = U_ZERO_ERROR;
  // No checker: punycode for everything, not Unicode for everything.
  return checker &&
         uspoof_check(checker, reinterpret_cast<const UChar*>(label.utf16()), label.size(),
                      nullptr, &status) == 0 &&
         U_SUCCESS(status);
}

// Katakana that pass for slashes, dashes and dots among Latin letters.
bool kanaAmongLatin(const QString& label) {
  static const QString marks = QString::fromUtf8("ノンソゾー・ヽヾ");
  auto latin = [](QChar c) {
    return c.unicode() < 0x80 || c.script() == QChar::Script_Latin;
  };
  bool only = true;
  for (qsizetype i = 0; i < label.size(); i++) {
    if (!marks.contains(label[i])) {
      only = false;
      continue;
    }
    if ((i > 0 && latin(label[i - 1])) || (i + 1 < label.size() && latin(label[i + 1]))) {
      return true;
    }
  }
  return only;
}

// Accents or dots that leave a well-known name readable: "ạpple".
bool dressedUp(const QString& label) {
  static const QStringList names = {
      "adobe",     "amazon",    "anthropic", "apple",     "binance",    "bitbucket",
      "chase",     "citibank",  "claude",    "cloudflare", "coinbase",  "discord",
      "dropbox",   "ebay",      "facebook",  "firefox",   "flipkart",   "github",
      "gitlab",    "gmail",     "google",    "hdfcbank",  "hsbc",       "icicibank",
      "icloud",    "instagram", "kraken",    "linkedin",  "metamask",   "microsoft",
      "mozilla",   "netflix",   "openai",    "outlook",   "paypal",     "paytm",
      "proton",    "reddit",    "revolut",   "signal",    "slack",      "spotify",
      "steam",     "stripe",    "telegram",  "tiktok",    "twitch",     "twitter",
      "venmo",     "wellsfargo", "whatsapp", "wikipedia", "yahoo",      "youtube"};
  QString plain;
  for (const QChar c : label.normalized(QString::NormalizationForm_D)) {
    if (c.isMark()) continue;
    // Letters with a stroke don't decompose.
    const int stroked = QString::fromUtf8("đłøħŧ").indexOf(c);
    plain += stroked < 0 ? c : QChar("dloht"[stroked]);
  }
  if (plain == label) return false;
  for (const QString& part : plain.split('-')) {
    if (names.contains(part)) return true;
  }
  return false;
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

bool safeLabel(const QString& label, const QString& tld) {
  if (!identifierProfile(label) || kanaAmongLatin(label) || dressedUp(label)) return false;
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
  // Latin with accents passes; other scripts must not imitate Latin, except
  // under their own top-level domains.
  return !looksLatin(label) || scriptBelongs(script, tld);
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

QString tooltip(const QString& text) {
  return text.isEmpty() ? text : Qt::convertFromPlainText(visible(text), Qt::WhiteSpaceNormal);
}

QString displayHost(const QString& host) {
  QStringList out;
  const QString ace = QString::fromLatin1(QUrl::toAce(host, QUrl::IgnoreIDNWhitelist));
  const QStringList labels = (ace.isEmpty() ? host : ace).toLower().split('.');
  // Decodes one label: fromAce only does so under a listed TLD.
  auto decode = [](const QString& label) {
    return QUrl::fromAce((label + ".com").toLatin1()).section('.', 0, 0);
  };
  // The last one, past a trailing dot.
  QString tld = labels.value(labels.size() - (labels.last().isEmpty() ? 2 : 1));
  if (tld.startsWith("xn--")) tld = decode(tld);
  for (const QString& label : labels) {
    if (!label.startsWith("xn--")) {
      out << label;
      continue;
    }
    const QString u = decode(label);
    out << (safeLabel(u, tld) ? u : label);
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
