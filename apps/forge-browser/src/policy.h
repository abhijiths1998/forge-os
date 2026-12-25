// Privacy and security choices: the global defaults and each site's shields.
// Read from the UI thread and WebEngine's IO thread, so it locks.
#pragma once

#include <QHash>
#include <QObject>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QUrl>

#include <mutex>

enum class Shield { ThirdPartyCookies, Https, Fingerprint };

class Policy : public QObject {
  Q_OBJECT
 public:
  enum Setting {
    HttpsOnly,
    BlockThirdPartyCookies,
    Fingerprint,
    StripTracking,
    SendGpc,
    BlockMalicious,
    ClearOnExit,
    SettingCount,
  };

  static Policy* instance();

  bool get(Setting s) const;
  void set(Setting s, bool on);

  // Is the protection on for this site (global default and site shield)?
  bool on(Shield shield, const QString& host, bool privately = false) const;
  // The site's own switch; `persist` false: for this run only.
  void setSite(Shield shield, const QString& host, bool protect, bool persist);
  // A private window's choice is its own: not saved, not seen by other
  // windows, gone with the last private window.
  void setPrivateSite(Shield shield, const QString& host, bool protect);
  void forgetPrivate();
  // Sites with `shield` turned off, as normal or private windows see them.
  QStringList exempt(Shield shield, bool privately) const;

  // HTTPS upgrades made, so a failure can offer the way back.
  void noteUpgrade(const QUrl& https, const QUrl& http);
  QUrl upgradedFrom(const QUrl& https) const;
  // It loaded, or https was asked for outright: no way back to offer.
  void forgetUpgrade(const QString& host);
  // Certificate errors the user clicked through: not "Secure" any more.
  void noteBadCertificate(const QString& host);
  bool badCertificate(const QString& host) const;

  // Secure DNS: "system" (default), or the user's DoH template, "fallback"
  // (system resolver if it fails) or "custom" (only that server).
  QString dnsMode() const;
  QString dnsTemplate() const;
  bool setDns(const QString& mode, const QString& templ);
  bool applyDns() const;

 signals:
  void changed();

 private:
  Policy();

  mutable std::mutex mutex_;
  bool flags_[SettingCount];
  QSet<QString> off_[3];
  QSet<QString> saved_off_[3];
  QHash<QString, bool> private_[3];  // site -> protect
  QSet<QString> bad_cert_;
  QHash<QString, QUrl> upgrades_;
};
