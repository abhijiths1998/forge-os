// Regression tests for the second review: the cookie vault's corners, core
// dumps, full screen, lookalike names, prompts and tooltips. All made-up data.
#include <QAction>
#include <QApplication>
#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QLabel>
#include <QLineEdit>
#include <QWebEngineHistory>
#include <QProcess>
#include <QTabBar>
#include <QTextDocument>
#include <QThread>
#include <QTimer>
#include <QWebEngineUrlRequestInterceptor>
#include <QWebEngineCookieStore>
#include <QWebEngineProfile>
#include <QWebEngineView>

#include <sqlite3.h>

#include <csignal>
#include <sys/resource.h>

#include "adblock.h"
#include "app.h"
#include "bookmarks.h"
#include "browserwindow.h"
#include "cookievault.h"
#include "downloads.h"
#include "harness.h"
#include "launch.h"
#include "policy.h"
#include "safety.h"
#include "urls.h"
#include "webpage.h"

namespace {

Reply html(const QByteArray& body, QList<QByteArray> headers = {}) {
  return {"<!doctype html><meta charset=utf-8>" + body, "text/html", headers, 200};
}

QByteArray contents(const QString& path) {
  QFile f(path);
  return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
}

void stop() {
  delete env().app;
  env().app = nullptr;
  QCoreApplication::processEvents();
}

void start() { env().app = new App; }

QString sent(BrowserWindow* w, Server& s, const QString& path = "/read") {
  const int before = s.count(path);
  if (!load(w->current(), s.url("https", "site.test", path)) || s.count(path) == before) {
    return "no load";
  }
  QStringList pairs;
  for (const QByteArray& pair : s.last(path).headers.value("cookie").split(';')) {
    if (!pair.trimmed().isEmpty()) pairs << pair.trimmed();
  }
  pairs.sort();
  return pairs.join(' ');
}

QString notice(BrowserWindow* w) {
  auto* label = w->findChild<QLabel*>("notice");
  return label && label->isVisible() ? label->text() : QString();
}

// An old engine database: host site.test, Secure, a day in 2096.
void makeDatabase(const QList<std::pair<QByteArray, QByteArray>>& cookies) {
  QDir().mkpath(CookieVault::legacyPath().section('/', 0, -2));
  QFile::remove(CookieVault::legacyPath());
  sqlite3* db = nullptr;
  QVERIFY(sqlite3_open(QFile::encodeName(CookieVault::legacyPath()).constData(), &db) == SQLITE_OK);
  QByteArray sql =
      "CREATE TABLE cookies(host_key TEXT, top_frame_site_key TEXT, name TEXT, value TEXT,"
      " encrypted_value BLOB, path TEXT, expires_utc INTEGER, is_secure INTEGER,"
      " is_httponly INTEGER, has_expires INTEGER, samesite INTEGER);";
  for (const auto& [name, value] : cookies) {
    char* one = sqlite3_mprintf(
        "INSERT INTO cookies VALUES('site.test','',%Q,%Q,x'','/',%lld,1,0,1,1);",
        name.constData(), value.constData(), (4000000000LL + 11644473600LL) * 1000000);
    sql += one;
    sqlite3_free(one);
  }
  QVERIFY(sqlite3_exec(db, sql.constData(), nullptr, nullptr, nullptr) == SQLITE_OK);
  sqlite3_close(db);
}

QString rows() {
  QProcess p;
  p.start("sqlite3", {CookieVault::legacyPath(),
                      "select name||'='||value from cookies order by 1"});
  p.waitForFinished(5000);
  return QString::fromUtf8(p.readAllStandardOutput()).split('\n', Qt::SkipEmptyParts).join(' ');
}

QNetworkCookie cookie(const QByteArray& name, const QByteArray& value) {
  QNetworkCookie c(name, value);
  c.setDomain("site.test");
  c.setPath("/");
  c.setSecure(true);
  return c;
}

QStringList vaultNames() {
  QStringList out;
  for (const QNetworkCookie& c : env().app->vault()->cookies()) {
    out << QString::fromUtf8(c.name());
  }
  out.sort();
  return out;
}

void saveOne(Server& s) {
  s.routes["/one"] = html("x", {"Set-Cookie: c=MARKONE; Max-Age=999; Secure"});
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test", "/one")));
  QTRY_VERIFY(QFile::exists(CookieVault::path()));
  stop();
}

void folderWritable(const QString& folder, bool on) {
  auto mode = QFileDevice::ReadOwner | QFileDevice::ExeOwner;
  QVERIFY(QFile::setPermissions(folder, on ? mode | QFileDevice::WriteOwner : mode));
}

QString vaultFolder() { return CookieVault::path().section('/', 0, -2); }

struct Browser : QProcess {
  Browser(const QString& url) {
    start(BROWSER_BINARY, {"--allow-unsafe-flags", url});
  }
  ~Browser() override {
    if (state() != NotRunning) {
      terminate();
      if (!waitForFinished(5000)) kill();
      waitForFinished(5000);
    }
  }
};

// `pid` and every process under it.
QList<qint64> family(qint64 pid) {
  QList<qint64> out{pid};
  for (int i = 0; i < out.size(); i++) {
    for (const QString& dir : QDir("/proc").entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
      const QByteArray stat = contents("/proc/" + dir + "/stat");
      const QList<QByteArray> after = stat.mid(stat.lastIndexOf(')') + 2).split(' ');
      if (after.size() > 1 && after[1].toLongLong() == out[i]) out << dir.toLongLong();
    }
  }
  return out;
}

// Takes its time over every plain request, as a busy machine would: whatever
// the engine has already set off goes out meanwhile.
class Slow : public QWebEngineUrlRequestInterceptor {
 public:
  using QWebEngineUrlRequestInterceptor::QWebEngineUrlRequestInterceptor;
  void interceptRequest(QWebEngineUrlRequestInfo& info) override {
    const QString scheme = info.requestUrl().scheme();
    if (scheme == "http" || scheme == "ws") QThread::msleep(400);
  }
};

QByteArray plainHits(const Server& s) {
  QByteArray out;
  for (const Hit& h : s.hits) {
    if (!h.tls) out += h.host.toUtf8() + h.path.toUtf8() + ' ';
  }
  return out;
}

}  // namespace

