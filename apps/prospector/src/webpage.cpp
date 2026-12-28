#include "webpage.h"

#include <QWebEngineProfile>
#include <QWebEngineScript>
#include <QWebEngineScriptCollection>
#include <QWebEngineSettings>
#include <QWebEngineView>

#include "adblock.h"
#include "app.h"
#include "interstitial.h"
#include "permissions.h"
#include "policy.h"
#include "profile.h"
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
          // Screen sharing goes through capture.js and javaScriptPrompt below.
          // Only a page that dug out the engine's own getDisplayMedia() gets
          // here. Share nothing, and at once: the engine is still setting up
          // the portal sessions for its two lists, and dropping the request
          // now drops them before any picker opens.
          [](const QWebEngineDesktopMediaRequest& request) { request.cancel(); });
  captureTimer_.setSingleShot(true);
  captureTimer_.setInterval(3000);
  connect(&captureTimer_, &QTimer::timeout, this, [this] { allowCapture(false); });
  connect(this, &QWebEnginePage::loadStarted, this, [this] {
    loads_++;
    allowCapture(false);
  });
  connect(this, &QWebEnginePage::certificateError, this, &WebPage::certificate);
  connect(this, &QWebEnginePage::loadingChanged, this, &WebPage::loadChanged);
}

QString WebPage::httpHost() const { return interceptor_->httpHost(); }

// The engine checks this setting when a request naming its kind of source
// arrives, so it is the gate on capture.js's form of the request: off unless
// the user has just said yes, and for no longer than that check can take. It
// is the whole page's: another frame asking inside that moment gets the system
// picker too.
void WebPage::allowCapture(bool allow) {
  if (allow) {
    settings()->setAttribute(QWebEngineSettings::ScreenCaptureEnabled, true);
    captureTimer_.start();
  } else {
    settings()->resetAttribute(QWebEngineSettings::ScreenCaptureEnabled);
    captureTimer_.stop();
  }
}

// capture.js asking what to share, or saying its request is through; the origin
// is the engine's word for the frame that asked. The answer only names a kind
// of source: the system picker still has to be answered.
bool WebPage::javaScriptPrompt(const QUrl& securityOrigin, const QString& message,
                               const QString& defaultValue, QString* result) {
  if (message == captureToken() + " done") {
    allowCapture(false);
    return false;
  }
  if (message != captureToken()) {
    return QWebEnginePage::javaScriptPrompt(securityOrigin, message, defaultValue,
                                            result);
  }
  if (asking_ || !Permissions::secureOrigin(securityOrigin) ||
      !Permissions::secureOrigin(url())) {
    return false;
  }
  auto name = [](const QUrl& u) {
    const int port = u.port();
    return u.scheme() + "://" + urls::displayHost(u.host()) +
           (port < 0 ? QString() : ":" + QString::number(port));
  };
  QString who = name(securityOrigin);
  if (who != name(url())) who += QString(", embedded in %1,").arg(name(url()));
  const QPointer<WebPage> alive(this);
  const int loads = loads_;
  asking_ = true;
  const QString answer = prompts::get().screen(window(), who);
  if (!alive) return false;
  asking_ = false;
  // A yes is for the document that asked.
  if (answer.isEmpty() || loads != loads_) return false;
  allowCapture(true);
  *result = answer;
  return true;
}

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

bool WebPage::userActed(const QElapsedTimer& after) const {
  return input_.isValid() && input_.elapsed() < 1000 &&
         (!after.isValid() || input_.elapsed() < after.elapsed());
}

