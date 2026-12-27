// The cookie vault: cookies survive a restart, and nothing on disk gives them
// away. All values are made up.
#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QDir>
#include <QDirIterator>
#include <QElapsedTimer>
#include <QFile>
#include <QLabel>
#include <QProcess>
#include <QWebEngineView>

#include <sqlite3.h>

#include "app.h"
#include "browserwindow.h"
#include "cookievault.h"
#include "harness.h"
#include "policy.h"
#include "webpage.h"

namespace {

Reply html(const QByteArray& body, QList<QByteArray> headers = {}) {
  return {"<!doctype html><meta charset=utf-8>" + body, "text/html", headers, 200};
}

QString findOnDisk(const QString& dir, const QByteArray& needle) {
  QDirIterator it(dir, QDir::Files | QDir::Hidden, QDirIterator::Subdirectories);
  while (it.hasNext()) {
    QFile f(it.next());
    if (f.open(QIODevice::ReadOnly) && f.readAll().contains(needle)) return f.fileName();
  }
  return {};
}

QByteArray contents(const QString& path) {
  QFile f(path);
  return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
}

void overwrite(const QString& path, const QByteArray& data) {
  QDir().mkpath(path.section('/', 0, -2));
  QFile f(path);
  QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
  f.write(data);
}

void stop() {
  delete env().app;
  env().app = nullptr;
  QCoreApplication::processEvents();
}

void start() { env().app = new App; }

void restart() {
  stop();
  start();
}

// The cookie names a request for `path` carried, sorted.
QString sent(BrowserWindow* w, Server& s, const QString& path, const QString& host = "site.test",
             const QString& scheme = "https") {
  const int before = s.count(path);
  if (!load(w->current(), s.url(scheme, host, path)) || s.count(path) == before) return "no load";
  QStringList names;
  for (const QByteArray& pair : s.last(path).headers.value("cookie").split(';')) {
    if (!pair.trimmed().isEmpty()) names << pair.trimmed().split('=').first();
  }
  names.sort();
  return names.join(' ');
}

QString notice(BrowserWindow* w) {
  auto* label = w->findChild<QLabel*>("notice");
  return label && label->isVisible() ? label->text() : QString();
}

void serve(Server& s) {
  s.routes["/read"] = html("x");
  s.routes["/sub/x"] = html("x");
  s.routes["/one"] = html("x", {"Set-Cookie: c=MARKONE; Max-Age=999; Secure"});
  s.routes["/two"] = html("x", {"Set-Cookie: n=MARKTWO; Max-Age=999; Secure"});
}

// A visit that leaves cookie "c" in the vault.
void saveOne(Server& s) {
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test", "/one")));
  QTRY_VERIFY(QFile::exists(CookieVault::path()));
  stop();
}

// An old engine database, with the engine's own columns.
struct Row {
  const char *host, *partition, *name, *value, *path;
  int secure, httpOnly, sameSite;
  qint64 expires;  // Unix seconds, 0: a session cookie
};

void makeDatabase(const QList<Row>& rows) {
  QDir().mkpath(CookieVault::legacyPath().section('/', 0, -2));
  QFile::remove(CookieVault::legacyPath());
  sqlite3* db = nullptr;
  QVERIFY(sqlite3_open(QFile::encodeName(CookieVault::legacyPath()).constData(), &db) == SQLITE_OK);
  QByteArray sql =
      "CREATE TABLE cookies(creation_utc INTEGER, host_key TEXT, top_frame_site_key TEXT,"
      " name TEXT, value TEXT, encrypted_value BLOB, path TEXT, expires_utc INTEGER,"
      " is_secure INTEGER, is_httponly INTEGER, has_expires INTEGER, samesite INTEGER);";
  for (const Row& r : rows) {
    const qint64 expires = r.expires ? (r.expires + 11644473600LL) * 1000000 : 0;
    char* one = sqlite3_mprintf(
        "INSERT INTO cookies VALUES(0,%Q,%Q,%Q,%Q,x'',%Q,%lld,%d,%d,%d,%d);", r.host,
        r.partition, r.name, r.value, r.path, static_cast<long long>(expires), r.secure,
        r.httpOnly, r.expires ? 1 : 0, r.sameSite);
    sql += one;
    sqlite3_free(one);
  }
  QVERIFY(sqlite3_exec(db, sql.constData(), nullptr, nullptr, nullptr) == SQLITE_OK);
  sqlite3_close(db);
  overwrite(CookieVault::legacyPath() + "-journal", "");
}

constexpr qint64 kLater = 4000000000;  // 2096

}  // namespace

