#include "policy.h"

#include <QSettings>
#include <QWebEngineGlobalSettings>

#include "urls.h"

namespace {

struct Key {
  const char* name;
  bool fallback;
};
constexpr Key kSettings[Policy::SettingCount] = {
    {"privacy/httpsOnly", true},       {"privacy/blockThirdPartyCookies", true},
    {"privacy/fingerprint", true},     {"privacy/stripTracking", true},
    {"privacy/gpc", true},             {"privacy/blockMalicious", true},
    {"privacy/clearOnExit", false},
};
constexpr const char* kShields[3] = {"shields/cookiesOff", "shields/httpsOff",
                                     "shields/fingerprintOff"};
constexpr Policy::Setting kGlobal[3] = {Policy::BlockThirdPartyCookies,
                                        Policy::HttpsOnly, Policy::Fingerprint};

}  // namespace

Policy* Policy::instance() {
  static Policy* policy = new Policy;
  return policy;
}

Policy::Policy() {
  QSettings s;
  for (int i = 0; i < SettingCount; i++) {
    flags_[i] = s.value(kSettings[i].name, kSettings[i].fallback).toBool();
  }
  for (int i = 0; i < 3; i++) {
    const QStringList list = s.value(kShields[i]).toStringList();
    saved_off_[i] = off_[i] = QSet<QString>(list.begin(), list.end());
  }
}

bool Policy::get(Setting s) const {
  std::lock_guard lock(mutex_);
  return flags_[s];
}

void Policy::set(Setting s, bool on) {
  {
    std::lock_guard lock(mutex_);
    flags_[s] = on;
  }
  QSettings().setValue(kSettings[s].name, on);
  emit changed();
}

bool Policy::on(Shield shield, const QString& host, bool privately) const {
  const int i = static_cast<int>(shield);
  std::lock_guard lock(mutex_);
  if (!flags_[kGlobal[i]]) return false;
  const QString site = urls::registrableDomain(host);
  if (privately && private_[i].contains(site)) return private_[i].value(site);
  return !off_[i].contains(site);
}

void Policy::setSite(Shield shield, const QString& host, bool protect,
                     bool persist) {
  const int i = static_cast<int>(shield);
  const QString site = urls::registrableDomain(host);
  QStringList saved;
  {
    std::lock_guard lock(mutex_);
    protect ? (void)off_[i].remove(site) : (void)off_[i].insert(site);
    if (persist) {
      protect ? (void)saved_off_[i].remove(site) : (void)saved_off_[i].insert(site);
    }
    saved = QStringList(saved_off_[i].begin(), saved_off_[i].end());
  }
  if (persist) QSettings().setValue(kShields[i], saved);
  emit changed();
}

void Policy::setPrivateSite(Shield shield, const QString& host, bool protect) {
  {
    std::lock_guard lock(mutex_);
    private_[static_cast<int>(shield)].insert(urls::registrableDomain(host), protect);
  }
  emit changed();
}

QStringList Policy::exempt(Shield shield, bool privately) const {
  const int i = static_cast<int>(shield);
  std::lock_guard lock(mutex_);
  QSet<QString> out = off_[i];
  if (privately) {
    for (auto it = private_[i].begin(); it != private_[i].end(); ++it) {
      it.value() ? (void)out.remove(it.key()) : (void)out.insert(it.key());
    }
  }
  return QStringList(out.begin(), out.end());
}

void Policy::forgetPrivate() {
  std::lock_guard lock(mutex_);
  for (auto& choices : private_) choices.clear();
}

void Policy::noteUpgrade(const QUrl& https, const QUrl& http) {
  std::lock_guard lock(mutex_);
  if (upgrades_.size() > 500) upgrades_.clear();
  upgrades_.insert(https.host().toLower(), http);
}

QUrl Policy::upgradedFrom(const QUrl& https) const {
  if (https.scheme() != "https") return {};
  std::lock_guard lock(mutex_);
  return upgrades_.value(https.host().toLower());
}

void Policy::forgetUpgrade(const QString& host) {
  std::lock_guard lock(mutex_);
  upgrades_.remove(host.toLower());
}

void Policy::noteBadCertificate(const QString& host) {
  std::lock_guard lock(mutex_);
  bad_cert_.insert(host.toLower());
}

bool Policy::badCertificate(const QString& host) const {
  std::lock_guard lock(mutex_);
  return bad_cert_.contains(host.toLower());
}

QString Policy::dnsMode() const {
  return QSettings().value("privacy/dnsMode", "system").toString();
}

QString Policy::dnsTemplate() const {
  return QSettings().value("privacy/dnsTemplate").toString();
}

bool Policy::setDns(const QString& mode, const QString& templ) {
  const QString oldMode = dnsMode(), oldTemplate = dnsTemplate();
  QSettings s;
  s.setValue("privacy/dnsMode", mode);
  s.setValue("privacy/dnsTemplate", templ);
  if (applyDns()) return true;
  s.setValue("privacy/dnsMode", oldMode);
  s.setValue("privacy/dnsTemplate", oldTemplate);
  return false;
}

bool Policy::applyDns() const {
  using namespace QWebEngineGlobalSettings;
  const QString mode = dnsMode();
  if (mode == "custom" || mode == "fallback") {
    if (!dnsTemplate().startsWith("https://")) return false;
    return setDnsMode({mode == "custom" ? SecureDnsMode::SecureOnly
                                        : SecureDnsMode::SecureWithFallback,
                       {dnsTemplate()}});
  }
  // Qt offers no encrypted mode without naming a server, and we don't pick one.
  return setDnsMode({SecureDnsMode::SystemOnly, {}});
}