// 1: the old database is still on disk, is said to be, and a sign-out sticks.
void HardeningTests::legacyLogoutNoKeyring() {
  Server s;
  s.routes["/read"] = html("x");
  s.routes["/refresh"] = html("x", {"Set-Cookie: keep=MARKKEEP; Max-Age=999; Secure; Path=/"});
  s.routes["/out"] = html("x", {"Set-Cookie: gone=; Max-Age=0; Secure; Path=/",
                                "Set-Cookie: swap=MARKNEW; Max-Age=999; Secure; Path=/",
                                "Set-Cookie: new=MARKADDED; Max-Age=999; Secure; Path=/"});
  stop();
  makeDatabase({{"gone", "MARKGONE"}, {"keep", "MARKKEEP"}, {"swap", "MARKOLD"}});
  start();
  auto* w = window();
  QVERIFY(notice(w).contains("still on disk, unencrypted"));
  QVERIFY(load(w->current(), s.url("https", "site.test", "/refresh")));
  QVERIFY(load(w->current(), s.url("https", "site.test", "/out")));
  // Gone and replaced rows go; nothing is ever added.
  QTRY_COMPARE(rows(), "keep=MARKKEEP");
  stop();
  start();
  w = window();
  QCOMPARE(sent(w, s), "keep=MARKKEEP");
}

