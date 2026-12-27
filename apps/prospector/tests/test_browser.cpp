#include <QCoreApplication>
#include <QDirIterator>
#include <QFile>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QLocalSocket>
#include <QMenu>
#include <QProcess>
#include <QSet>
#include <QTemporaryDir>
#include <QSettings>
#include <QTabBar>
#include <QToolButton>
#include <QWebEngineProfile>
#include <QWebEngineView>

#include <sys/xattr.h>

#include "adblock.h"
#include "app.h"
#include "bookmarks.h"
#include "browserwindow.h"
#include "downloads.h"
#include "harness.h"
#include "launch.h"
#include "policy.h"
#include "tabsidebar.h"
#include "urls.h"
#include "webpage.h"

namespace {

Reply html(const QByteArray& body, QList<QByteArray> headers = {}) {
  return {"<!doctype html><meta charset=utf-8>" + body, "text/html", headers, 200};
}

// Is `needle` in any file under `dir`?
QString findOnDisk(const QString& dir, const QByteArray& needle) {
  QDirIterator it(dir, QDir::Files | QDir::Hidden, QDirIterator::Subdirectories);
  while (it.hasNext()) {
    QFile f(it.next());
    if (f.open(QIODevice::ReadOnly) && f.readAll().contains(needle)) return f.fileName();
  }
  return {};
}

void restartApp() {
  delete env().app;
  QCoreApplication::processEvents();
  env().app = new App;
}

}  // namespace

void BrowserTests::sandbox() {
  Server s;
  s.routes["/"] = html("x");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  const qint64 pid = page(w)->renderProcessPid();
  QVERIFY(pid > 0);
  QFile status(QString("/proc/%1/status").arg(pid));
  QVERIFY(status.open(QIODevice::ReadOnly));
  const QByteArray text = status.readAll();
  QVERIFY2(text.contains("Seccomp:\t2"), "renderer has no seccomp filter");
  QVERIFY(text.contains("NoNewPrivs:\t1"));
  QCOMPARE(launch::sandboxStatus(pid), "sandboxed (seccomp, own user namespace)");
  QCOMPARE(launch::sandboxStatus(QCoreApplication::applicationPid()), "NOT sandboxed");
  QVERIFY(qstrlen(qWebEngineChromiumSecurityPatchVersion()) > 0);
  qInfo() << "Chromium" << qWebEngineChromiumVersion() << "patched to"
          << qWebEngineChromiumSecurityPatchVersion();
}

// The real binary refuses to start.
void BrowserTests::unsafeFlags() {
  auto start = [](const QStringList& args, const QString& name, const QString& value) {
    QProcess p;
    QProcessEnvironment e = QProcessEnvironment::systemEnvironment();
    e.remove("QTWEBENGINE_CHROMIUM_FLAGS");
    if (!name.isEmpty()) e.insert(name, value);
    p.setProcessEnvironment(e);
    p.start(BROWSER_BINARY, args);
    if (!p.waitForFinished(5000)) {
      p.terminate();
      p.waitForFinished(5000);
      return -1;  // it ran
    }
    return p.exitCode();
  };
  const QString flags = "QTWEBENGINE_CHROMIUM_FLAGS";
  QCOMPARE(start({}, flags, "--no-sandbox"), 2);
  QCOMPARE(start({}, flags, "--enable-logging --disable-web-security"), 2);
  QCOMPARE(start({}, flags, "--remote-debugging-port=9222"), 2);
  QCOMPARE(start({}, "QTWEBENGINE_DISABLE_SANDBOX", "1"), 2);
  QCOMPARE(start({}, "QTWEBENGINE_REMOTE_DEBUGGING", "9222"), 2);
  QCOMPARE(start({"--no-sandbox"}, "", ""), 2);
  QCOMPARE(start({"--ignore-certificate-errors"}, "", ""), 2);
  // --help ends at once when nothing is refused.
  QCOMPARE(start({"--help"}, "", ""), 0);
  QCOMPARE(start({"--allow-unsafe-flags", "--help"}, flags, "--no-sandbox"), 0);
}

