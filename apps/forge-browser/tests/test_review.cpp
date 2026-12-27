// Regression tests for the findings of the security review. Only the public
// surface the browser already had is used, so each can be run against the code
// as it was and seen to fail.
#include <QApplication>
#include <QDir>
#include <QFile>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMessageBox>
#include <QProcess>
#include <QTabBar>
#include <QTimer>
#include <QWebEngineProfile>
#include <QWebEngineView>

#include "adblock.h"
#include "app.h"
#include "browserwindow.h"
#include "downloads.h"
#include "harness.h"
#include "launch.h"
#include "permissions.h"
#include "policy.h"
#include "urls.h"
#include "webpage.h"

namespace {

Reply html(const QByteArray& body) {
  return {"<!doctype html><meta charset=utf-8>" + body, "text/html", {}, 200};
}

QByteArray button(const QByteArray& id, const QByteArray& onclick) {
  return "<button id=" + id + " style='width:200px;height:80px' onclick=\"" + onclick +
         "\">" + id + "</button>";
}

QLineEdit* bar(BrowserWindow* w) {
  for (auto* e : w->findChildren<QLineEdit*>()) {
    if (e->placeholderText().startsWith("Search")) return e;
  }
  return nullptr;
}

// The user's cursor resting in the address bar.
bool focusBar(BrowserWindow* w) {
  if (!activate(w)) return false;
  bar(w)->setFocus();
  return bar(w)->hasFocus();
}

bool settled(BrowserWindow* w, const QString& path) {
  return waitFor([&] {
    return w->current()->url().path() == path && !w->current()->page()->isLoading();
  });
}

// A canvas of one grey, and how many of its colour bytes read otherwise.
const char* kCanvas = R"JS(<script>
  window.grey = (w) => {
    const c = w.document.createElement('canvas'); c.width = c.height = 64;
    const x = c.getContext('2d'); x.fillStyle = '#808080'; x.fillRect(0, 0, 64, 64);
    return x;
  };
  window.diff = (d) => { let n = 0;
    for (let i = 0; i < 16384; i++) if ((i & 3) !== 3 && d[i] !== 128) n++; return n; };
  window.noised = (w) => diff(grey(w).getImageData(0, 0, 64, 64).data);
  </script>)JS";

}  // namespace

// 1: a focused address bar kept the old URL, and pages could focus it.
void ReviewTests::addressBarSpoof() {
  Server s;
  s.routes["/"] = html(button("b", "window.w = window.open('https://a.test:' + "
                                   "location.port + '/bank')"));
  s.routes["/bank"] = html("<title>Bank</title>real");
  s.routes["/evil"] = html("<title>Bank</title>fake login");
  auto* w = window();
  QVERIFY(activate(w));
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  auto* first = w->current();
  clickPage(first, "b");
  QVERIFY(waitFor([&] { return w->current() != first; }));
  QVERIFY(settled(w, "/bank"));
  QVERIFY2(!bar(w)->hasFocus(), "a page's new tab put the focus in the address bar");
  QTRY_VERIFY(bar(w)->text().contains("a.test"));
  // Even with the user's cursor resting there, the bar follows the page.
  QVERIFY(focusBar(w));
  js(first->page(), "w.location = 'https://b.test:' + location.port + '/evil'; 1");
  QVERIFY(settled(w, "/evil"));
  QTRY_VERIFY2(bar(w)->text().contains("b.test"), qPrintable(bar(w)->text()));

  // Another tab with the focus in the bar.
  w->addTab(QUrl(s.url("https", "site.test", "/bank")), true);
  QVERIFY(focusBar(w));
  auto* tabs = w->findChild<QTabBar*>();
  tabs->setCurrentIndex(tabs->count() - 1);
  QTRY_VERIFY2(bar(w)->text().contains("site.test"), qPrintable(bar(w)->text()));

  // What the user is typing stays, though the page navigates under it.
  QVERIFY(load(w->current(), s.url("https", "site.test", "/bank")));
  QVERIFY(focusBar(w));
  bar(w)->clear();
  QTest::keyClicks(bar(w), "exam");
  js(w->current()->page(),
     "location = 'https://a.test:' + location.port + '/evil'; 1");
  QVERIFY(settled(w, "/evil"));
  QCOMPARE(bar(w)->text(), "exam");
  // Walking away from the edit puts the page's address back.
  QVERIFY(activate(w));
  QVERIFY(bar(w)->hasFocus());
  w->current()->setFocus();
  QTRY_VERIFY2(bar(w)->text().contains("a.test"), qPrintable(bar(w)->text()));
}

