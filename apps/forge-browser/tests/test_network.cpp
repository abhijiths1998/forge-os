#include <QWebEngineCookieStore>
#include <QWebEngineProfile>
#include "adblock.h"
#include <QWebEngineView>
#include <QLabel>

#include "app.h"
#include "browserwindow.h"
#include "harness.h"
#include "policy.h"
#include "safety.h"
#include "webpage.h"

namespace {

Reply html(const QByteArray& body, QList<QByteArray> headers = {}) {
  return {"<!doctype html><meta charset=utf-8>" + body, "text/html", headers, 200};
}

QByteArray u(const Server& s, const char* scheme, const char* host, const char* path) {
  return s.url(scheme, host, path).toString().toLatin1();
}

}  // namespace

void NetworkTests::httpsUpgrade() {
  Server s;
  s.routes["/"] = html("<title>ok</title>hello");
  auto* w = window();

  QVERIFY(load(w->current(), s.url("http", "site.test")));
  QCOMPARE(w->current()->url().scheme(), "https");
  QVERIFY(s.hits.size() >= 1);
  for (const Hit& h : s.hits) QVERIFY2(h.tls, "a request went out in the clear");
  QVERIFY(warning(w).isEmpty());

  // Local addresses are left alone.
  s.hits.clear();
  QVERIFY(load(w->current(), s.url("http", "localhost")));
  QCOMPARE(w->current()->url().scheme(), "http");
  QVERIFY(!s.last("/").tls);
}

void NetworkTests::httpsFailed() {
  Server s;
  s.tls = false;
  s.routes["/"] = html("<title>plain</title>plain");
  auto* w = window();

  load(w->current(), s.url("http", "site.test"));
  QTRY_COMPARE(warning(w), "No secure connection");
  QVERIFY2(s.hits.isEmpty(), "fell back to HTTP without asking");

  QVERIFY(pressWarningButton(w, "Continue once"));
  QTRY_COMPARE(w->current()->title(), "plain");
  QVERIFY(!s.last("/").tls);
  QVERIFY(warning(w).isEmpty());
  QCOMPARE(page(w)->httpHost(), "site.test");

  // Only while the tab stays there.
  s.tls = true;
  QVERIFY(load(w->current(), s.url("https", "a.test")));
  QCOMPARE(page(w)->httpHost(), "");

  // A bad certificate on an upgraded address: same question, and saying
  // nothing keeps both away.
  Server bad;
  bad.badCert = true;
  load(w->current(), bad.url("http", "b.test"));
  QTRY_COMPARE(warning(w), "No secure connection");
  QVERIFY(bad.hits.isEmpty());

  // An https site that bounces to http can't downgrade silently.
  Server loop;
  loop.handler = [&](const Hit&) {
    return Reply{"", "text/plain", {"Location: " + u(loop, "http", "hsts.test", "/")}, 302};
  };
  load(w->current(), loop.url("http", "hsts.test"));
  QTRY_COMPARE(warning(w), "No secure connection");
  for (const Hit& h : loop.hits) QVERIFY(h.tls);

  // Asked for https outright: no HTTP on offer.
  Server dead;
  dead.tls = false;
  QVERIFY(load(w->current(), s.url("http", "site.test")));
  load(w->current(), dead.url("https", "site.test"));
  QTest::qWait(300);
  QVERIFY(warning(w).isEmpty());
}

void NetworkTests::certificateError() {
  Server s;
  s.badCert = true;
  s.routes["/"] = html("<title>inside</title>x");
  auto* w = window();

  load(w->current(), s.url("https", "site.test"));
  QTRY_COMPARE(warning(w), "Your connection is not private");
  QCOMPARE(s.count("/"), 0);
  QVERIFY(pressWarningButton(w, "Go back"));
  QTRY_VERIFY(warning(w).isEmpty());
  QCOMPARE(s.count("/"), 0);

  load(w->current(), s.url("https", "site.test"));
  QTRY_VERIFY(!warning(w).isEmpty());
  QVERIFY(pressWarningButton(w, "Proceed once"));
  QTRY_COMPARE(w->current()->title(), "inside");
  auto* chip = w->findChild<QLabel*>("security");
  QTRY_VERIFY(chip->text().contains("Not secure"));

  // A subresource with a bad certificate is refused without any question.
  Server good, bad;
  bad.badCert = true;
  bad.routes["/x.js"] = {"window.ran = 1", "text/javascript", {}, 200};
  good.routes["/"] = html("<script src=\"" + u(bad, "https", "a.test", "/x.js") + "\"></script>y");
  QVERIFY(load(w->current(), good.url("https", "b.test")));
  QCOMPARE(js(page(w), "typeof window.ran").toString(), "undefined");
  QCOMPARE(bad.count("/x.js"), 0);
  QVERIFY(warning(w).isEmpty());
}

