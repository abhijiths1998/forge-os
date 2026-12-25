#include "webpage.h"

#include <QWebEngineProfile>
#include <QWebEngineScript>
#include <QWebEngineScriptCollection>
#include <QWebEngineView>

#include "adblock.h"
#include "app.h"
#include "interstitial.h"
#include "permissions.h"
#include "policy.h"
#include "prompts.h"
#include "safety.h"
#include "shield.h"
#include "urls.h"

namespace {

constexpr const char* kSiteScript = "forge-adblock-site";

// Everything else is another program's (mailto:, magnet:, steam:...).
bool engineScheme(const QString& s) {
  static const QStringList own = {"http", "https", "file", "forge", "about",
                                  "data", "blob", "chrome", "chrome-error",
                                  "devtools", "view-source", "qrc", "javascript",
                                  "chrome-extension"};
  return own.contains(s);
}

}  // namespace

WebPage::WebPage(App* app, QWebEngineProfile* profile, QObject* parent)
    : QWebEnginePage(profile, parent),
      app_(app),
      interceptor_(new PageInterceptor(profile->isOffTheRecord(), this)) {
  setUrlRequestInterceptor(interceptor_);
  connect(this, &QWebEnginePage::permissionRequested, this,
          [this](QWebEnginePermission p) {
            if (Permissions::instance()->handle(p, this->profile(), window())) {
              once_.append(p);
            }
          });
  connect(this, &QWebEnginePage::desktopMediaRequested, this,
          [this](const QWebEngineDesktopMediaRequest& request) {
            if (!Permissions::secureOrigin(url())) {
              request.cancel();
              return;
            }
            prompts::get().screen(window(), urls::displayHost(url().host()), request);
          });
  connect(this, &QWebEnginePage::certificateError, this, &WebPage::certificate);
  connect(this, &QWebEnginePage::loadingChanged, this, &WebPage::loadChanged);
}

QString WebPage::httpHost() const { return interceptor_->httpHost(); }

QWidget* WebPage::window() const {
  auto* view = QWebEngineView::forPage(this);
  return view ? view->window() : nullptr;
}

// Each new site gets its own element-hiding CSS, injected as the document
// is created (the generic rules are a profile-wide script, see adblock.cpp).
void WebPage::refreshSiteCss(const QUrl& url) {
  for (const auto& s : scripts().find(kSiteScript)) scripts().remove(s);
  const QString css =
      app_->blocker()->cssFor(url.host().toLower(), profile()->isOffTheRecord());
  if (css.isEmpty()) return;
  QString quoted = css;
  quoted.replace('\\', "\\\\").replace('`', "\\`").replace("${", "\\${");
  QWebEngineScript script;
  script.setName(kSiteScript);
  script.setInjectionPoint(QWebEngineScript::DocumentCreation);
  script.setWorldId(QWebEngineScript::ApplicationWorld);
  script.setRunsOnSubFrames(false);
  script.setSourceCode(QStringLiteral(
                           "(() => { const add = () => {"
                           "const s = document.createElement('style');"
                           "s.textContent = `%1`;"
                           "(document.head || document.documentElement).appendChild(s); };"
                           "if (document.documentElement) add();"
                           "else document.addEventListener('readystatechange', add, {once: true});"
                           "})();")
                           .arg(quoted));
  scripts().insert(script);
}

bool WebPage::acceptNavigationRequest(const QUrl& url, NavigationType type,
                                      bool isMainFrame) {
  if (!engineScheme(url.scheme())) {
    if (!external_refused_) {
      // The top page's name: who inside it asked isn't known here.
      const QString from = urls::displayHost(this->url().host());
      if (prompts::get().external(window(), from, url)) {
        prompts::get().openExternal(url);
      } else {
        external_refused_ = type != NavigationTypeLinkClicked;
      }
    }
    return false;
  }
  // Only the browser itself and its own pages lead to its pages: not a web
  // page's link, script, redirect or new window.
  if (url.scheme() == "forge" && type != NavigationTypeTyped &&
      type != NavigationTypeBackForward && type != NavigationTypeReload &&
      (type == NavigationTypeRedirect || web_opened_ ||
       (this->url().scheme() != "forge" && !this->url().isEmpty()))) {
    return false;
  }
  // Here, not only in the interceptor: a blocked navigation is otherwise
  // dropped without a word.
  if (isMainFrame && Policy::instance()->get(Policy::BlockMalicious) &&
      app_->safety()->isMalicious(url)) {
    warnMalicious(url);
    return false;
  }
  if (isMainFrame && url.scheme() == "https" && type == NavigationTypeTyped) {
    Policy::instance()->forgetUpgrade(url.host());
  }
  if (isMainFrame) {
    external_refused_ = false;
    clearWarning();
    for (const auto& p : std::as_const(once_)) p.reset();
    once_.clear();
    if (url.host().toLower() != interceptor_->httpHost()) interceptor_->allowHttp({});
    const QString scheme = url.scheme();
    if (scheme == "http" || scheme == "https") refreshSiteCss(url);
  }
  return QWebEnginePage::acceptNavigationRequest(url, type, isMainFrame);
}