// 1: a tab a page opened showed the target's address over a blank document
// the opener could write into.
void ReviewTests::addressBarPending() {
  Server s;
  s.routes["/"] = html(button("b", "window.w = window.open('https://a.test:' + "
                                   "location.port + '/slow')"));
  Reply slow = html("real");
  slow.delayMs = 3000;
  s.routes["/slow"] = slow;
  auto* w = window();
  QVERIFY(activate(w));
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  auto* first = w->current();
  // Chromium drops a click made before it has put the new page on screen (the
  // page never hears of it): click until the page has had one.
  js(first->page(), "addEventListener('mousedown', () => window.pressed = 1, true); 1");
  const auto heard = [&] {
    return w->current() != first || js(first->page(), "window.pressed || 0").toInt() == 1;
  };
  for (int i = 0; i < 20 && !heard(); i++) {
    clickPage(first, "b");
    waitFor(heard, 500);
  }
  QVERIFY(waitFor([&] { return w->current() != first; }));
  QTest::qWait(400);
  QVERIFY2(!bar(w)->text().contains("a.test"), qPrintable(bar(w)->text()));
  QVERIFY(!w->findChild<QLabel*>("security")->text().contains("a.test"));
  js(first->page(), "w.document.body.innerHTML = 'fake'; 1");
  QTest::qWait(300);
  QVERIFY(!bar(w)->text().contains("a.test"));
  QTRY_VERIFY_WITH_TIMEOUT(bar(w)->text().contains("a.test"), 8000);
}

// 5: a private window's grant worked in normal windows, and outlived it.
void ReviewTests::privateGrants() {
  Server s;
  s.routes["/"] = html("x");
  auto* p = window(true);
  QVERIFY(load(p->current(), s.url("https", "site.test")));
  env().permissionAnswer = static_cast<int>(Permissions::Answer::Session);
  QCOMPARE(jsAsync(page(p), "Notification.requestPermission()").toString(), "granted");
  p->close();
  QTRY_VERIFY(!env().app->hasPrivateProfile());
  QVERIFY(Permissions::instance()->grants().isEmpty());
  env().asked.clear();
  env().permissionAnswer = static_cast<int>(Permissions::Answer::Deny);
  auto* n = window();
  QVERIFY(load(n->current(), s.url("https", "site.test")));
  QCOMPARE(jsAsync(page(n), "Notification.requestPermission()").toString(), "denied");
  QCOMPARE(env().asked.size(), 1);
}

// New: shields turned off in a private window were off in normal ones too.
void ReviewTests::privateShields() {
  Server s;
  s.routes["/"] = html("x");
  auto* p = window(true);
  QVERIFY(load(p->current(), s.url("https", "site.test")));
  auto* menu = p->findChild<QMenu*>("shieldsMenu");
  for (const QString name : {"Upgrade to HTTPS", "Block ads and trackers",
                             "Fingerprint protection"}) {
    emit menu->aboutToShow();
    for (QAction* a : menu->actions()) {
      if (a->text() == name) a->toggle();
    }
  }
  QVERIFY(Policy::instance()->on(Shield::Https, "site.test"));
  QVERIFY(Policy::instance()->on(Shield::Fingerprint, "site.test"));
  QVERIFY(!env().app->blocker()->allowedOn("site.test"));
}

// 6: "Continue once over HTTP" outlived its tab and held in every window.
void ReviewTests::httpOnce() {
  Server s;
  s.tls = false;
  s.routes["/one"] = html("<title>one</title>");
  s.routes["/two"] = html("<title>two</title>");
  s.routes["/three"] = html("<title>three</title>");
  auto* w = window();
  auto* keep = window();
  load(w->current(), s.url("http", "site.test", "/one"));
  QTRY_COMPARE(warning(w), "No secure connection");
  QVERIFY(pressWarningButton(w, "Continue once"));
  QTRY_COMPARE(w->current()->title(), "one");
  // While it is still open, no other page gets the same.
  load(keep->current(), s.url("http", "site.test", "/two"));
  QTRY_COMPARE(warning(keep), "No secure connection");
  QCOMPARE(s.count("/two"), 0);
  w->close();
  auto* later = window(true);
  load(later->current(), s.url("http", "site.test", "/three"));
  QTRY_COMPARE(warning(later), "No secure connection");
  QCOMPARE(s.count("/three"), 0);
}