void BrowserTests::addressBar() {
  QCOMPARE(urls::displayHost("xn--80ak6aa92e.com"), "xn--80ak6aa92e.com");  // Cyrillic "apple"
  QCOMPARE(urls::displayHost("аpple.com"), "xn--pple-43d.com");             // one Cyrillic а
  QCOMPARE(urls::displayHost("xn--mnchen-3ya.de"), "münchen.de");
  QCOMPARE(urls::displayHost("пример.рф"), "пример.рф");
  QCOMPARE(urls::displayHost("例え.jp"), "例え.jp");
  QCOMPARE(urls::registrableDomain("a.b.example.co.uk"), "example.co.uk");
  QCOMPARE(urls::registrableDomain("x.github.io"), "x.github.io");
  QCOMPARE(urls::displayUrl(QUrl("https://user:pw@аpple.com/p")), "https://xn--pple-43d.com/p");
  QCOMPARE(BrowserWindow::fromUserInput("javascript:alert(1)").host(), "duckduckgo.com");

  Server s;
  s.routes["/"] = html("x");
  auto* w = window();
  auto* chip = w->findChild<QLabel*>("security");
  QVERIFY(load(w->current(), s.url("https", "sub.site.test")));
  QTRY_COMPARE(chip->text(), "Secure · sub.<b>site.test</b>");
  Policy::instance()->set(Policy::HttpsOnly, false);
  QVERIFY(load(w->current(), s.url("http", "site.test")));
  QTRY_COMPARE(chip->text(), "Not secure · <b>site.test</b>");
  QVERIFY(load(w->current(), BrowserWindow::newTabUrl()));
  QTRY_VERIFY(!chip->isVisible());
}

void BrowserTests::downloads() {
  QCOMPARE(downloads::sanitize("../../.bashrc"), "bashrc");
  QCOMPARE(downloads::sanitize("..\\a\x01.txt"), "a.txt");
  QCOMPARE(downloads::sanitize(QString("photo") + QChar(0x202E) + "gpj.exe"), "photogpj.exe");
  QCOMPARE(downloads::sanitize("..."), "download");
  QVERIFY(downloads::sanitize(QString(400, 'a') + ".pdf").endsWith(".pdf"));
  QVERIFY(downloads::sanitize(QString(400, 'a') + ".pdf").toUtf8().size() <= 200);
  QVERIFY(downloads::risky("a.PDF.exe") && downloads::risky("x.tar.gz") &&
          downloads::risky("noext") && !downloads::risky("a.pdf"));

  Server s;
  auto file = [](const QByteArray& name, const QByteArray& body) {
    return Reply{body, "application/octet-stream",
                 {"Content-Disposition: attachment; filename=\"" + name + "\""}, 200};
  };
  s.routes["/txt"] = file("note.txt", "new");
  s.routes["/sh"] = file("run.sh", "echo");
  s.routes["/up"] = file("../../evil.txt", "evil");
  auto* w = window();
  const QString dir = env().home + "/Downloads";
  QDir().mkpath(dir);
  QFile old(dir + "/note.txt");
  QVERIFY(old.open(QIODevice::WriteOnly));
  old.write("old");
  old.close();
  auto contents = [&](const QString& name) {
    QFile f(dir + "/" + name);
    return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
  };

  w->current()->load(s.url("https", "site.test", "/txt"));
  QTRY_COMPARE(contents("note (1).txt"), "new");
  QCOMPARE(contents("note.txt"), "old");
  QVERIFY(env().asked.isEmpty());
  char origin[512] = {};
  const QByteArray path = QFile::encodeName(dir + "/note (1).txt");
  QTRY_VERIFY(getxattr(path.constData(), "user.xdg.origin.url", origin, sizeof origin - 1) > 0);
  QCOMPARE(QByteArray(origin), s.url("https", "site.test", "/txt").toEncoded());
  QVERIFY(!(QFile::permissions(dir + "/note (1).txt") & QFileDevice::ExeOwner));

  env().downloadAnswer = false;
  w->current()->load(s.url("https", "site.test", "/sh"));
  QTRY_COMPARE(env().asked.size(), 1);
  QCOMPARE(env().asked[0], "download run.sh");
  QTest::qWait(400);
  QVERIFY(!QFile::exists(dir + "/run.sh"));
  env().downloadAnswer = true;
  w->current()->load(s.url("https", "site.test", "/sh"));
  QTRY_COMPARE(contents("run.sh"), "echo");

  w->current()->load(s.url("https", "site.test", "/up"));
  QTRY_VERIFY(!QDir(dir).entryList({"*evil*"}).isEmpty());
  QVERIFY(!QFile::exists(env().home + "/evil.txt"));
  QVERIFY(w->findChild<QToolButton*>() != nullptr);
}