void CookieTests::cookieRestart() {
  Server s;
  serve(s);
  s.routes["/set"] = html("x", {
      "Set-Cookie: p=MARKPERSIST; Max-Age=999; Secure; HttpOnly; Path=/",
      "Set-Cookie: s=MARKSESSION; Path=/",
      "Set-Cookie: __Host-h=MARKHOST; Secure; Path=/",
      "Set-Cookie: d=MARKDOMAIN; Domain=site.test; Max-Age=999; Secure; Path=/",
      "Set-Cookie: deep=MARKPATH; Secure; Path=/sub",
      "Set-Cookie: brief=MARKBRIEF; Max-Age=1; Path=/"});
  Policy::instance()->set(Policy::HttpsOnly, false);
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test", "/set")));

  // Written while running, only encrypted, only for the user.
  QTRY_VERIFY(QFile::exists(CookieVault::path()));
  QTest::qWait(2000);
  QVERIFY(contents(CookieVault::path()).startsWith(QByteArray("FGCV\x01", 5)));
  QCOMPARE(QFile::permissions(CookieVault::path()) &
               (QFileDevice::ReadGroup | QFileDevice::WriteGroup | QFileDevice::ReadOther |
                QFileDevice::WriteOther | QFileDevice::ExeOwner),
           QFileDevice::Permissions());
  QCOMPARE(findOnDisk(env().home, "MARKPERSIST"), QString());
  QVERIFY(!QFile::exists(CookieVault::legacyPath()));
  QProcess tool;
  tool.start("secret-tool", {"search", "application", "forge-browser"});
  QVERIFY(tool.waitForFinished(5000));
  QVERIFY((tool.readAllStandardOutput() + tool.readAllStandardError())
              .contains("label = Prospector cookie key"));

  for (int run = 0; run < 2; run++) {  // and once restored, saved again
    restart();
    Policy::instance()->set(Policy::HttpsOnly, false);
    w = window();
    QCOMPARE(notice(w), QString());
    QCOMPARE(sent(w, s, "/read"), "__Host-h d p s");
    QCOMPARE(s.last("/read").headers.value("cookie").count("MARK"), 4);
    // HttpOnly stays out of the page's reach.
    const QString visible = js(page(w), "document.cookie").toString();
    QVERIFY(visible.contains("d=MARKDOMAIN") && !visible.contains("p="));
    QCOMPARE(sent(w, s, "/sub/x"), "__Host-h d deep p s");
    // Host-only ones don't become domain cookies.
    QCOMPARE(sent(w, s, "/read", "sub.site.test"), "d");
    // Secure ones stay off plain HTTP.
    QCOMPARE(sent(w, s, "/read", "site.test", "http"), "s");
  }
  stop();
  for (const char* mark : {"MARKPERSIST", "MARKSESSION", "MARKHOST", "MARKDOMAIN", "MARKPATH"}) {
    QCOMPARE(findOnDisk(env().home, mark), QString());
  }
  start();
}

void CookieTests::cookiePrivate() {
  Server s;
  serve(s);
  auto* p = window(true);
  QVERIFY(load(p->current(), s.url("https", "site.test", "/one")));
  p->close();
  QTRY_VERIFY(!env().app->hasPrivateProfile());
  QTest::qWait(2000);
  QVERIFY(!QFile::exists(CookieVault::path()));

  auto* w = window();
  QCOMPARE(sent(w, s, "/read"), "");
  QVERIFY(load(w->current(), s.url("https", "site.test", "/two")));
  auto* again = window(true);
  QCOMPARE(sent(again, s, "/read"), "");
  QVERIFY(load(again->current(), s.url("https", "site.test", "/one")));
  restart();
  w = window();
  QCOMPARE(sent(w, s, "/read"), "n");
  stop();
  QCOMPARE(findOnDisk(env().home, "MARKONE"), QString());
  start();
}