// 2: two launches at once must not both run on one profile.
void HardeningTests::twoLaunches() {
  Server s;
  s.tls = false;
  s.routes["/a"] = html("a");
  s.routes["/b"] = html("b");
  s.routes["/c"] = html("c");
  const auto url = [&](const char* path) {
    return QString("http://localhost:%1%2").arg(s.serverPort()).arg(path);
  };
  stop();
  {
    Browser a(url("/a")), b(url("/b"));
    QTRY_COMPARE_WITH_TIMEOUT(s.count("/a"), 1, 25000);
    QTRY_COMPARE_WITH_TIMEOUT(s.count("/b"), 1, 25000);
    QTRY_VERIFY(a.state() == QProcess::NotRunning || b.state() == QProcess::NotRunning);
    QTest::qWait(1500);
    Browser* winner = a.state() == QProcess::Running ? &a : &b;
    Browser* loser = winner == &a ? &b : &a;
    QCOMPARE(winner->state(), QProcess::Running);
    QCOMPARE(loser->state(), QProcess::NotRunning);
    QCOMPARE(loser->exitCode(), 0);
    // A crash leaves its lock file and socket behind: neither blocks a start.
    winner->kill();
    QVERIFY(winner->waitForFinished(5000));
    QVERIFY(QFile::exists(launch::ProfileLock::path()));
    Browser c(url("/c"));
    QTRY_COMPARE_WITH_TIMEOUT(s.count("/c"), 1, 25000);
    QCOMPARE(c.state(), QProcess::Running);
  }
  start();
}

// 2: only the holder of the lock may write.
void HardeningTests::lockHeldElsewhere() {
  Server s;
  saveOne(s);
  const QByteArray vault = contents(CookieVault::path());
  s.routes["/two"] = html("x", {"Set-Cookie: n=MARKTWO; Max-Age=999; Secure"});
  {
    launch::ProfileLock other;
    QVERIFY(other.tryLock());
    start();
    auto* w = window();
    QVERIFY(load(w->current(), s.url("https", "site.test", "/two")));
    QTest::qWait(2000);
    env().app->clearData();
    stop();
  }
  QCOMPARE(contents(CookieVault::path()), vault);
  start();
}

// 3: a database that can't be deleted is reported, and tried again.
void HardeningTests::legacyRemovalFails() {
  Server s;
  s.routes["/read"] = html("x");
  s.routes["/two"] = html("x", {"Set-Cookie: n=MARKTWO; Max-Age=999; Secure"});
  stop();
  makeDatabase({{"c", "MARKKEPT"}});
  const QString folder = CookieVault::legacyPath().section('/', 0, -2);
  folderWritable(folder, false);
  start();
  auto* w = window();
  QTRY_VERIFY(notice(w).contains("couldn't be deleted"));
  QVERIFY(notice(w).contains("unencrypted"));
  QVERIFY(QFile::exists(CookieVault::legacyPath()));
  folderWritable(folder, true);
  QVERIFY(load(w->current(), s.url("https", "site.test", "/two")));
  QTRY_VERIFY(!QFile::exists(CookieVault::legacyPath()));
}

// Killed between writing the vault and removing the database: both are there.
void HardeningTests::legacyInterrupted() {
  Server s;
  s.routes["/read"] = html("x");
  stop();
  makeDatabase({{"c", "MARKKEPT"}});
  const QByteArray database = contents(CookieVault::legacyPath());
  start();
  window();
  QVERIFY(QFile::exists(CookieVault::path()));
  stop();
  QFile f(CookieVault::legacyPath());
  QVERIFY(f.open(QIODevice::WriteOnly));
  f.write(database);
  f.close();
  start();
  auto* w = window();
  QVERIFY(!QFile::exists(CookieVault::legacyPath()));
  QCOMPARE(sent(w, s), "c=MARKKEPT");
  QCOMPARE(vaultNames(), QStringList{"c"});
}

// 4: nothing of the browser's memory goes into a crash dump.
void HardeningTests::coreDumpsOff() {
  Server s;
  s.tls = false;
  s.routes["/"] = html("x");
  stop();
  {
    Browser b(QString("http://localhost:%1/").arg(s.serverPort()));
    QTRY_COMPARE(s.count("/"), 1);
    const QList<qint64> all = family(b.processId());
    QVERIFY(all.size() > 2);  // the zygote, the engine's processes
    int seen = 0;
    for (const qint64 pid : all) {
      const QString proc = QString("/proc/%1/").arg(pid);
      const QByteArray limits = contents(proc + "limits");
      if (limits.isEmpty()) continue;  // gone, or its own namespace's
      seen++;
      const qsizetype at = limits.indexOf("Max core file size");
      const QByteArray line = limits.mid(at, limits.indexOf('\n', at) - at).simplified();
      QCOMPARE(line, QByteArray("Max core file size 0 0 bytes"));
      const QByteArray filter = contents(proc + "coredump_filter");
      if (!filter.isEmpty()) QCOMPARE(filter.trimmed(), QByteArray("00000000"));
    }
    QVERIFY(seen > 2);
  }
  start();
}