void NetworkTests::hsts() {
  Server s;
  s.routes["/"] = html("<title>pinned</title>x", {"Strict-Transport-Security: max-age=3600"});
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "hsts.test")));

  s.badCert = true;
  s.hits.clear();
  // A new port: no connection to reuse.
  Server other;
  other.badCert = true;
  load(w->current(), other.url("https", "hsts.test"));
  QTRY_COMPARE(warning(w), "Your connection is not private");
  QVERIFY2(!pressWarningButton(w, "Proceed"), "HSTS error offered a way past");
  QVERIFY(!pressWarningButton(w, "Continue"));
  QVERIFY(other.hits.isEmpty());
}

void NetworkTests::thirdPartyCookies() {
  Server s;
  // b.test sets a cookie, then asks again: did the browser send it back?
  s.routes["/frame"] = html(
      "<script>fetch('/set').then(() => fetch('/check')).then(() => "
      "parent.postMessage(document.cookie || 'none', '*'))</script>");
  s.routes["/set"] = {"", "text/plain", {"Set-Cookie: tp=1; SameSite=None; Secure; Path=/"}, 200};
  s.routes["/check"] = {"", "text/plain", {}, 200};
  s.handler = [&](const Hit& h) {
    if (h.path == "/") {
      return html("<script>onmessage = e => document.title = 'done ' + e.data</script>"
                  "<iframe src=\"" + u(s, "https", "b.test", "/frame") + "\"></iframe>",
                  {"Set-Cookie: fp=1; Path=/; Secure"});
    }
    return Reply{};
  };
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "a.test")));
  QTRY_VERIFY(w->current()->title().startsWith("done"));
  QVERIFY2(!s.last("/check").headers.value("cookie").contains("tp="),
           "third-party cookie was sent");
  QCOMPARE(w->current()->title(), "done none");

  // First-party cookies still work.
  QVERIFY(load(w->current(), s.url("https", "a.test")));
  QVERIFY(s.last("/").headers.value("cookie").contains("fp=1"));

  // And the site's shield turns the block off.
  Policy::instance()->setSite(Shield::ThirdPartyCookies, "a.test", false, true);
  s.hits.clear();
  QVERIFY(load(w->current(), s.url("https", "a.test")));
  QTRY_VERIFY(s.count("/check") > 0);
  QTRY_VERIFY(s.last("/check").headers.value("cookie").contains("tp=1"));
}

void NetworkTests::trackingParams() {
  Server s;
  s.routes["/p"] = html("<a id=l href=\"/q?gclid=2&keep=a%26b&utm_medium=x\">go</a>");
  s.routes["/q"] = html("q");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test", "/p?utm_source=n&id=7&fbclid=abc")));
  QCOMPARE(s.last("/p").path, "/p?id=7");
  QCOMPARE(w->current()->url().query(), "id=7");
  clickPage(w->current(), "l");
  QTRY_COMPARE(s.count("/q"), 1);
  QCOMPARE(s.last("/q").path, "/q?keep=a%26b");
}

void NetworkTests::referrer() {
  Server s;
  s.handler = [&](const Hit& h) {
    if (h.path.startsWith("/page")) {
      return html("<meta name=referrer content=unsafe-url>"
                  "<img src=\"" + u(s, "https", "b.test", "/cross.png") + "\">"
                  "<img src=\"/same.png\">");
    }
    return Reply{"", "image/png", {}, 200};
  };
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "a.test", "/page?secret=1")));
  QTRY_COMPARE(s.count("/cross.png"), 1);
  QTRY_COMPARE(s.count("/same.png"), 1);
  QCOMPARE(s.last("/cross.png").headers.value("referer"),
           s.url("https", "a.test", "/").toString().toLatin1());
  QVERIFY(s.last("/same.png").headers.value("referer").endsWith("/page?secret=1"));
}