void CookieTests::cookieClear() {
  Server s;
  serve(s);
  saveOne(s);
  overwrite(CookieVault::path() + ".bad", "kept aside");
  start();
  auto* w = window();
  QCOMPARE(sent(w, s, "/read"), "c");
  env().app->clearData();
  QVERIFY(!QFile::exists(CookieVault::path()));
  QVERIFY(!QFile::exists(CookieVault::path() + ".bad"));
  QTest::qWait(2000);
  restart();
  w = window();
  QCOMPARE(sent(w, s, "/read"), "");

  QVERIFY(load(w->current(), s.url("https", "site.test", "/one")));
  QTRY_VERIFY(QFile::exists(CookieVault::path()));
  Policy::instance()->set(Policy::ClearOnExit, true);
  stop();
  QVERIFY(!QFile::exists(CookieVault::path()));
  start();
  w = window();
  QCOMPARE(sent(w, s, "/read"), "");
}

void CookieTests::cookieTampered() {
  Server s;
  serve(s);
  saveOne(s);
  QByteArray data = contents(CookieVault::path());
  data[data.size() - 1] = char(data[data.size() - 1] ^ 1);
  overwrite(CookieVault::path(), data);

  start();
  auto* w = window();
  QVERIFY(notice(w).contains("couldn't be decrypted"));
  QCOMPARE(contents(CookieVault::path() + ".bad"), data);
  QCOMPARE(sent(w, s, "/read"), "");
  QVERIFY(load(w->current(), s.url("https", "site.test", "/two")));
  restart();
  w = window();
  QCOMPARE(sent(w, s, "/read"), "n");
  QCOMPARE(contents(CookieVault::path() + ".bad"), data);
}

void CookieTests::cookieMigration() {
  Server s;
  serve(s);
  s.routes["/go"] = html("x");
  stop();
  makeDatabase({
      {"site.test", "", "strict", "MARKSTRICT", "/", 1, 1, 2, kLater},
      {"site.test", "", "lax", "MARKLAX", "/", 1, 0, 1, kLater},
      {"site.test", "", "none", "MARKNONE", "/", 1, 0, 0, kLater},
      {".site.test", "", "d", "MARKDOMAIN", "/", 1, 0, -1, kLater},
      {"site.test", "", "__Host-h", "MARKHOST", "/", 1, 0, 1, 0},
      {"site.test", "", "old", "MARKOLD", "/", 1, 0, 1, 1000},
      {"site.test", "https://a.test", "part", "MARKPART", "/", 1, 0, 0, kLater},
  });
  start();

  for (int run = 0; run < 2; run++) {
    auto* w = window();
    QCOMPARE(notice(w), QString());
    QVERIFY(QFile::exists(CookieVault::path()));
    QVERIFY(!QFile::exists(CookieVault::legacyPath()));
    QVERIFY(!QFile::exists(CookieVault::legacyPath() + "-journal"));
    QCOMPARE(sent(w, s, "/read"), "__Host-h d lax none strict");
    QCOMPARE(sent(w, s, "/read", "sub.site.test"), "d");
    // Arriving from another site: SameSite came along.
    QVERIFY(load(w->current(), s.url("https", "a.test", "/read")));
    const int before = s.count("/go");
    js(page(w), "location.href = '" + s.url("https", "site.test", "/go").toString() + "'");
    QTRY_COMPARE(s.count("/go"), before + 1);
    const QByteArray cross = s.last("/go").headers.value("cookie");
    QVERIFY(cross.contains("lax=") && cross.contains("none=") && !cross.contains("strict="));
    restart();
  }
  stop();
  for (const char* mark : {"MARKSTRICT", "MARKLAX", "MARKHOST", "MARKDOMAIN", "MARKOLD"}) {
    QCOMPARE(findOnDisk(env().home, mark), QString());
  }
  start();
}