// 5: the tab that had the screen is closed or left.
void HardeningTests::fullScreenTabGone() {
  Server s;
  s.routes["/"] = html("<button id=b style='width:200px;height:80px' "
                       "onclick='document.documentElement.requestFullscreen()'>f</button>");
  auto* w = window();
  auto* chrome = w->findChild<QWidget*>("forgeChrome");
  for (const bool close : {true, false}) {
    w->addTab(s.url("https", "site.test"));
    QTRY_VERIFY(!w->current()->page()->isLoading() && w->current()->url().host() == "site.test");
    clickPage(w->current(), "b");
    QTRY_VERIFY(w->isFullScreen());
    QVERIFY(!chrome->isVisible());
    if (close) {
      emit w->findChild<QTabBar*>()->tabCloseRequested(w->findChild<QTabBar*>()->currentIndex());
    } else {
      w->addTab();
    }
    QTRY_VERIFY(!w->isFullScreen());
    QVERIFY(chrome->isVisible());
    QVERIFY(!w->findChild<QLabel*>("fullScreenNotice") ||
            !w->findChild<QLabel*>("fullScreenNotice")->isVisible());
  }
}

// 6: names that pass for others stay punycode; real ones don't.
void HardeningTests::idnLookalikes() {
  const char* bad[] = {
      "ꓐꓮꓠꓗ.com",       // Lisu
      "ⲟⲟ.com",           // Coptic
      "ᎪᏟ.com",           // Cherokee
      "ԁԍ.com",           // Komi
      "ԁоg.ru",           // Komi and mixed, even at home
      "ѕсоре.com",        // all Cyrillic, outside its domains
      "οορ.com",          // all Greek
      "exampleノcom.jp",  // katakana slash
      "aンb.com", "aーb.com", "a・b.com", "ノ.com",
      "ạpple.com", "góogle.com", "ạpple-id.com", "micrọsoft.com",
  };
  for (const char* host : bad) {
    const QString shown = urls::displayHost(QString::fromUtf8(host));
    QVERIFY2(shown.contains("xn--"), host);
  }
  const char* good[] = {
      "münchen.de",  "пример.рф", "例え.jp",    "コーヒー.jp", "ぐーぐる.jp",
      "ラーメン.com", "ソニー.jp", "中国.cn",    "한국.kr",     "ελλάδα.gr",
      "café.fr",     "łódź.pl",   "việtnam.vn", "ѕсоре.ru",    "сера.рф",
  };
  for (const char* host : good) {
    QCOMPARE(urls::displayHost(QString::fromUtf8(host)), QString::fromUtf8(host));
  }
}

// 7: a refusal isn't asked again until the user does something.
void HardeningTests::externalFlood() {
  Server s;
  s.routes["/"] = html(
      "<a id=l href='mailto:a@example.org' style='display:block;width:200px;height:80px'>m</a>"
      "<script>setTimeout(() => setInterval(() => l.click(), 100), 300)</script>");
  env().externalAnswer = false;
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QTRY_COMPARE(env().asked.size(), 1);
  QTest::qWait(800);
  QCOMPARE(env().asked.size(), 1);
  // The page moving itself on doesn't lift it either.
  js(page(w), "location.href = '/?again'");
  QTest::qWait(1200);
  QCOMPARE(env().asked.size(), 1);
  // A click does, once.
  clickPage(w->current(), "l");
  QTRY_COMPARE(env().asked.size(), 2);
  QTest::qWait(1500);
  QCOMPARE(env().asked.size(), 2);
}

