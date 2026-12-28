#include "profile.h"

#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QWebEngineCookieStore>
#include <QWebEngineDownloadRequest>
#include <QWebEngineProfile>
#include <QWebEngineScript>
#include <QWebEngineScriptCollection>
#include <QWebEngineSettings>

#include "adblock.h"
#include "app.h"
#include "browserwindow.h"
#include "downloads.h"
#include "newtab.h"
#include "policy.h"
#include "shield.h"

namespace {

// resources/psl.txt as one space-separated line.
const QString& suffixRules() {
  static const QString rules = [] {
    QFile f(":/psl.txt");
    QStringList out;
    if (f.open(QIODevice::ReadOnly)) {
      for (const QByteArray& line : f.readAll().split('\n')) {
        if (!line.isEmpty() && !line.startsWith('#')) out << QString::fromLatin1(line);
      }
    }
    return out.join(' ');
  }();
  return rules;
}

void addScript(QWebEngineProfile* profile, const QString& name, const QString& source) {
  auto* scripts = profile->scripts();
  for (const auto& s : scripts->find(name)) scripts->remove(s);
  if (source.isEmpty()) return;
  QWebEngineScript script;
  script.setName(name);
  script.setInjectionPoint(QWebEngineScript::DocumentCreation);
  // The page's own world, or the page wouldn't see the changes.
  script.setWorldId(QWebEngineScript::MainWorld);
  script.setRunsOnSubFrames(true);
  script.setSourceCode(source);
  scripts->insert(script);
}

}  // namespace

QString captureToken() {
  static const QString token =
      "forge-capture-" + QString::number(QRandomGenerator::system()->generate64(), 16) +
      QString::number(QRandomGenerator::system()->generate64(), 16);
  return token;
}

void installPrivacyScripts(QWebEngineProfile* profile, const QString& secret) {
  Policy* policy = Policy::instance();
  QString farble;
  QFile f(":/farble.js");
  if (policy->get(Policy::Fingerprint) && f.open(QIODevice::ReadOnly)) {
    QJsonArray off;
    for (const QString& site :
         policy->exempt(Shield::Fingerprint, profile->isOffTheRecord())) {
      // As location.hostname spells it.
      const QByteArray ace = QUrl::toAce(site, QUrl::IgnoreIDNWhitelist);
      off.append(ace.isEmpty() ? site : QString::fromLatin1(ace));
    }
    farble = QString::fromUtf8(f.readAll());
    farble.replace("{{OFF}}", QString::fromUtf8(QJsonDocument(off).toJson(QJsonDocument::Compact)));
    farble.replace("{{SECRET}}", secret);
    farble.replace("{{RULES}}", suffixRules());
  }
  addScript(profile, "forge-farble", farble);
  QFile capture(":/capture.js");
  if (capture.open(QIODevice::ReadOnly)) {
    addScript(profile, "forge-capture",
              QString::fromUtf8(capture.readAll()).replace("{{TOKEN}}", captureToken()));
  }
  addScript(profile, "forge-gpc",
            policy->get(Policy::SendGpc)
                ? "Object.defineProperty(Navigator.prototype, 'globalPrivacyControl',"
                  "{get: () => true, enumerable: true, configurable: true});"
                : "");
}

void configureProfile(QWebEngineProfile* profile, App* app) {
  // Cookies stay in memory: the engine would write them in plaintext. The
  // saved profile's are kept, session ones too, by CookieVault.
  profile->setPersistentCookiesPolicy(QWebEngineProfile::NoPersistentCookies);
  // Permissions are remembered by Permissions, where they can be revoked.
  profile->setPersistentPermissionsPolicy(
      QWebEngineProfile::PersistentPermissionsPolicy::AskEveryTime);
  // Sites like Google serve degraded pages to "QtWebEngine" user agents;
  // present as the Chromium it is.
  QString agent = profile->httpUserAgent();
  agent.remove(QRegularExpression(" QtWebEngine/[^ ]+"));
  profile->setHttpUserAgent(agent);

  using S = QWebEngineSettings;
  auto* s = profile->settings();
  s->setAttribute(S::FullScreenSupportEnabled, true);
  s->setAttribute(S::ScrollAnimatorEnabled, true);
  s->setAttribute(S::ScreenCaptureEnabled, false);  // one request at a time, see WebPage
  s->setAttribute(S::PdfViewerEnabled, true);
  s->setAttribute(S::DnsPrefetchEnabled, false);
  s->setAttribute(S::HyperlinkAuditingEnabled, false);
  s->setAttribute(S::WebRTCPublicInterfacesOnly, true);
  s->setAttribute(S::LocalContentCanAccessRemoteUrls, false);
  s->setAttribute(S::LocalContentCanAccessFileUrls, false);
  s->setAttribute(S::AllowRunningInsecureContent, false);
  s->setAttribute(S::AllowGeolocationOnInsecureOrigins, false);
  s->setAttribute(S::AllowWindowActivationFromJavaScript, false);
  s->setAttribute(S::JavascriptCanOpenWindows, false);  // clicks still can
  s->setAttribute(S::JavascriptCanAccessClipboard, false);
  s->setAttribute(S::JavascriptCanPaste, false);
  // The PDF viewer is the only "plugin" left in Qt WebEngine, and it needs this:
  // without it every PDF is downloaded instead of opened.
  s->setAttribute(S::PluginsEnabled, true);
  // "Allow" hands other programs' links to WebPage::acceptNavigationRequest,
  // which never lets the engine open one itself: it asks, then opens. ("Disallow"
  // would drop them before the question.)
  s->setUnknownUrlSchemePolicy(S::AllowAllUnknownUrlSchemes);

  app->blocker()->install(profile);
  profile->setUrlRequestInterceptor(
      new ShieldInterceptor(app->blocker(), app->safety(), profile->isOffTheRecord(),
                            profile));

  profile->cookieStore()->setCookieFilter(
      [privately = profile->isOffTheRecord()](
          const QWebEngineCookieStore::FilterRequest& r) {
        return !r.thirdParty ||
               !Policy::instance()->on(Shield::ThirdPartyCookies, r.firstPartyUrl.host(),
                                       privately);
      });

  profile->installUrlSchemeHandler("forge", new ForgeScheme(app->blocker(), profile));

  const QString secret = QString::number(QRandomGenerator::system()->generate64(), 16) +
                         QString::number(QRandomGenerator::system()->generate64(), 16);
  installPrivacyScripts(profile, secret);
  QObject::connect(Policy::instance(), &Policy::changed, profile,
                   [profile, secret] { installPrivacyScripts(profile, secret); });

  QObject::connect(profile, &QWebEngineProfile::downloadRequested, app,
                   [app, profile](QWebEngineDownloadRequest* download) {
                     BrowserWindow* w = app->activeWindow(profile->isOffTheRecord());
                     if (downloads::handle(download, profile->isOffTheRecord(), w) && w) {
                       w->trackDownload(download);
                     }
                   });
}