void BrowserTests::privateWindow() {
  Server s;
  s.routes["/"] = html("<title>secretvisit</title><script>"
                       "localStorage.k = 'MARK' + 'STORAGE';"
                       "document.cookie = 'c=MARK' + 'COOKIE; max-age=999'</script>",
                       {"Set-Cookie: h=MARKHEADER; Max-Age=999; Secure"});
  s.routes["/read"] = html("x");
  {
    auto* p = window(true);
    QVERIFY(p->isPrivate());
    QVERIFY(p->current()->page()->profile()->isOffTheRecord());
    QVERIFY(load(p->current(), s.url("https", "site.test")));
    QCOMPARE(js(page(p), "localStorage.k").toString(), "MARKSTORAGE");
    p->close();
  }
  QTRY_VERIFY(!env().app->hasPrivateProfile());
  Store::instance()->clearHistory();

  // A new private window starts empty.
  auto* again = window(true);
  QVERIFY(load(again->current(), s.url("https", "site.test", "/read")));
  QCOMPARE(js(page(again), "localStorage.k || 'none'").toString(), "none");
  QVERIFY(!s.last("/read").headers.contains("cookie"));
  again->close();
  QTRY_VERIFY(!env().app->hasPrivateProfile());

  QVERIFY(Store::instance()->suggest("site.test").isEmpty());
  delete env().app;
  env().app = nullptr;
  QTest::qWait(300);
  for (const char* mark : {"MARKSTORAGE", "MARKCOOKIE", "MARKHEADER", "secretvisit"}) {
    QCOMPARE(findOnDisk(env().home, mark), QString());
  }
  env().app = new App;
}

void BrowserTests::clearOnExit() {
  Server s;
  s.routes["/set"] = html("<script>localStorage.k = 'kept'</script>",
                          {"Set-Cookie: c=1; Max-Age=999; Secure"});
  s.routes["/read"] = html("x");
  const QUrl set = s.url("https", "site.test", "/set");
  const QUrl read = s.url("https", "site.test", "/read");
  auto visit = [&](const QUrl& url) {
    auto* w = window();
    const bool ok = load(w->current(), url);
    const QString value = js(page(w), "localStorage.k || 'none'").toString();
    return ok ? value : QString("failed");
  };
  QCOMPARE(env().app->profile()->persistentStoragePath(), App::storageDir());
  QCOMPARE(env().app->profile()->cachePath(), App::cacheDir());

  // Without the setting it all survives a restart.
  QCOMPARE(visit(set), "kept");
  QTest::qWait(1000);
  restartApp();
  QCOMPARE(visit(read), "kept");
  QVERIFY(s.last("/read").headers.value("cookie").contains("c=1"));

  Policy::instance()->set(Policy::ClearOnExit, true);
  restartApp();
  QCOMPARE(visit(read), "none");
  QVERIFY(!s.last("/read").headers.contains("cookie"));
  QVERIFY(Store::instance()->suggest("site.test").size() == 1);  // this run's visit
  delete env().app;
  env().app = nullptr;
  // (The network process may still flush its state file here; the next start,
  // and main() after Qt has shut down, remove it.)
  QVERIFY(!QDir(App::storageDir() + "/Local Storage").exists());
  QVERIFY(!QFile::exists(App::storageDir() + "/Cookies"));
  QVERIFY(Store::instance()->suggest("site.test").isEmpty());
  env().app = new App;
}

// The real binary, closed by its page: nothing of the visit is left.
void BrowserTests::clearOnExitBinary() {
  Server s;
  s.routes["/"] = html("<script>localStorage.k = 'x'; setTimeout(() => close(), 800)</script>",
                       {"Set-Cookie: c=1; Max-Age=999"});
  Policy::instance()->set(Policy::ClearOnExit, true);
  delete env().app;
  env().app = nullptr;
  QSettings().sync();
  QProcess p;
  // The harness's own host mapping is a switch the browser refuses.
  p.start(BROWSER_BINARY, {"--allow-unsafe-flags", s.url("http", "localhost").toString()});
  QTRY_COMPARE_WITH_TIMEOUT(p.state(), QProcess::NotRunning, 20000);
  QCOMPARE(p.exitCode(), 0);
  QCOMPARE(s.count("/"), 1);
  QVERIFY(!QDir(App::storageDir()).exists());
  QVERIFY(!QDir(App::cacheDir()).exists());
  env().app = new App;
}