// 8 and the size cap: what couldn't be set again, or is absurd, isn't kept.
void HardeningTests::unstorableCookies() {
  window();
  auto* store = env().app->profile()->cookieStore();
  emit store->cookieAdded(cookie("", "a=b"));
  emit store->cookieAdded(cookie("big", QByteArray(5000, 'x')));
  emit store->cookieAdded(cookie("", "plain"));
  emit store->cookieAdded(cookie("ok", "1"));
  QCOMPARE(vaultNames(), (QStringList{"", "ok"}));
}

// 9: a later, different problem is told too.
void HardeningTests::noticeAgain() {
  Server s;
  saveOne(s);
  QFile f(CookieVault::path());
  QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
  f.write("damaged");
  f.close();
  start();
  auto* first = window();
  QVERIFY(notice(first).contains("couldn't be decrypted"));
  first->close();
  auto* w = window();
  QCOMPARE(notice(w), QString());  // the same one, said once
  folderWritable(vaultFolder(), false);
  QVERIFY(load(w->current(), s.url("https", "site.test", "/one")));
  QTRY_VERIFY_WITH_TIMEOUT(notice(w).contains("couldn't be saved"), 8000);
  folderWritable(vaultFolder(), true);
}

// 10: signed out before the saved cookies were read: they stay out.
void HardeningTests::logoutBeforeLoaded() {
  Server s;
  s.routes["/read"] = html("x");
  saveOne(s);
  CookieVault::keyWaitMs = 200;
  ::kill(env().keyringPid, SIGSTOP);
  start();
  auto* w = window();
  QNetworkCookie out = cookie("c", "");
  out.setExpirationDate(QDateTime::currentDateTimeUtc().addDays(-1));
  emit env().app->profile()->cookieStore()->cookieAdded(out);
  ::kill(env().keyringPid, SIGCONT);
  QTRY_COMPARE(notice(w), QString());
  QCOMPARE(vaultNames(), QStringList());
  QCOMPARE(sent(w, s), "");
  // And quitting doesn't wait for a keyring that never answers.
  stop();
  ::kill(env().keyringPid, SIGSTOP);
  CookieVault::keyWaitMs = 200;
  start();
  window();
  QElapsedTimer timer;
  timer.start();
  stop();
  ::kill(env().keyringPid, SIGCONT);
  QVERIFY(timer.elapsed() < 5000);
  start();
}

// 11: a window asked for while cookies are coming back waits for them.
void HardeningTests::windowDuringRestore() {
  Server s;
  s.routes["/read"] = html("x");
  saveOne(s);
  CookieVault::keyWaitMs = 5000;
  ::kill(env().keyringPid, SIGSTOP);
  start();
  QTimer::singleShot(300, this, [&] {
    env().app->openWindow({s.url("https", "site.test", "/read").toString()});
  });
  QTimer::singleShot(1500, this, [] { ::kill(env().keyringPid, SIGCONT); });
  window();
  QTRY_COMPARE(s.count("/read"), 1);
  QCOMPARE(s.last("/read").headers.value("cookie"), QByteArray("c=MARKONE"));
}

// 12
void HardeningTests::riskyTypes() {
  for (const char* name : {"a.flatpak", "a.flatpakref", "a.pyw", "a.pyz", "a.jnlp", "a.pyc",
                           "a.class", "a.csh", "a.ksh", "a.xpi", "a.crx", "a.out"}) {
    QVERIFY2(downloads::risky(name), name);
  }
  QVERIFY(!downloads::risky("a.png") && !downloads::risky("a.pdf"));
}

