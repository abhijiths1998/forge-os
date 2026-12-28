// One tab's page: site-specific ad hiding, popups as tabs, permission
// prompts, certificate and HTTPS warnings, links to other programs.
#pragma once

#include <QElapsedTimer>
#include <QList>
#include <QPointer>
#include <QTimer>
#include <QUrl>
#include <QWebEngineCertificateError>
#include <QWebEngineDesktopMediaRequest>
#include <QWebEngineLoadingInfo>
#include <QWebEnginePage>
#include <QWebEnginePermission>

#include <optional>

class App;
class Interstitial;
class PageInterceptor;

class WebPage : public QWebEnginePage {
  Q_OBJECT
 public:
  WebPage(App* app, QWebEngineProfile* profile, QObject* parent = nullptr);

  // Re-applies the ad blocker's CSS for the current site (after the shield
  // is toggled).
  void refreshSiteCss(const QUrl& url);

  // The URL a warning is covering the tab for, else empty.
  QUrl blockedUrl() const { return blocked_url_; }
  // Is this the empty page an upgraded redirect goes through? Not one to show.
  // (The view can know its address before the engine asks us about it.)
  bool passingThrough(const QUrl& url) const {
    return url.scheme() == "data" && (!upgrade_.isEmpty() || url == hop_);
  }
  // The host this page was allowed to reach without HTTPS, else empty.
  QString httpHost() const;
  // The user clicked or typed into the page.
  void noteInput() { input_.start(); }

 signals:
  // A link asked for a new tab or window (target=_blank, middle click...).
  void newPageRequested(WebPage* page, bool background, bool window);
  void warningChanged();

 protected:
  bool acceptNavigationRequest(const QUrl& url, NavigationType type,
                               bool isMainFrame) override;
  QWebEnginePage* createWindow(WebWindowType type) override;
  void javaScriptConsoleMessage(JavaScriptConsoleMessageLevel, const QString&,
                                int, const QString&) override {}
  bool javaScriptPrompt(const QUrl& securityOrigin, const QString& message,
                        const QString& defaultValue, QString* result) override;

 private:
  void certificate(QWebEngineCertificateError error);
  void allowCapture(bool allow);
  void loadChanged(const QWebEngineLoadingInfo& info);
  void warnMalicious(const QUrl& url);
  void warnNoHttps(const QUrl& https, const QUrl& http);
  // A redirect to plain HTTP, refused: ask over HTTPS in its place.
  void upgradeRedirect(const QUrl& http);
  void showWarning(const QUrl& url, const QString& title, const QString& text,
                   const QList<std::pair<QString, std::function<void()>>>& actions);
  void clearWarning();
  void goBackOrBlank();
  QWidget* window() const;

  App* app_;
  PageInterceptor* interceptor_;
  QPointer<Interstitial> warning_;
  QUrl blocked_url_;
  QUrl last_good_;
  std::optional<QWebEngineCertificateError> pending_;
  bool web_opened_ = false;  // made for a link or script of a web page
  bool external_refused_ = false;
  QUrl upgrade_;              // where the upgrade of a redirect is heading
  QUrl hop_;                  // the empty page last sent through
  QList<QUrl> redirected_;    // the redirects upgraded since something loaded
  QElapsedTimer input_;    // since the last click or key press
  QElapsedTimer refused_;  // since a link to another program was refused
  // Did the user just do something, since `after` if that is running?
  bool userActed(const QElapsedTimer& after) const;
  QList<QWebEnginePermission> once_;  // forgotten on leaving the page
  QTimer captureTimer_;               // shuts the capture gate, whatever happens
  int loads_ = 0;
  bool asking_ = false;  // one screen-sharing question at a time
};