// 6: the upgrade still covers every way into a page.
void ReviewTests::httpsEveryPage() {
  Server s;
  s.routes["/"] = html(button("b", "window.open('http://b.test:' + location.port + '/pop')"));
  s.routes["/pop"] = html("<title>pop</title>");
  s.routes["/hop"] = {"", "text/html", {"Location: http://b.test:" +
                      QByteArray::number(s.serverPort()) + "/landed"}, 302};
  s.routes["/landed"] = html("<title>landed</title>");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  clickPage(w->current(), "b");
  QTRY_COMPARE(s.count("/pop"), 1);
  QVERIFY(s.last("/pop").tls);
  // A server sending an https page on to http: upgraded or refused, but never
  // fetched in the clear.
  w->current()->load(s.url("https", "site.test", "/hop"));
  QVERIFY(waitFor([&] { return s.count("/landed") > 0 || !warning(w).isEmpty(); }));
  for (const Hit& h : s.hits) QVERIFY2(h.tls, qPrintable(h.path));
}

// 4: switches in quotes, and ones that run programs or leak traffic.
void ReviewTests::launchFlags() {
  qunsetenv("QTWEBENGINE_CHROMIUM_FLAGS");
  const char* bad[] = {
      "\"--no-sandbox\"", "--no-\"sandbox\"", "--NO-SANDBOX",
      "--renderer-cmd-prefix=/bin/x", "--utility-cmd-prefix=/bin/x",
      "--gpu-launcher=/bin/x", "--ssl-key-log-file=/tmp/k", "--log-net-log=/tmp/n",
      "--load-extension=/tmp/e", "--proxy-server=evil:80",
      "--host-resolver-rules=MAP * evil", "--blink-settings=webSecurityEnabled=false",
      "--disable-features=NetworkServiceSandbox",
      "--enable-features=NetworkServiceInProcess",
      "--disable-features=SitePerProcess", "--widevine-path=/tmp/evil.so",
      "--enable-gpu-rasterization\t--no-zygote", "--some-new-switch"};
  for (const char* flags : bad) {
    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", flags);
    QVERIFY2(!launch::unsafeRequest({}).isEmpty(), flags);
  }
  qputenv("QTWEBENGINE_CHROMIUM_FLAGS",
          "--ozone-platform=wayland --enable-features=VaapiVideoDecodeLinuxGL "
          "--ignore-gpu-blocklist --force-device-scale-factor=1.25");
  QCOMPARE(launch::unsafeRequest({}), "");
  // What Forge adds itself must pass in a browser started by the browser.
  launch::setChromiumFlags();
  launch::useSystemWidevine();
  QCOMPARE(launch::unsafeRequest({}), "");
  qunsetenv("QTWEBENGINE_CHROMIUM_FLAGS");
  QVERIFY(!launch::unsafeRequest({"--renderer-cmd-prefix=/bin/x"}).isEmpty());
  QVERIFY(!launch::unsafeRequest({"--webEngineArgs", "--no-sandbox"}).isEmpty());
  QCOMPARE(launch::unsafeRequest({"--private", "--", "a.test"}), "");
  qputenv("QTWEBENGINEPROCESS_PATH", "/bin/x");
  QVERIFY(!launch::unsafeRequest({}).isEmpty());
  qunsetenv("QTWEBENGINEPROCESS_PATH");
  qputenv("SSLKEYLOGFILE", "/tmp/keys");
  launch::setChromiumFlags();
  QVERIFY(qEnvironmentVariableIsEmpty("SSLKEYLOGFILE"));
}