// 13: a page's title is shown as written, never read as markup.
void HardeningTests::titlesAreText() {
  const QString title = "<b>bold</b> & <img src=x> &amp;";
  Server s;
  s.routes["/"] = html("<title>&lt;b>bold&lt;/b> &amp; &lt;img src=x> &amp;amp;</title>");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  auto* tabs = w->findChild<QTabBar*>();
  QTRY_VERIFY(tabs->tabToolTip(0).contains("bold"));
  const auto shown = [](const QString& tip) {
    if (!Qt::mightBeRichText(tip)) return tip;
    QTextDocument d;
    d.setHtml(tip);
    return d.toPlainText().replace(QChar::Nbsp, ' ');
  };
  QCOMPARE(shown(tabs->tabToolTip(0)), title);
  for (auto* row : w->findChildren<QWidget*>()) {
    // A sidebar row may have the title cut short.
    if (row->toolTip().contains("bold")) QVERIFY(shown(row->toolTip()).startsWith("<b>bold</b> & <img src=x>"));
  }
}

// 13: a private window's new tab page keeps the history out.
void HardeningTests::privateNewTab() {
  Server s;
  s.routes["/"] = html("<title>VisitedOnce</title>x");
  Store::instance()->clearHistory();
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  const auto tiles = [](BrowserWindow* window) {
    if (!load(window->current(), BrowserWindow::newTabUrl())) return QString("no load");
    return js(window->current()->page(), "document.body.innerText").toString();
  };
  QTRY_VERIFY(tiles(w).contains("VisitedOnce"));
  auto* p = window(true);
  const QString privately = tiles(p);
  QVERIFY(privately != "no load" && !privately.contains("VisitedOnce"));
}

// Startup with many and large cookies, and the engine's limits.
void HardeningTests::manyCookies() {
  for (const int count : {0, 500, 5000}) {
    stop();
    CookieVault::wipe();
    QList<std::pair<QByteArray, QByteArray>> none;
    if (count) {
      makeDatabase(none);
      sqlite3* db = nullptr;
      QVERIFY(sqlite3_open(QFile::encodeName(CookieVault::legacyPath()).constData(), &db) ==
              SQLITE_OK);
      sqlite3_exec(db, "BEGIN", nullptr, nullptr, nullptr);
      for (int i = 0; i < count; i++) {
        // 40 to a host: the engine evicts past 180.
        char* one = sqlite3_mprintf(
            "INSERT INTO cookies VALUES('h%d.test','','n%d',%Q,x'','/',%lld,1,0,1,1)", i / 40, i,
            QByteArray(i % 100 ? 40 : 4000, 'v').constData(),
            (4000000000LL + 11644473600LL) * 1000000);
        QVERIFY(sqlite3_exec(db, one, nullptr, nullptr, nullptr) == SQLITE_OK);
        sqlite3_free(one);
      }
      sqlite3_exec(db, "COMMIT", nullptr, nullptr, nullptr);
      sqlite3_close(db);
    }
    for (const char* run : {"migrating", "from the vault"}) {
      QElapsedTimer timer;
      timer.start();
      start();
      env().app->openWindow({"about:blank"});
      const qint64 ms = timer.elapsed();
      QTest::qWait(1000);
      const qsizetype kept = env().app->vault()->cookies().size();
      qInfo() << "STARTUP" << count << "cookies," << run << ms << "ms, kept" << kept << "file"
              << QFile(CookieVault::path()).size();
      QVERIFY(ms < 8000);
      if (count == 500) QCOMPARE(kept, 500);
      if (count == 5000) QVERIFY(kept > 2000 && kept <= CookieVault::kMaxCookies);
      stop();
    }
  }
  start();
}

// An endless list is cut off and the old one stays.
void HardeningTests::hugeList() {
  Server s;
  s.tls = false;
  s.routes["/urlhaus"] = {"# huge\n" + QByteArray("0.0.0.0 bad.test\n").repeated(2100000),
                          "text/plain", {}, 200};
  SafetyList* safety = env().app->safety();
  QTRY_COMPARE(safety->size(), size_t(1));
  safety->setUrl("urlhaus.txt", QUrl(QString("http://127.0.0.1:%1/urlhaus").arg(s.serverPort())));
  const QString path = SafetyList::directory() + "/urlhaus.txt";
  const QByteArray old = contents(path);
  QFile f(path);
  QVERIFY(f.open(QIODevice::Append));
  QVERIFY(f.setFileTime(QDateTime::currentDateTime().addDays(-4),
                        QFileDevice::FileModificationTime));
  f.close();
  safety->update();
  QTRY_COMPARE_WITH_TIMEOUT(safety->lists().first().error, "the download was too large", 30000);
  QCOMPARE(contents(path), old);
}