void NetworkTests::globalPrivacyControl() {
  Server s;
  s.routes["/"] = html("<script>window.early = navigator.globalPrivacyControl</script>"
                       "<iframe src=/f></iframe>");
  s.routes["/f"] = html("<script>parent.inner = navigator.globalPrivacyControl</script>");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QCOMPARE(s.last("/").headers.value("sec-gpc"), "1");
  QCOMPARE(s.last("/f").headers.value("sec-gpc"), "1");
  QCOMPARE(js(page(w), "window.early").toBool(), true);
  QTRY_COMPARE(js(page(w), "window.inner").toBool(), true);

  Policy::instance()->set(Policy::SendGpc, false);
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QVERIFY(!s.last("/").headers.contains("sec-gpc"));
  QVERIFY(js(page(w), "window.early !== true").toBool());
}

void NetworkTests::adBlocking() {
  Server s;
  s.routes["/"] = html("<div class=forge-test-ad id=d>ad</div>"
                       "<script src=\"" + u(s, "https", "ads.test", "/ad.js") + "\"></script>"
                       "<script src=/ok.js></script>");
  s.routes["/ad.js"] = {"window.ad = 1", "text/javascript", {}, 200};
  s.routes["/ok.js"] = {"window.ok = 1", "text/javascript", {}, 200};
  auto* w = window();
  // The lists are parsed on a thread at start.
  QTRY_VERIFY(env().app->blocker()->ruleCount() > 0);
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QCOMPARE(s.count("/ad.js"), 0);
  QCOMPARE(js(page(w), "window.ok").toInt(), 1);
  QCOMPARE(env().app->blocker()->blockedCount("site.test"), 1);
  QTRY_COMPARE(js(page(w), "getComputedStyle(document.getElementById('d')).display").toString(),
               "none");

  env().app->blocker()->setAllowedOn("site.test", true);
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QCOMPARE(s.count("/ad.js"), 1);
}

void NetworkTests::maliciousSites() {
  Server s;
  s.routes["/"] = html("<title>good</title><img src=\"" + u(s, "https", "bad.test", "/pixel") + "\">");
  s.routes["/evil"] = html("evil");
  auto* w = window();
  QTRY_COMPARE(env().app->safety()->size(), size_t(1));

  load(w->current(), s.url("https", "bad.test", "/evil"));
  QTRY_COMPARE(warning(w), "Dangerous site blocked");
  QCOMPARE(s.count("/evil"), 0);
  QVERIFY(!pressWarningButton(w, "Proceed"));

  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QVERIFY(warning(w).isEmpty());
  QCOMPARE(w->current()->title(), "good");
  QCOMPARE(s.count("/pixel"), 0);
  // A redirect from a good site is stopped too.
  s.routes["/hop"] = {"", "text/plain",
                      {"Location: " + u(s, "https", "bad.test", "/evil")}, 302};
  load(w->current(), s.url("https", "site.test", "/hop"));
  QTRY_COMPARE(warning(w), "Dangerous site blocked");
  QCOMPARE(s.count("/evil"), 0);
  QVERIFY(env().app->safety()->isMalicious(QUrl("http://sub.bad.test/")));
  QVERIFY(!env().app->safety()->isMalicious(QUrl("http://notbad.test/")));
}

// No host rules here: names really are resolved.
void NetworkTests::secureDns() {
  Policy* policy = Policy::instance();
  QCOMPARE(policy->dnsMode(), "system");
  QVERIFY(policy->applyDns());
  QVERIFY(!policy->setDns("custom", "http://plain.example/dns-query"));
  QCOMPARE(policy->dnsMode(), "system");

  Server doh;
  doh.handler = [](const Hit&) { return Reply{"no", "text/plain", {}, 500}; };
  QVERIFY(policy->setDns("custom", QString("https://127.0.0.1:%1/dns-query{?dns}")
                                       .arg(doh.serverPort())));
  auto* w = window();
  // Secure-only: a name the chosen server won't resolve doesn't load.
  QVERIFY(!load(w->current(), QUrl("https://forge-nx.example.org/")));
  QTRY_VERIFY2(doh.count("/dns-query") > 0, "the DoH server was never asked");
  QVERIFY(policy->setDns("system", ""));
}