void WebPage::certificate(QWebEngineCertificateError error) {
  if (!error.isMainFrame()) {
    error.rejectCertificate();
    return;
  }
  const QUrl url = error.url();
  const QUrl http = Policy::instance()->upgradedFrom(url);
  // HSTS and pinned hosts aren't overridable: no way past, and no HTTP.
  if (!error.isOverridable()) {
    error.rejectCertificate();
    showWarning(url, "Your connection is not private",
                QString("%1 requires a secure connection and its certificate is "
                        "not valid (%2). There is no safe way to continue.")
                    .arg(urls::displayHost(url.host()), error.description()),
                {{"Go back", [this] { goBackOrBlank(); }}});
    return;
  }
  if (!http.isEmpty()) {
    error.rejectCertificate();
    warnNoHttps(url, http);
    return;
  }
  error.defer();
  showWarning(url, "Your connection is not private",
              QString("The certificate of %1 is not valid (%2). Someone may be "
                      "intercepting your connection.")
                  .arg(urls::displayHost(url.host()), error.description()),
              {{"Go back", [this] { goBackOrBlank(); }},
               {"Proceed once (unsafe)", [this, host = url.host()] {
                  if (!pending_) return;
                  auto error = *pending_;
                  pending_.reset();
                  Policy::instance()->noteBadCertificate(host);
                  clearWarning();
                  error.acceptCertificate();
                }}});
  pending_ = error;
}

void WebPage::loadChanged(const QWebEngineLoadingInfo& info) {
  if (info.status() == QWebEngineLoadingInfo::LoadSucceededStatus &&
      !info.isErrorPage() && blocked_url_.isEmpty()) {
    last_good_ = info.url();
    Policy::instance()->forgetUpgrade(info.url().host());
  }
  if (info.status() != QWebEngineLoadingInfo::LoadFailedStatus || info.isDownload()) {
    return;
  }
  const QUrl url = info.url();
  // -3 is "aborted": the user stopped it or went elsewhere. A name that
  // doesn't resolve wouldn't over HTTP either.
  if (info.errorDomain() == QWebEngineLoadingInfo::HttpStatusCodeDomain ||
      info.errorDomain() == QWebEngineLoadingInfo::DnsErrorDomain ||
      info.errorCode() == -3 || warning_) {
    return;
  }
  const QUrl http = Policy::instance()->upgradedFrom(url);
  if (!http.isEmpty()) warnNoHttps(url, http);
}

void WebPage::warnMalicious(const QUrl& url) {
  showWarning(url, "Dangerous site blocked",
              QString("%1 is on a list of sites known for malware or phishing. "
                      "(Forge Browser checks downloaded lists; this is not Google "
                      "Safe Browsing.)")
                  .arg(urls::displayHost(url.host())),
              {{"Go back", [this] { goBackOrBlank(); }}});
}

void WebPage::warnNoHttps(const QUrl& https, const QUrl& http) {
  showWarning(https, "No secure connection",
              QString("%1 could not be reached over HTTPS. Over plain HTTP anyone "
                      "on the network can read and change what you see and send.")
                  .arg(urls::displayHost(https.host())),
              {{"Go back", [this] { goBackOrBlank(); }},
               {"Continue once over HTTP", [this, http] {
                  interceptor_->allowHttp(http.host());
                  load(http);
                }}});
}

void WebPage::showWarning(
    const QUrl& url, const QString& title, const QString& text,
    const QList<std::pair<QString, std::function<void()>>>& actions) {
  clearWarning();
  auto* view = QWebEngineView::forPage(this);
  if (!view) return;
  blocked_url_ = url;
  QList<Interstitial::Action> list;
  for (const auto& [label, run] : actions) list.append({label, run});
  warning_ = new Interstitial(view, title, text, list);
  emit warningChanged();
}

void WebPage::clearWarning() {
  if (pending_) {
    pending_->rejectCertificate();
    pending_.reset();
  }
  if (!warning_ && blocked_url_.isEmpty()) return;
  if (warning_) {
    warning_->hide();
    warning_->deleteLater();
    warning_ = nullptr;
  }
  blocked_url_.clear();
  emit warningChanged();
}

// The last page that really loaded (the failed one may be in history too).
void WebPage::goBackOrBlank() {
  clearWarning();
  load(last_good_.isEmpty() ? QUrl("forge://newtab") : last_good_);
}

QWebEnginePage* WebPage::createWindow(WebWindowType type) {
  auto* page = new WebPage(app_, profile());
  page->web_opened_ = url().scheme() != "forge";
  emit newPageRequested(page, type == WebBrowserBackgroundTab,
                        type == WebBrowserWindow || type == WebDialog);
  return page;
}