// A write that fails part way (as on a full disk) leaves the vault as it was.
void HardeningTests::diskFull() {
  Server s;
  saveOne(s);
  const QByteArray vault = contents(CookieVault::path());
  start();
  auto* w = window();
  signal(SIGXFSZ, SIG_IGN);
  rlimit before{};
  getrlimit(RLIMIT_FSIZE, &before);
  rlimit tiny{64, before.rlim_max};
  setrlimit(RLIMIT_FSIZE, &tiny);
  emit env().app->profile()->cookieStore()->cookieAdded(cookie("more", QByteArray(200, 'x')));
  env().app->vault()->flush();
  setrlimit(RLIMIT_FSIZE, &before);
  QVERIFY(notice(w).contains("couldn't be saved"));
  QCOMPARE(contents(CookieVault::path()), vault);
  QCOMPARE(QDir(vaultFolder()).entryList({"cookies.vault*"}).size(), 1);
  // Room again: it is written.
  stop();
  QVERIFY(contents(CookieVault::path()) != vault);
  start();
}

// A redirect to plain HTTP: the engine starts it before the interceptors see
// it, so it has to be stopped before that.
void HardeningTests::redirectUpgrade() {
  Server s;
  const QByteArray port = QByteArray::number(s.serverPort());
  const auto to = [&](const QByteArray& url, int status = 302) {
    return Reply{"", "text/html", {"Location: " + url}, status};
  };
  s.routes["/hop"] = to("http://b.test:" + port + "/landed");
  s.routes["/landed"] = html("<title>landed</title>");
  s.routes["/loop"] = to("http://site.test:" + port + "/loop");
  s.routes["/post"] = to("http://b.test:" + port + "/landed");
  s.routes["/keep"] = to("http://b.test:" + port + "/landed", 307);
  s.routes["/local"] = to("http://localhost:" + port + "/here");
  s.routes["/here"] = html("<title>here</title>");
  s.routes["/strict"] = html("x", {"Set-Cookie: st=1; Secure; SameSite=Strict; Path=/",
                                   "Set-Cookie: lx=1; Secure; SameSite=Lax; Path=/"});
  s.routes["/form"] = html("<form method=post action=/post><input name=f value=MARKFORM></form>"
                           "<form method=post action=/keep><input name=f value=MARKFORM></form>");
  env().app->profile()->setUrlRequestInterceptor(new Slow(env().app->profile()));
  env().app->privateProfile()->setUrlRequestInterceptor(new Slow(env().app->privateProfile()));
  const auto settled = [](BrowserWindow* w, const QString& title) {
    return waitFor([&] {
      return w->current()->title() == title && !w->current()->page()->isLoading();
    });
  };

  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "b.test", "/strict")));
  w->current()->load(s.url("https", "site.test", "/hop"));
  QVERIFY(settled(w, "landed"));
  QCOMPARE(w->current()->url(), s.url("https", "b.test", "/landed"));
  QCOMPARE(plainHits(s), QByteArray());
  // The page it went through leaves no history behind.
  QCOMPARE(w->current()->history()->backItem().url(), s.url("https", "b.test", "/strict"));
  // As after any cross-site redirect: not the Strict ones.
  QCOMPARE(s.last("/landed").headers.value("cookie"), QByteArray("lx=1"));

  // In a private window too.
  auto* p = window(true);
  p->current()->load(s.url("https", "site.test", "/hop"));
  QVERIFY(settled(p, "landed"));
  QCOMPARE(plainHits(s), QByteArray());
  p->close();

  // After a form: 302 carries nothing on; 307 would, and is not sent in the
  // clear either.
  for (const int form : {0, 1}) {
    QVERIFY(load(w->current(), s.url("https", "site.test", "/form")));
    // The page on screen is the form, not the one still making way for it.
    QTRY_COMPARE(js(page(w), "document.forms.length").toInt(), 2);
    const int before = s.count("/landed");
    js(page(w), QString("document.forms[%1].submit()").arg(form));
    QTRY_COMPARE(s.count("/landed"), before + 1);
    QCOMPARE(plainHits(s), QByteArray());
    QVERIFY(settled(w, "landed"));
  }

  // While HTTPS is slow to answer, the empty page's address isn't shown.
  s.routes["/slowly"] = to("http://b.test:" + port + "/slow");
  Reply slow = html("<title>landed</title>");
  slow.delayMs = 2000;
  s.routes["/slow"] = slow;
  auto* bar = w->findChild<QLineEdit*>("forgeAddress");
  w->current()->load(s.url("https", "site.test", "/slowly"));
  QTRY_COMPARE(w->current()->url().scheme(), "data");
  QVERIFY2(!bar->text().contains("data:"), qPrintable(bar->text()));
  QVERIFY(settled(w, "landed"));

  // Round and round ends in the warning.
  w->current()->load(s.url("https", "site.test", "/loop"));
  QTRY_COMPARE_WITH_TIMEOUT(warning(w), "No secure connection", 15000);
  const int turns = s.count("/loop");
  QTest::qWait(1500);
  QCOMPARE(s.count("/loop"), turns);
  QVERIFY(turns < 5);
  QCOMPARE(plainHits(s), QByteArray());

  // Local names are left alone.
  w->current()->load(s.url("https", "site.test", "/local"));
  QVERIFY(settled(w, "here"));
  QCOMPARE(plainHits(s), "localhost/here ");
  s.hits.clear();

  // No HTTPS there: the warning, and the one-time way past it.
  Server old;
  old.tls = false;
  old.routes["/x"] = html("<title>old</title>");
  s.routes["/away"] = to("http://a.test:" + QByteArray::number(old.serverPort()) + "/x");
  w->current()->load(s.url("https", "site.test", "/away"));
  QTRY_COMPARE_WITH_TIMEOUT(warning(w), "No secure connection", 15000);
  QCOMPARE(old.hits.size(), 0);
  QVERIFY(pressWarningButton(w, "Continue once"));
  QVERIFY(settled(w, "old"));
  QCOMPARE(old.count("/x"), 1);

  // The shield off for a site means off for redirects to it.
  Policy::instance()->setSite(Shield::Https, "b.test", false, false);
  w->current()->load(s.url("https", "site.test", "/hop"));
  QVERIFY(settled(w, "landed"));
  QVERIFY(plainHits(s).contains("b.test/landed "));
}

