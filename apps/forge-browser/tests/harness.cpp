#include "harness.h"

#include <QApplication>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QLabel>
#include <QProcess>
#include <QPushButton>
#include <QSocketNotifier>
#include <QSslConfiguration>
#include <QSslSocket>
#include <QTemporaryDir>
#include <QTimer>
#include <QWebEnginePage>
#include <QWebEngineView>
#include <QWindow>
#include <qpa/qwindowsysteminterface.h>

#include <memory>

#include <sys/socket.h>
#include <unistd.h>

#include "app.h"
#include "browserwindow.h"
#include "launch.h"
#include "newtab.h"
#include "prompts.h"
#include "webpage.h"

namespace {

QString certDir;

void run(const QString& program, const QStringList& args) {
  QProcess p;
  p.start(program, args);
  if (!p.waitForFinished(20000) || p.exitCode() != 0) {
    qFatal("%s failed: %s", qPrintable(program), p.readAllStandardError().constData());
  }
}

QByteArray slurp(const QString& path) {
  QFile f(path);
  if (!f.open(QIODevice::ReadOnly)) qFatal("no %s", qPrintable(path));
  return f.readAll();
}

void makeCertificates() {
  const QString d = certDir + "/";
  const QString san =
      "subjectAltName=DNS:site.test,DNS:*.site.test,DNS:a.test,DNS:b.test,"
      "DNS:hsts.test,DNS:ads.test,DNS:bad.test,DNS:a.github.io,DNS:b.github.io,"
      "DNS:www.google.com,DNS:localhost,IP:127.0.0.1";
  const QStringList ec = {"-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                          "-nodes", "-days", "2"};
  run("openssl", QStringList{"req", "-x509", "-keyout", d + "ca.key", "-out",
                             d + "ca.pem", "-subj", "/CN=Forge Test CA", "-addext",
                             "basicConstraints=critical,CA:TRUE"} + ec);
  run("openssl", QStringList{"req", "-x509", "-CA", d + "ca.pem", "-CAkey", d + "ca.key",
                             "-keyout", d + "good.key", "-out", d + "good.pem", "-subj",
                             "/CN=site.test", "-addext", san, "-addext",
                             "basicConstraints=CA:FALSE", "-addext",
                             "extendedKeyUsage=serverAuth"} + ec);
  run("openssl", QStringList{"req", "-x509", "-keyout", d + "bad.key", "-out",
                             d + "bad.pem", "-subj", "/CN=site.test", "-addext", san} + ec);
}

void write(const QString& path, const QByteArray& data) {
  QDir().mkpath(path.section('/', 0, -2));
  QFile f(path);
  if (!f.open(QIODevice::WriteOnly)) qFatal("can't write %s", qPrintable(path));
  f.write(data);
}

}  // namespace

// --- Server ---------------------------------------------------------------------

Server::Server() {
  if (!listen(QHostAddress::LocalHost)) qFatal("can't listen");
}

QUrl Server::url(const QString& scheme, const QString& host, const QString& path) const {
  return QUrl(QString("%1://%2:%3%4").arg(scheme, host).arg(serverPort()).arg(path));
}

int Server::count(const QString& path) const {
  int n = 0;
  for (const Hit& h : hits) n += h.path.section('?', 0, 0) == path;
  return n;
}

Hit Server::last(const QString& path) const {
  for (auto it = hits.rbegin(); it != hits.rend(); ++it) {
    if (it->path.section('?', 0, 0) == path) return *it;
  }
  return {};
}

void Server::incomingConnection(qintptr handle) {
  connections++;
  // Look at the first byte in the kernel's queue before Qt takes the socket,
  // leaving it there for OpenSSL.
  auto* sniff = new QSocketNotifier(handle, QSocketNotifier::Read, this);
  connect(sniff, &QSocketNotifier::activated, this, [this, sniff, handle] {
    sniff->setEnabled(false);
    sniff->deleteLater();
    char first = 0;
    const bool got = ::recv(handle, &first, 1, MSG_PEEK) == 1;
    if (!got || (first == 0x16 && !tls)) {
      ::close(handle);
      return;
    }
    auto* socket = new QSslSocket(this);
    socket->setSocketDescriptor(handle);
    connect(socket, &QSslSocket::disconnected, socket, &QObject::deleteLater);
    if (first == 0x16) {
      encrypt(socket);
    } else {
      plain(socket);
    }
  });
}

void Server::plain(QSslSocket* socket) { serve(socket, false); }

void Server::encrypt(QSslSocket* socket) {
  const QString d = certDir + (badCert ? "/bad" : "/good");
  socket->setLocalCertificate(QSslCertificate(slurp(d + ".pem")));
  socket->setPrivateKey(QSslKey(slurp(d + ".key"), QSsl::Ec));
  socket->setPeerVerifyMode(QSslSocket::VerifyNone);
  connect(socket, &QSslSocket::encrypted, this, [this, socket] { serve(socket, true); });
  socket->startServerEncryption();
}

void Server::serve(QTcpSocket* socket, bool secure) {
  auto buffer = std::make_shared<QByteArray>();
  auto handle = [this, socket, secure, buffer] {
    buffer->append(socket->readAll());
    while (true) {
      const qsizetype end = buffer->indexOf("\r\n\r\n");
      if (end < 0) return;
      const QList<QByteArray> lines = buffer->left(end).split('\n');
      Hit hit;
      hit.tls = secure;
      const QList<QByteArray> request = lines.first().split(' ');
      if (request.size() < 2) return;
      hit.method = request[0];
      hit.path = request[1];
      for (const QByteArray& line : lines.mid(1)) {
        const qsizetype colon = line.indexOf(':');
        hit.headers.insert(line.left(colon).toLower(), line.mid(colon + 1).trimmed());
      }
      const qsizetype length = hit.headers.value("content-length").toLongLong();
      if (buffer->size() < end + 4 + length) return;
      buffer->remove(0, end + 4 + length);
      hit.host = QString(hit.headers.value("host")).section(':', 0, 0);
      hits.append(hit);
      Reply reply{"not found", "text/plain", {}, 404};
      const QString path = hit.path.section('?', 0, 0);
      if (routes.contains(path)) reply = routes.value(path);
      else if (handler) reply = handler(hit);
      QByteArray out = "HTTP/1.1 " + QByteArray::number(reply.status) + " X\r\n" +
                       "Content-Type: " + reply.type + "\r\n" +
                       "Content-Length: " + QByteArray::number(reply.body.size()) + "\r\n" +
                       "Cache-Control: no-store\r\nConnection: close\r\n";
      for (const QByteArray& h : reply.headers) out += h + "\r\n";
      out += "\r\n" + reply.body;
      QTimer::singleShot(reply.delayMs, socket, [socket, out] {
        socket->write(out);
        socket->disconnectFromHost();
      });
    }
  };
  connect(socket, &QTcpSocket::readyRead, this, handle);
  handle();
}

// --- Helpers --------------------------------------------------------------------

Env& env() {
  static Env e;
  return e;
}

bool activate(QWidget* w) {
  if (!QTest::qWaitForWindowExposed(w)) return false;
  // Once isn't always enough: the engine's own windows come and go.
  for (int i = 0; i < 20 && !w->isActiveWindow(); i++) {
    w->windowHandle()->requestActivate();
    QWindowSystemInterface::handleFocusWindowChanged(w->windowHandle(),
                                                     Qt::ActiveWindowFocusReason);
    QWindowSystemInterface::flushWindowSystemEvents();
    QTest::qWait(30);
  }
  return w->isActiveWindow();
}

bool waitFor(const std::function<bool()>& condition, int ms) {
  QElapsedTimer timer;
  timer.start();
  while (!condition()) {
    if (timer.elapsed() > ms) return false;
    QTest::qWait(15);
  }
  return true;
}

bool load(QWebEngineView* view, const QUrl& url) {
  bool done = false, ok = false;
  const auto c = QObject::connect(view, &QWebEngineView::loadFinished, view, [&](bool success) {
    done = true;
    ok = success;
  });
  view->load(url);
  const bool finished = waitFor([&] { return done; });
  QObject::disconnect(c);
  return finished && ok;
}

QVariant js(QWebEnginePage* page, const QString& script) {
  auto result = std::make_shared<std::pair<bool, QVariant>>(false, QVariant());
  page->runJavaScript(script, [result](const QVariant& v) { *result = {true, v}; });
  waitFor([&] { return result->first; });
  return result->second;
}

QVariant jsAsync(QWebEnginePage* page, const QString& expression) {
  js(page, "window.__r = undefined; Promise.resolve().then(async () => (" + expression +
               ")).then(v => window.__r = v, e => window.__r = 'error: ' + e.name); 1");
  QVariant v;
  waitFor([&] {
    v = js(page, "window.__r === undefined ? null : String(window.__r)");
    return v.typeId() == QMetaType::QString && !v.toString().isEmpty();
  });
  return v;
}

BrowserWindow* window(bool isPrivate) {
  BrowserWindow* w = env().app->openWindow({"about:blank"}, isPrivate);
  // Its about:blank has to be over, or the next load() takes that one's end for
  // its own. (isLoading() is still false before it has begun.)
  bool loaded = false;
  const auto c = QObject::connect(w->current(), &QWebEngineView::loadFinished, w,
                                  [&loaded] { loaded = true; });
  waitFor([&loaded] { return loaded; });
  QObject::disconnect(c);
  return w;
}

WebPage* page(BrowserWindow* w) {
  return qobject_cast<WebPage*>(w->current()->page());
}

namespace {

QWidget* panel(BrowserWindow* w) {
  for (QWidget* child : w->current()->findChildren<QWidget*>("interstitial")) {
    if (child->isVisible()) return child;
  }
  return nullptr;
}

}  // namespace

QString warning(BrowserWindow* w) {
  QWidget* p = panel(w);
  return p ? p->findChild<QLabel*>("interstitialTitle")->text() : QString();
}

bool pressWarningButton(BrowserWindow* w, const QString& start) {
  QWidget* p = panel(w);
  if (!p) return false;
  for (auto* button : p->findChildren<QPushButton*>()) {
    if (button->text().startsWith(start)) {
      button->click();
      return true;
    }
  }
  return false;
}

// A real click, which is what browsers count as the user asking.
void clickPage(QWebEngineView* view, const QString& id) {
  const QVariantList box =
      js(view->page(), QString("(() => { const r = document.getElementById('%1')"
                               ".getBoundingClientRect(); return [r.x + r.width / 2, "
                               "r.y + r.height / 2]; })()").arg(id)).toList();
  QTest::qWait(60);
  QWidget* target = view->focusProxy() ? view->focusProxy() : view;
  QTest::mouseClick(target, Qt::LeftButton, {},
                    QPoint(box.value(0).toInt(), box.value(1).toInt()));
}

// --- main -----------------------------------------------------------------------

int main(int argc, char* argv[]) {
  if (argc < 2) qFatal("usage: sectest <test name>");
  const QString test = argv[1];

  // No bus: no Secret Service, and none to be started. (Before Qt connects.)
  if (test.endsWith("NoKeyring")) qputenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent");

  QTemporaryDir dir(QDir::tempPath() + "/forge-browser-test-XXXXXX");
  const QString home = dir.path() + "/home";
  certDir = dir.path() + "/certs";
  QDir().mkpath(certDir);
  QDir().mkpath(dir.path() + "/run");
  QFile::setPermissions(dir.path() + "/run", QFileDevice::ReadOwner |
                                                 QFileDevice::WriteOwner |
                                                 QFileDevice::ExeOwner);
  qputenv("HOME", home.toLocal8Bit());
  qputenv("XDG_RUNTIME_DIR", (dir.path() + "/run").toLocal8Bit());
  for (const char* name : {"XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
                           "XDG_STATE_HOME", "WAYLAND_DISPLAY", "DISPLAY",
                           "QTWEBENGINE_DISABLE_SANDBOX", "QTWEBENGINE_REMOTE_DEBUGGING"}) {
    qunsetenv(name);
  }
  qputenv("QT_QPA_PLATFORM", "offscreen");

  // Lists on disk already, so nothing is downloaded from the internet.
  const QString cache = home + "/.cache/forgeos/forge-browser/";
  for (const char* list : {"filters/easylist.txt", "filters/easyprivacy.txt",
                           "filters/peterlowe.txt"}) {
    write(cache + list, "||ads.test^\n##.forge-test-ad\n");
  }
  for (const char* list : {"safety/urlhaus.txt", "safety/phishing.txt"}) {
    write(cache + list, "# test\n0.0.0.0 bad.test\n");
  }

  // Trust the test authority the way a user's own CA would be.
  makeCertificates();
  const QString nss = home + "/.pki/nssdb";
  QDir().mkpath(nss);
  run("certutil", {"-d", "sql:" + nss, "-N", "--empty-password"});
  run("certutil", {"-d", "sql:" + nss, "-A", "-n", "forge-test", "-t", "C,,", "-i",
                   certDir + "/ca.pem"});

  // Every .test name is this machine. (Secure DNS needs the real resolver.)
  qputenv("QTWEBENGINE_CHROMIUM_FLAGS",
          test == "secureDns" ? "" : "--host-resolver-rules=\"MAP *.test 127.0.0.1, MAP *.github.io 127.0.0.1, MAP www.google.com 127.0.0.1\"");
  launch::setChromiumFlags();
  ForgeScheme::registerScheme();
  QApplication::setOrganizationName("forgeos");
  QApplication::setApplicationName("forge-browser");
  QApplication app(argc, argv);
  QApplication::setQuitOnLastWindowClosed(false);

  // A real, throwaway keyring for the cookie vault's key. It has to own the
  // name before anything asks, or the bus would start the user's own.
  QProcess keyring;
  if (!test.endsWith("NoKeyring")) {
    keyring.start("gnome-keyring-daemon",
                  {"--foreground", "--unlock", "--components=secrets"});
    keyring.write("test-password");
    keyring.closeWriteChannel();
    if (!waitFor([] {
          return QDBusConnection::sessionBus()
              .interface()
              ->isServiceRegistered("org.freedesktop.secrets")
              .value();
        })) {
      qFatal("gnome-keyring-daemon did not start");
    }
    env().keyringPid = keyring.processId();
  }

  env().home = home;
  auto& p = prompts::get();
  p.permission = [](QWidget*, const QString& origin, const QString& what, bool, bool) {
    env().asked << origin + " " + what;
    return static_cast<Permissions::Answer>(env().permissionAnswer);
  };
  env().realExternal = p.external;
  p.external = [](QWidget*, const QString&, const QUrl& url) {
    env().asked << "external " + url.toString();
    return env().externalAnswer;
  };
  p.openExternal = [](const QUrl& url) { env().opened << url; };
  p.download = [](QWidget*, const QString& name, const QUrl&) {
    env().asked << "download " + name;
    return env().downloadAnswer;
  };

  env().app = new App;

  NetworkTests network;
  PageTests pages;
  BrowserTests browser;
  ReviewTests review;
  CookieTests cookies;
  HardeningTests hardening;
  QObject* suites[] = {&network, &pages, &browser, &review, &cookies, &hardening};
  int result = 2;
  for (QObject* suite : suites) {
    if (suite->metaObject()->indexOfSlot((test + "()").toLatin1()) >= 0) {
      result = QTest::qExec(suite, {argv[0], test});
      break;
    }
  }
  delete env().app;
  if (keyring.state() != QProcess::NotRunning) {
    keyring.terminate();
    keyring.waitForFinished(5000);
  }
  return result;
}