bool WebPage::acceptNavigationRequest(const QUrl& url, NavigationType type,
                                      bool isMainFrame) {
  if (!engineScheme(url.scheme())) {
    // Refused once, a page doesn't get to ask again by itself: the engine
    // doesn't say whether a script or the user started this, so it takes a
    // click or key press since.
    if (!external_refused_ || userActed(refused_)) {
      // The top page's name: who inside it asked isn't known here.
      const QString from = urls::displayHost(this->url().host());
      if (prompts::get().external(window(), from, url)) {
        prompts::get().openExternal(url);
      } else {
        external_refused_ = true;
        refused_.start();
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
  // The page that sends an upgraded redirect on its way is part of it.
  const bool ours = isMainFrame && !upgrade_.isEmpty() &&
                    (url == upgrade_ || url.scheme() == "data");
  if (ours && url.scheme() == "data") hop_ = url;
  if (isMainFrame && !ours && type != NavigationTypeRedirect) {
    upgrade_.clear();
    redirected_.clear();
  }
  if (ours && url == upgrade_) upgrade_.clear();
  // Here, not only in the interceptor: a blocked navigation is otherwise
  // dropped without a word.
  if (isMainFrame && Policy::instance()->get(Policy::BlockMalicious) &&
      app_->safety()->isMalicious(url)) {
    warnMalicious(url);
    return false;
  }
  // The engine asks this before following a redirect, and only then: refused
  // here, nothing is sent. (An interceptor's answer comes too late.)
  if (isMainFrame && type == NavigationTypeRedirect && interceptor_->needsHttps(url)) {
    upgradeRedirect(url);
    return false;
  }
  if (isMainFrame && !ours && url.scheme() == "https" && type == NavigationTypeTyped) {
    interceptor_->forgetUpgrade(url.host());
  }
  if (isMainFrame) {
    // Only a navigation the user made lifts a refusal.
    if ((type == NavigationTypeTyped && !ours) || userActed(refused_)) external_refused_ = false;
    clearWarning();
    for (const auto& p : std::as_const(once_)) p.reset();
    once_.clear();
    if (url.host().toLower() != interceptor_->httpHost()) interceptor_->allowHttp({});
    const QString scheme = url.scheme();
    if (scheme == "http" || scheme == "https") refreshSiteCss(url);
  }
  return QWebEnginePage::acceptNavigationRequest(url, type, isMainFrame);
}

void WebPage::upgradeRedirect(const QUrl& http) {
  const QUrl https = interceptor_->upgrade(http);
  // Back to HTTP again: asking once more would go round for ever.
  const bool loop = redirected_.contains(http) || redirected_.size() >= 5;
  redirected_ << http;
  // Not from inside the engine's question.
  QMetaObject::invokeMethod(
      this,
      [this, http, https, loop] {
        if (loop) {
          warnNoHttps(https, http);
          return;
        }
        upgrade_ = https;
        // Sent on by an empty page of no site, so it stays what a redirect from
        // elsewhere is: no Strict cookies, which load() would add.
        setHtml(QString("<meta name=referrer content=no-referrer>"
                        "<meta http-equiv=refresh content=\"0;url=%1\">")
                    .arg(QString::fromLatin1(https.toEncoded()).toHtmlEscaped()));
      },
      Qt::QueuedConnection);
}

void WebPage::certificate(QWebEngineCertificateError error) {
  if (!error.isMainFrame()) {
    error.rejectCertificate();
    return;
  }
  const QUrl url = error.url();
  const QUrl http = interceptor_->upgradedFrom(url);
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
  // (Not the page an upgraded redirect passes through.)
  if (info.status() == QWebEngineLoadingInfo::LoadSucceededStatus &&
      !info.isErrorPage() && blocked_url_.isEmpty() && info.url().scheme() != "data") {
    redirected_.clear();
    last_good_ = info.url();
    interceptor_->forgetUpgrade(info.url().host());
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
  const QUrl http = interceptor_->upgradedFrom(url);
  if (!http.isEmpty()) warnNoHttps(url, http);
}

void WebPage::warnMalicious(const QUrl& url) {
  showWarning(url, "Dangerous site blocked",
              QString("%1 is on a list of sites known for malware or phishing. "
                      "(Prospector checks downloaded lists; this is not Google "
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
