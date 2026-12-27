// Test setup: a private home, a local HTTP(S) server with its own
// certificate authority, and helpers to load real pages.
#pragma once

#include <QByteArray>
#include <QHash>
#include <QList>
#include <QSslCertificate>
#include <QSslKey>
#include <QTcpServer>
#include <QString>
#include <QTest>
#include <QUrl>
#include <QVariant>

#include <functional>

class App;
class BrowserWindow;
class QWebEnginePage;
class QWebEngineView;
class QWidget;
class WebPage;

struct Hit {
  QString host, path, method;
  QHash<QByteArray, QByteArray> headers;  // lower-case names
  bool tls = false;
};

struct Reply {
  QByteArray body;
  QByteArray type = "text/html";
  QList<QByteArray> headers;
  int status = 200;
  int delayMs = 0;  // answered this late: a navigation that stays pending
};

// Speaks HTTP and TLS on the same port, so an upgrade keeps its port.
class Server : public QTcpServer {
  Q_OBJECT
 public:
  Server();
  bool tls = true;        // false: TLS handshakes are dropped
  bool badCert = false;   // answer TLS with an untrusted certificate
  QHash<QString, Reply> routes;  // by path
  std::function<Reply(const Hit&)> handler;
  QList<Hit> hits;
  int connections = 0;  // TCP connections, whatever came over them

  QUrl url(const QString& scheme, const QString& host, const QString& path = "/") const;
  int count(const QString& path) const;
  Hit last(const QString& path) const;

 protected:
  void incomingConnection(qintptr handle) override;

 private:
  void plain(class QSslSocket* socket);
  void encrypt(class QSslSocket* socket);
  void serve(class QTcpSocket* socket, bool secure);
};

struct Env {
  QString home;
  qint64 keyringPid = 0;  // the throwaway gnome-keyring
  App* app = nullptr;
  // What the prompts were asked, and what to answer.
  QList<QString> asked;
  int permissionAnswer = 0;  // Permissions::Answer
  bool externalAnswer = false;
  bool downloadAnswer = false;
  QList<QUrl> opened;
  // The dialog the browser would really show for another program's link.
  std::function<bool(QWidget*, const QString&, const QUrl&)> realExternal;
};
Env& env();

// Makes `w` the active window (the offscreen platform never does by itself).
bool activate(QWidget* w);
bool waitFor(const std::function<bool()>& condition, int ms = 10000);
// Loads and waits for the load to finish; true if it succeeded.
bool load(QWebEngineView* view, const QUrl& url);
QVariant js(QWebEnginePage* page, const QString& script);
// Runs an async JS expression and waits for its value.
QVariant jsAsync(QWebEnginePage* page, const QString& expression);
BrowserWindow* window(bool isPrivate = false);
WebPage* page(BrowserWindow* w);
// The warning covering the current tab: its title, or empty.
QString warning(BrowserWindow* w);
bool pressWarningButton(BrowserWindow* w, const QString& start);
void clickPage(QWebEngineView* view, const QString& elementId);

class NetworkTests : public QObject {
  Q_OBJECT
 private slots:
  void httpsUpgrade();
  void httpsFailed();
  void certificateError();
  void hsts();
  void thirdPartyCookies();
  void trackingParams();
  void referrer();
  void globalPrivacyControl();
  void adBlocking();
  void maliciousSites();
  void listUpdates();
  void secureDns();
};

class PageTests : public QObject {
  Q_OBJECT
 private slots:
  void fingerprint();
  void permissions();
  void insecurePermission();
  void screenCapture();
  void lockedSettings();
  void popupsAndClipboard();
  void externalLinks();
  void adInterestApis();
  void forgeScheme();
  void themeChange();
  void clientIdentity();
};

class ReviewTests : public QObject {
  Q_OBJECT
 private slots:
  void addressBarSpoof();
  void addressBarPending();
  void privateGrants();
  void privateShields();
  void httpOnce();
  void httpsEveryPage();
  void launchFlags();
  void lookalikes();
  void externalPrompt();
  void downloadNames();
  void socketFolder();
  void forgeLinks();
  void farbleHooks();
  void farbleRealms();
  void farbleSites();
  void fullScreenNotice();
};

class CookieTests : public QObject {
  Q_OBJECT
 private slots:
  void cookieRestart();
  void cookiePrivate();
  void cookieClear();
  void cookieTampered();
  void cookieMigration();
  void cookieMigrationFails();
  void cookieLockedKeyring();
  void cookieLateKeyring();
  void cookieNoKeyring();
};

// From the second review.
class HardeningTests : public QObject {
  Q_OBJECT
 private slots:
  void legacyLogoutNoKeyring();
  void twoLaunches();
  void lockHeldElsewhere();
  void legacyRemovalFails();
  void legacyInterrupted();
  void coreDumpsOff();
  void fullScreenTabGone();
  void idnLookalikes();
  void externalFlood();
  void unstorableCookies();
  void noticeAgain();
  void logoutBeforeLoaded();
  void windowDuringRestore();
  void riskyTypes();
  void titlesAreText();
  void privateNewTab();
  void manyCookies();
  void hugeList();
  void diskFull();
  void redirectUpgrade();
  void redirectSubresources();
};

class BrowserTests : public QObject {
  Q_OBJECT
 private slots:
  void sandbox();
  void unsafeFlags();
  void addressBar();
  void downloads();
  void privateWindow();
  void clearOnExit();
  void clearOnExitBinary();
  void ipc();
  void tabsAndSession();
  void verticalTabs();
  void shields();
  void widevine();
  void oldProfile();
};
