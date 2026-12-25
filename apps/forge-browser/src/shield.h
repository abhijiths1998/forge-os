// Request rules. The profile's interceptor: malicious-site blocking, referrers,
// Sec-GPC and the ad blocker. Each page's: HTTPS upgrades and tracking
// parameters, so that "continue over HTTP" holds for that page alone.
#pragma once

#include <QString>
#include <QWebEngineUrlRequestInterceptor>

namespace adblock {
class Blocker;
}
class SafetyList;

class ShieldInterceptor : public QWebEngineUrlRequestInterceptor {
  Q_OBJECT
 public:
  ShieldInterceptor(adblock::Blocker* blocker, SafetyList* safety, bool privately,
                    QObject* parent);
  void interceptRequest(QWebEngineUrlRequestInfo& info) override;

 private:
  adblock::Blocker* blocker_;
  SafetyList* safety_;
  bool private_;
};

class PageInterceptor : public QWebEngineUrlRequestInterceptor {
  Q_OBJECT
 public:
  PageInterceptor(bool privately, QObject* parent);
  void interceptRequest(QWebEngineUrlRequestInfo& info) override;

  // The host the user chose to visit without HTTPS in this page, else empty.
  QString httpHost() const { return http_host_; }
  void allowHttp(const QString& host) { http_host_ = host.toLower(); }

 private:
  bool private_;
  QString http_host_;
};