// 10 and 13: Latin lookalikes, and characters that reorder or hide text.
void ReviewTests::lookalikes() {
  for (const char* host : {"ɡoogle.com", "ɑpple.com", "paypaı.com", "օօ.com"}) {
    const QString shown = urls::displayHost(QString::fromUtf8(host));
    QVERIFY2(shown.startsWith("xn--"), qPrintable(shown));
  }
  for (const char* host : {"münchen.de", "café.fr", "łódź.pl", "việtnam.vn", "ĺocalhost.com"}) {
    QCOMPARE(urls::displayHost(QString::fromUtf8(host)), QString::fromUtf8(host));
  }
  for (const char* url : {"https://a.test/%E2%80%AEmoc.knab", "https://a.test/a%E2%80%8Bb",
                          "https://a.test/?q=%E3%85%A4x", "mailto:a%E2%80%AE@b.test"}) {
    const QString shown = urls::displayUrl(QUrl(url));
    for (const uint cp : shown.toUcs4()) {
      QVERIFY2(cp != 0x202E && cp != 0x200B && cp != 0x3164, url);
    }
  }
}

// 9 and 13: the question names the page honestly and shows the link safely.
void ReviewTests::externalPrompt() {
  QString text;
  QTimer t;
  connect(&t, &QTimer::timeout, this, [&] {
    if (auto* box = qobject_cast<QMessageBox*>(QApplication::activeModalWidget())) {
      text = box->text();
      box->reject();
    }
  });
  t.start(30);
  QVERIFY(!env().realExternal(nullptr, "site.test", QUrl("evil:x%E2%80%AEfdp")));
  QVERIFY2(text.contains("embedded"), qPrintable(text));
  QVERIFY(!text.contains(QChar(0x202E)));
}

// Names that hide what a file is.
void ReviewTests::downloadNames() {
  auto name = [](const QString& s) { return downloads::sanitize(s); };
  const char32_t tagged[] = {'a', '.', 'e', 'x', 'e', 0xE0041, 0};
  QCOMPARE(name(QString::fromUcs4(tagged)), "a.exe");
  QCOMPARE(name(QString("run.desktop") + QChar(0x3164)), "run.desktop");
  QCOMPARE(name("photo.pdf                                   .exe"), "photo.pdf.exe");
  QCOMPARE(name(QString("a") + QChar(0x00A0) + QChar(0x3000) + "b.txt"), "a b.txt");
  QCOMPARE(name(QString("x") + QChar(0x2028) + "y.txt"), "xy.txt");
  QCOMPARE(name("x.desktop. . "), "x.desktop");
  QVERIFY(downloads::risky(name("x.desktop.")));
}

// Without a private runtime folder the socket must not sit where another user
// could be waiting for it.
void ReviewTests::socketFolder() {
  const QString tmp = env().home + "/shared-tmp";
  QDir().mkpath(tmp);
  qputenv("TMPDIR", tmp.toLocal8Bit());
  qunsetenv("XDG_RUNTIME_DIR");
  QVERIFY2(!launch::socketPath().startsWith(tmp), qPrintable(launch::socketPath()));
}

// 12: a web page opening the browser's own page.
void ReviewTests::forgeLinks() {
  Server s;
  s.routes["/"] = html("<a id=a target=_blank rel=noopener href='forge://newtab' "
                       "style='display:block;width:200px;height:80px'>x</a>");
  s.routes["/r"] = {"", "text/html", {"Location: forge://newtab"}, 302};
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  auto* first = w->current();
  clickPage(first, "a");
  QTest::qWait(800);
  QVERIFY2(w->current()->url().scheme() != "forge", "target=_blank opened forge://");
  auto* x = window();
  load(x->current(), s.url("https", "site.test", "/r"));
  QTest::qWait(400);
  QVERIFY2(x->current()->url().scheme() != "forge", "a redirect opened forge://");
  // The browser still can.
  QVERIFY(load(x->current(), BrowserWindow::newTabUrl()));
  QCOMPARE(x->current()->url().host(), "newtab");
}