// Over the real socket.
void BrowserTests::ipc() {
  Server s;
  s.routes["/"] = html("<title>sent</title>");
  env().app->serve();
  auto* w = window();
  auto* tabs = w->findChild<QTabBar*>();
  const int before = tabs->count();
  QFile socket(launch::socketPath());
  QVERIFY(socket.exists());
  QVERIFY(!(socket.permissions() & (QFileDevice::ReadOther | QFileDevice::WriteOther)));

  QVERIFY(launch::forwardToRunning({"javascript:alert(1)", "data:text/html,x",
                                    "chrome://gpu", "forge://wallpaper/light",
                                    "view-source:https://a.test/"}));
  QTest::qWait(400);
  QCOMPARE(tabs->count(), before);
  const QUrl url = s.url("https", "site.test");
  QVERIFY(launch::forwardToRunning({"javascript:alert(1)", url.toString()}));
  QTRY_COMPARE(tabs->count(), before + 1);
  QTRY_COMPARE(s.count("/"), 1);
  QCOMPARE(launch::acceptedUrls("file:///etc/hostname\nhttp://a.test/\nnonsense").size(), 2);

  // A private window is asked for over the socket, not by a second process.
  QVERIFY(launch::forwardToRunning({url.toString()}, true));
  QTRY_VERIFY(env().app->activeWindow(true) != nullptr);
  QTRY_COMPARE(s.count("/"), 2);
}

void BrowserTests::tabsAndSession() {
  Server s;
  for (const char* p : {"/1", "/2", "/3"}) s.routes[p] = html(QByteArray("<title>") + p + "</title>");
  auto url = [&](const char* p) { return s.url("https", "site.test", p).toString(); };
  BrowserWindow* w = env().app->openWindow({url("/1"), url("/2")});
  auto* tabs = w->findChild<QTabBar*>();
  QCOMPARE(tabs->count(), 2);
  QTRY_COMPARE(tabs->tabText(1), "/2");
  w->addTab(QUrl(url("/3")));
  QTRY_COMPARE(w->tabUrls().size(), 3);
  QTRY_COMPARE(w->current()->title(), "/3");
  emit tabs->tabCloseRequested(tabs->currentIndex());
  QCOMPARE(tabs->count(), 2);
  for (QAction* a : w->actions()) {
    if (a->text() == "Reopen closed tab") a->trigger();
  }
  QCOMPARE(tabs->count(), 3);
  QTRY_COMPARE(w->current()->title(), "/3");

  // Every tab has room: the bar once shrank with each new tab until none showed.
  for (int i = 0; i < 3; i++) w->addTab();
  QTRY_VERIFY(tabs->tabRect(0).left() >= 0 &&
              tabs->tabRect(tabs->count() - 1).right() <= tabs->width());
  for (int i = 0; i < 3; i++) emit tabs->tabCloseRequested(tabs->currentIndex());
  QCOMPARE(tabs->count(), 3);

  // A private window's tabs are never saved.
  auto* p = env().app->openWindow({url("/1")}, true);
  p->close();
  QVERIFY(!QSettings().contains("session/tabs"));
  w->close();
  const QStringList saved = QSettings().value("session/tabs").toStringList();
  QCOMPARE(saved.size(), 3);
  BrowserWindow* restored = env().app->openWindow(launch::acceptedUrls(saved.join('\n').toUtf8()));
  QCOMPARE(restored->findChild<QTabBar*>()->count(), 3);
}

void BrowserTests::shields() {
  Server s;
  s.routes["/"] = html("x");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  auto* menu = w->findChild<QMenu*>("shieldsMenu");
  auto toggle = [&](const QString& name) {
    emit menu->aboutToShow();
    for (QAction* a : menu->actions()) {
      if (a->text() == name) {
        a->toggle();
        return true;
      }
    }
    return false;
  };
  Policy* policy = Policy::instance();
  for (const auto& [name, shield] :
       {std::pair{"Block third-party cookies", Shield::ThirdPartyCookies},
        std::pair{"Upgrade to HTTPS", Shield::Https},
        std::pair{"Fingerprint protection", Shield::Fingerprint}}) {
    QVERIFY(policy->on(shield, "site.test"));
    QVERIFY(toggle(name));
    QVERIFY(!policy->on(shield, "www.site.test"));
    QVERIFY(policy->on(shield, "a.test"));
    QVERIFY(toggle(name));
    QVERIFY(policy->on(shield, "site.test"));
  }
  QVERIFY(toggle("Block ads and trackers"));
  QVERIFY(env().app->blocker()->allowedOn("site.test"));

  // Choices made privately aren't written down.
  policy->setSite(Shield::Https, "b.test", false, false);
  QVERIFY(!QSettings().value("shields/httpsOff").toStringList().contains("b.test"));
}