// What a page loads for itself: redirected to plain HTTP from HTTPS.
void HardeningTests::redirectSubresources() {
  Server s;
  const QByteArray port = QByteArray::number(s.serverPort());
  for (const char* what : {"img", "script", "frame", "fetch", "style", "events", "file"}) {
    s.routes[QString("/go-") + what] = {
        "", "text/html", {"Location: http://b.test:" + port + "/plain-" + what}, 302};
  }
  s.routes["/"] = html(
      "<img src=/go-img><script src=/go-script></script><iframe src=/go-frame></iframe>"
      "<link rel=stylesheet href=/go-style>"
      "<a id=d download href=/go-file style='display:block;width:200px;height:80px'>d</a>"
      "<script>fetch('/go-fetch').catch(() => 0); new EventSource('/go-events');"
      "try { new WebSocket('ws://b.test:' + location.port + '/plain-ws'); } catch (e) {}"
      "</script>");
  env().app->profile()->setUrlRequestInterceptor(new Slow(env().app->profile()));
  env().downloadAnswer = false;
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  clickPage(w->current(), "d");
  QTest::qWait(3000);
  // The redirects were really taken on.
  for (const char* what : {"img", "script", "frame", "fetch", "style", "events"}) {
    QVERIFY2(s.count(QString("/go-") + what) > 0, what);
  }
  qInfo() << "plain requests:" << plainHits(s) << "download asked for" << s.count("/go-file");
  QCOMPARE(plainHits(s), QByteArray());
}