// 7: a page that redefines the built-ins the traps run among.
void ReviewTests::farbleHooks() {
  Server s;
  s.routes["/"] = html(QByteArray(kCanvas) + "<script>window.x = grey(window)</script>");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QVERIFY(js(page(w), "noised(window)").toInt() > 0);
  QCOMPARE(js(page(w), "(() => { const r = Reflect.apply; let raw; "
                       "Reflect.apply = (t, s, a) => { raw = t; return r(t, s, a); }; "
                       "x.getImageData(0, 0, 1, 1); Reflect.apply = r; "
                       "return raw === undefined; })()").toBool(), true);
  QCOMPARE(js(page(w), "(() => { const m = Math.imul; let seen = false; "
                       "Math.imul = (a, b) => { seen = true; return m(a, b); }; "
                       "x.getImageData(0, 0, 8, 8); Math.imul = m; return seen; })()").toBool(),
           false);
  QCOMPARE(js(page(w), "(() => { let stolen; const f = HTMLCanvasElement.prototype.toDataURL; "
                       "Object.prototype.get = function (t) { stolen = t; "
                       "return t.toString; }; try { f.toString; } catch {} "
                       "delete Object.prototype.get; return stolen === undefined; })()").toBool(),
           true);
  QVERIFY2(js(page(w), "(() => { const p = Object.getPrototypeOf(Uint8Array.prototype); "
                       "const d = Object.getOwnPropertyDescriptor(p, 'length'); "
                       "Object.defineProperty(Uint8ClampedArray.prototype, 'length', "
                       "{ get: () => 0, configurable: true }); "
                       "const n = noised(window); "
                       "delete Uint8ClampedArray.prototype.length; return n; })()").toInt() > 0,
           "overriding length switched the noise off");
  QCOMPARE(js(page(w), "Object.getOwnPropertySymbols(HTMLCanvasElement.prototype)"
                       ".some((s) => String(s).includes('forge'))").toBool(), false);
}

// 8: ways to a new realm that never asked a frame for its window.
void ReviewTests::farbleRealms() {
  Server s;
  s.routes["/"] = html(QByteArray(kCanvas) +
      "<iframe></iframe><script>window.parsed = noised(window[0])</script>" +
      button("b", "const W = window.open('about:blank'); window.popup = noised(W)"));
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QVERIFY2(js(page(w), "window.parsed").toInt() > 0, "a frame the parser made");
  const std::pair<const char*, const char*> ways[] = {
      {"appendChild", "document.body.appendChild(document.createElement('iframe'))"},
      {"append", "document.body.append(document.createElement('iframe'))"},
      {"insertBefore", "document.body.insertBefore(document.createElement('iframe'), null)"},
      {"innerHTML", "const d = document.createElement('div'); document.body.append(d); "
                    "d.innerHTML = '<iframe></iframe>'"},
      {"insertAdjacentHTML", "document.body.insertAdjacentHTML('beforeend', '<iframe></iframe>')"},
  };
  for (const auto& [way, script] : ways) {
    const int n = js(page(w), QString("(() => { %1; const W = window[window.length - 1]; "
                                      "return diff(W.CanvasRenderingContext2D.prototype"
                                      ".getImageData.call(grey(window), 0, 0, 64, 64).data); })()")
                                  .arg(script)).toInt();
    QVERIFY2(n > 0, way);
  }
  auto* first = w->current();
  clickPage(first, "b");
  QTRY_VERIFY(js(first->page(), "window.popup !== undefined").toBool());
  QVERIFY2(js(first->page(), "window.popup").toInt() > 0, "window.open('about:blank')");
}

// 11: a.github.io and b.github.io are different sites.
void ReviewTests::farbleSites() {
  Server s;
  s.routes["/"] = html("<script>const c = document.createElement('canvas'); c.width = 200; "
                       "const x = c.getContext('2d'); x.fillStyle = '#808080'; "
                       "x.fillRect(0, 0, 200, 150); window.shot = c.toDataURL();</script>");
  auto* w = window();
  auto read = [&](const char* host) {
    return load(w->current(), s.url("https", host)) ? js(page(w), "window.shot").toString()
                                                    : QString(host);
  };
  const QString a = read("a.github.io");
  const QString b = read("b.github.io");
  QVERIFY2(a.startsWith("data:") && a != b, "two github.io sites share their noise");
  QCOMPARE(read("sub.site.test"), read("site.test"));
}

// New: a full-screen page can draw its own address bar.
void ReviewTests::fullScreenNotice() {
  Server s;
  s.routes["/"] = html(button("b", "document.documentElement.requestFullscreen()"));
  auto* w = window();
  QVERIFY(activate(w));
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  clickPage(w->current(), "b");
  QTRY_VERIFY(w->isFullScreen());
  QTRY_VERIFY(w->findChild<QLabel*>("fullScreenNotice") != nullptr);
  QVERIFY(w->findChild<QLabel*>("fullScreenNotice")->text().startsWith("site.test"));
}
