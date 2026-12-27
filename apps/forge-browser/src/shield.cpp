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

  // Never send Chromium variation/cohort identifiers.
  info.setHttpHeader("X-Client-Data", {});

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

void PageInterceptor::interceptRequest(QWebEngineUrlRequestInfo& info) {
  using Info = QWebEngineUrlRequestInfo;
  const QUrl url = info.requestUrl();
  const QString scheme = url.scheme();
  if (info.resourceType() != Info::ResourceTypeMainFrame ||
      (scheme != "http" && scheme != "https")) {
    return;
  }
  Policy* policy = Policy::instance();
  QUrl to = url;
  if (scheme == "http" && !urls::isLocalHost(url.host()) &&
      url.host().toLower() != http_host_ &&
      policy->on(Shield::Https, url.host(), private_)) {
    to.setScheme("https");
    if (to.port() == 80) to.setPort(-1);
    policy->noteUpgrade(to, url);
  }
  if (info.requestMethod() == "GET" && policy->get(Policy::StripTracking)) {
    to = urls::stripTracking(to);
  }
  if (to != url) info.redirect(to);
}