void CookieTests::cookieMigrationFails() {
  Server s;
  serve(s);
  stop();
  makeDatabase({{"site.test", "", "c", "MARKKEPT", "/", 1, 0, 1, kLater}});
  const QByteArray database = contents(CookieVault::legacyPath());

  // The vault can't be written.
  const QString folder = CookieVault::path().section('/', 0, -2);
  const auto before = QFile::permissions(folder);
  QVERIFY(QFile::setPermissions(folder, QFileDevice::ReadOwner | QFileDevice::ExeOwner));
  start();
  auto* w = window();
  QVERIFY(notice(w).contains("unencrypted"));
  QCOMPARE(sent(w, s, "/read"), "c");  // signed in all the same
  stop();
  QVERIFY(QFile::setPermissions(folder, before));
  QCOMPARE(contents(CookieVault::legacyPath()), database);
  QVERIFY(!QFile::exists(CookieVault::path()));

  // Next time it works.
  start();
  w = window();
  QCOMPARE(sent(w, s, "/read"), "c");
  QVERIFY(!QFile::exists(CookieVault::legacyPath()));
  stop();

  // An unreadable database stays where it is.
  overwrite(CookieVault::legacyPath(), "not a database");
  start();
  w = window();
  QVERIFY(notice(w).contains("unencrypted"));
  QCOMPARE(sent(w, s, "/read"), "c");
  stop();
  QCOMPARE(contents(CookieVault::legacyPath()), QByteArray("not a database"));
  start();
}

void CookieTests::cookieLockedKeyring() {
  Server s;
  serve(s);
  saveOne(s);
  const QByteArray vault = contents(CookieVault::path());

  QDBusMessage lock = QDBusMessage::createMethodCall(
      "org.freedesktop.secrets", "/org/freedesktop/secrets", "org.freedesktop.Secret.Service",
      "Lock");
  lock << QVariant::fromValue(
      QList<QDBusObjectPath>{QDBusObjectPath("/org/freedesktop/secrets/collection/login")});
  QVERIFY(QDBusConnection::sessionBus().call(lock).type() == QDBusMessage::ReplyMessage);

  CookieVault::keyWaitMs = 1500;
  QElapsedTimer timer;
  timer.start();
  start();
  auto* w = window();
  QVERIFY(timer.elapsed() < 8000);
  QTRY_VERIFY(notice(w).contains("keyring"));
  QCOMPARE(sent(w, s, "/read"), "");
  QVERIFY(load(w->current(), s.url("https", "site.test", "/two")));
  QCOMPARE(sent(w, s, "/read"), "n");  // in memory
  QTest::qWait(2000);
  stop();  // with the unlock prompt possibly still waiting
  QCOMPARE(contents(CookieVault::path()), vault);
  QCOMPARE(findOnDisk(env().home, "MARKTWO"), QString());
  start();
}

// The keyring answers after startup has stopped waiting for it.
void CookieTests::cookieLateKeyring() {
  Server s;
  serve(s);
  saveOne(s);
  CookieVault::keyWaitMs = 0;
  start();
  auto* w = window();
  QTRY_COMPARE(notice(w), QString());
  QTRY_COMPARE(sent(w, s, "/read"), "c");
}

void CookieTests::cookieNoKeyring() {
  Server s;
  serve(s);
  stop();
  const QByteArray vault("FGCV\x01 made earlier, with a key we can't get");
  overwrite(CookieVault::path(), vault);
  makeDatabase({{"site.test", "", "c", "MARKKEPT", "/", 1, 0, 1, kLater}});
  const QByteArray database = contents(CookieVault::legacyPath());

  start();
  auto* w = window();
  QVERIFY(notice(w).contains("keyring is unavailable"));
  QCOMPARE(notice(window()), QString());  // said once
  QVERIFY(load(w->current(), s.url("https", "site.test", "/two")));
  QCOMPARE(sent(w, s, "/read"), "c n");
  QTest::qWait(2000);
  stop();
  QCOMPARE(contents(CookieVault::path()), vault);
  QCOMPARE(contents(CookieVault::legacyPath()), database);
  QCOMPARE(QDir(CookieVault::path().section('/', 0, -2)).entryList({"cookies.vault*"}).size(), 1);
  QCOMPARE(findOnDisk(env().home, "MARKTWO"), QString());
  start();
}