void BrowserTests::widevine() {
  if (QFile::exists("/usr/lib/chromium/WidevineCdm/_platform_specific/linux_x64/libwidevinecdm.so")) {
    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "");
    launch::useSystemWidevine();
    QVERIFY(qgetenv("QTWEBENGINE_CHROMIUM_FLAGS").startsWith("--widevine-path=/usr/lib/chromium/"));
    return;
  }
  const QString cdm = env().home +
                      "/.local/lib/WidevineCdm/_platform_specific/linux_x64/libwidevinecdm.so";
  QDir().mkpath(cdm.section('/', 0, -2));
  QFile f(cdm);
  QVERIFY(f.open(QIODevice::WriteOnly));
  qputenv("QTWEBENGINE_CHROMIUM_FLAGS", "--disable-gpu");
  launch::useSystemWidevine();
  const QByteArray flags = qgetenv("QTWEBENGINE_CHROMIUM_FLAGS");
  QVERIFY(flags.startsWith("--disable-gpu --widevine-path="));
  launch::setChromiumFlags();
  QVERIFY(qgetenv("QTWEBENGINE_CHROMIUM_FLAGS").contains("--widevine-path="));
  QVERIFY(launch::unsafeRequest({}).isEmpty());
}

// The collapsed strip opened over the page: one even surface, with nothing of
// the page (or of the strip's placeholder) showing through, and no row moving
// away from under the pointer.
void BrowserTests::verticalTabs() {
  Server s;
  s.routes["/"] = html("<title>Bright</title><style>html{background:#fff}</style>");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  for (QAction* a : w->findChildren<QAction*>()) {
    if (a->text() == "Vertical tabs") a->trigger();
  }
  auto* sidebar = w->findChild<TabSidebar*>();
  auto* list = sidebar->findChild<QListWidget*>();
  const QString shots = qEnvironmentVariable("FORGE_TEST_SHOTS");
  auto shot = [&](const QString& name) {
    const QImage img = w->grab().toImage();
    if (!shots.isEmpty()) img.save(shots + "/" + name + ".png");
    return img;
  };
  // The colours along a line below the rows, inside the sidebar's border.
  auto colours = [&](const QImage& img) {
    QSet<QRgb> seen;
    const QPoint at = sidebar->mapTo(w, QPoint(0, sidebar->height() / 2));
    for (int x = 1; x < sidebar->width() - 2; x++) seen << img.pixel(at + QPoint(x, 0));
    return seen;
  };
  auto rowTop = [&] {
    return list->viewport()->mapTo(w, list->visualItemRect(list->item(0)).topLeft()).y();
  };

  sidebar->setMode(TabSidebar::Expanded);
  QTest::qWait(300);
  const auto docked = colours(shot("expanded"));
  QCOMPARE(docked.size(), 1);
  QCOMPARE(qAlpha(*docked.begin()), 255);

  sidebar->setMode(TabSidebar::Collapsed);
  QTest::qWait(300);
  shot("collapsed");
  const int top = rowTop();
  const int narrow = sidebar->width();
  QMetaObject::invokeMethod(sidebar, "peek");
  QTRY_VERIFY(sidebar->width() > narrow + 60);
  shot("opening");
  QTest::qWait(500);
  QCOMPARE(colours(shot("open")), docked);
  QCOMPARE(rowTop(), top);

  sidebar->setMode(TabSidebar::AutoHide);
  sidebar->show();
  sidebar->move(0, 0);
  sidebar->raise();
  QTest::qWait(100);
  QCOMPARE(colours(shot("autohide")), docked);
}

// The profile of the browser's old name is found, whatever is there.
void BrowserTests::oldProfile() {
  QTemporaryDir dir;
  qputenv("XDG_DATA_HOME", (dir.path() + "/data").toLocal8Bit());
  qputenv("XDG_CONFIG_HOME", (dir.path() + "/config").toLocal8Bit());
  const auto make = [&](const QString& path) { QVERIFY(QDir().mkpath(dir.path() + "/" + path)); };
  QCOMPARE(launch::profileName(), QString("prospector"));  // neither
  QVERIFY(!QFileInfo::exists(dir.path() + "/data/forgeos/prospector"));
  make("data/forgeos/forge-browser");
  QCOMPARE(launch::profileName(), QString("forge-browser"));  // only the old
  make("data/forgeos/prospector");
  QCOMPARE(launch::profileName(), QString("prospector"));  // both
  QDir(dir.path() + "/data").removeRecursively();
  make("data/forgeos");
  QVERIFY(QFile::link(dir.path() + "/away", dir.path() + "/data/forgeos/forge-browser"));
  QCOMPARE(launch::profileName(), QString("forge-browser"));  // a link, even dangling
  QDir(dir.path() + "/data").removeRecursively();
  make("config/forgeos");
  QFile conf(dir.path() + "/config/forgeos/forge-browser.conf");
  QVERIFY(conf.open(QIODevice::WriteOnly));
  QCOMPARE(launch::profileName(), QString("forge-browser"));  // settings alone
  qunsetenv("XDG_DATA_HOME");
  qunsetenv("XDG_CONFIG_HOME");
}
