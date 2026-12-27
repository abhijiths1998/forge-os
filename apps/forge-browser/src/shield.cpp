#include "shield.h"

#include <QWebEngineUrlRequestInfo>

#include "adblock.h"
#include "policy.h"
#include "safety.h"
#include "urls.h"

ShieldInterceptor::ShieldInterceptor(adblock::Blocker* blocker, SafetyList* safety,
                                     bool privately, QObject* parent)
    : QWebEngineUrlRequestInterceptor(parent),
      blocker_(blocker),
      safety_(safety),
      private_(privately) {}

void ShieldInterceptor::interceptRequest(QWebEngineUrlRequestInfo& info) {
  const QUrl url = info.requestUrl();
  const QString scheme = url.scheme();
  const bool http = scheme == "http" || scheme == "https";
  if (!http && scheme != "ws" && scheme != "wss") return;
  Policy* policy = Policy::instance();

  if (policy->get(Policy::BlockMalicious) && safety_->isMalicious(url)) {
    info.block(true);
    return;
  }

  // Block hyperlink/beacon pings at the request layer as well as via flags.
  if (info.resourceType() == QWebEngineUrlRequestInfo::ResourceTypePing) {
    info.block(true);
    return;
  }

  if (policy->get(Policy::SendGpc)) info.setHttpHeader("Sec-GPC", "1");

  // Cross-site requests learn the origin they came from, not the page.
  const QByteArray referer = info.httpHeaders().value("Referer");
  if (!referer.isEmpty()) {
    const QUrl from = QUrl::fromEncoded(referer);
    if (urls::registrableDomain(from.host()) != urls::registrableDomain(url.host())) {
      info.setHttpHeader("Referer",
                         from.adjusted(QUrl::RemovePath | QUrl::RemoveQuery |
                                       QUrl::RemoveFragment | QUrl::RemoveUserInfo)
                                 .toEncoded() + '/');
    }
  }

  blocker_->filter(info, private_);
}

PageInterceptor::PageInterceptor(bool privately, QObject* parent)
    : QWebEngineUrlRequestInterceptor(parent), private_(privately) {}

bool PageInterceptor::needsHttps(const QUrl& url) const {
  return url.scheme() == "http" && !urls::isLocalHost(url.host()) &&
         url.host().toLower() != http_host_ &&
         Policy::instance()->on(Shield::Https, url.host(), private_);
}

QUrl PageInterceptor::upgrade(const QUrl& http) {
  QUrl to = http;
  to.setScheme("https");
  if (to.port() == 80) to.setPort(-1);
  if (upgrades_.size() > 100) upgrades_.clear();
  upgrades_.insert(to.host().toLower(), http);
  return to;
}

QUrl PageInterceptor::upgradedFrom(const QUrl& https) const {
  return https.scheme() == "https" ? upgrades_.value(https.host().toLower()) : QUrl();
}

void PageInterceptor::interceptRequest(QWebEngineUrlRequestInfo& info) {
  using Info = QWebEngineUrlRequestInfo;
  const QUrl url = info.requestUrl();
  const QString scheme = url.scheme();
  if (info.resourceType() != Info::ResourceTypeMainFrame ||
      (scheme != "http" && scheme != "https")) {
    return;
  }
  Policy* policy = Policy::instance();
  // Never a server's redirect to plain HTTP: by now the engine has sent it, so
  // WebPage::acceptNavigationRequest stops those first.
  QUrl to = needsHttps(url) ? upgrade(url) : url;
  if (info.requestMethod() == "GET" && policy->get(Policy::StripTracking)) {
    to = urls::stripTracking(to);
  }
  if (to != url) info.redirect(to);
}
