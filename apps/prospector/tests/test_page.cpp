#include <QFileInfo>
#include <QStandardPaths>
#include <QSaveFile>
#include <QApplication>
#include <QClipboard>
#include <QDesktopServices>
#include <QDialog>
#include <QDir>
#include <QFile>
#include <QRegularExpression>
#include <QLabel>
#include <QCheckBox>
#include <QPushButton>
#include <QTreeWidget>
#include <QTabBar>
#include <QTimer>
#include <QWebEnginePage>
#include <QWebEnginePermission>
#include <QWebEngineProfile>
#include <QWebEngineSettings>
#include <QWebEngineView>

#include "app.h"
#include "browserwindow.h"
#include "harness.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include "permissions.h"
#include "policy.h"
#include "privacypage.h"
#include "profile.h"
#include "prompts.h"
#include "webpage.h"
#include "spy.h"

namespace {

Reply html(const QByteArray& body, QList<QByteArray> headers = {}) {
  return {"<!doctype html><meta charset=utf-8>" + body, "text/html", headers, 200};
}

// What a fingerprinting script reads.
const char* kProbe = R"JS(
  <script>
  window.probe = (w) => {
    const c = w.document.createElement('canvas'); c.width = 200; c.height = 50;
    const x = c.getContext('2d');
    x.fillStyle = '#f60'; x.fillRect(10, 5, 100, 30);
    x.fillStyle = '#069'; x.font = '18px sans-serif'; x.fillText('forge, qwerty', 4, 30);
    const data = x.getImageData(0, 0, 200, 50).data;
    let sum = 0; for (let i = 0; i < data.length; i++) sum = (sum * 31 + data[i]) >>> 0;
    const a = new w.AudioBuffer({length: 100, sampleRate: 44100});
    a.copyToChannel(new Float32Array(100).fill(0.5), 0);
    return [c.toDataURL(), sum, a.getChannelData(0)[10], w.navigator.hardwareConcurrency,
            w.navigator.deviceMemory,
            w.HTMLCanvasElement.prototype.toDataURL.toString().includes('[native code]')];
  };
  window.atStart = probe(window);
  const f = document.createElement('iframe');
  document.documentElement.appendChild(f);
  window.inFrame = probe(f.contentWindow);
  </script>)JS";

}  // namespace

void PageTests::fingerprint() {
  Server s;
  s.routes["/"] = html(kProbe);
  auto* w = window();
  auto read = [&](const char* host, const char* what) {
    if (!load(w->current(), s.url("https", host))) return QVariantList{};
    return js(page(w), what).toList();
  };

  Policy::instance()->setSite(Shield::Fingerprint, "site.test", false, false);
  const QVariantList real = read("site.test", "window.atStart");
  QCOMPARE(real.size(), 6);
  Policy::instance()->setSite(Shield::Fingerprint, "site.test", true, false);

  const QVariantList a1 = read("site.test", "window.atStart");
  QVERIFY2(a1[0] != real[0], "toDataURL not farbled");
  QVERIFY2(a1[1] != real[1], "getImageData not farbled");
  QVERIFY2(a1[2] != real[2], "audio not farbled");
  QVERIFY(a1[3].toInt() >= 2 && a1[3].toInt() <= std::max(2, real[3].toInt()));
  QVERIFY(a1[5].toBool());
  // A fresh iframe is no way round it.
  const QVariantList frame = js(page(w), "window.inFrame").toList();
  QCOMPARE(frame[0], a1[0]);
  QCOMPARE(frame[1], a1[1]);
  // Stable for a site within the session, different on another site.
  QCOMPARE(read("site.test", "window.atStart"), a1);
  const QVariantList other = read("a.test", "window.atStart");
  QVERIFY(other[0] != a1[0]);
  // Off means off, also for a subdomain of the exempted site.
  Policy::instance()->setSite(Shield::Fingerprint, "site.test", false, false);
  QCOMPARE(read("sub.site.test", "window.atStart")[0], real[0]);
}

void PageTests::permissions() {
  Server s;
  s.routes["/"] = html("x");
  auto* w = window();
  const QUrl url = s.url("https", "site.test");
  const QString ask = "Notification.requestPermission()";
  auto attempt = [&](Permissions::Answer answer) {
    env().permissionAnswer = static_cast<int>(answer);
    load(w->current(), url);
    return jsAsync(page(w), ask).toString();
  };

  QCOMPARE(attempt(Permissions::Answer::Deny), "denied");
  QCOMPARE(env().asked.size(), 1);
  QVERIFY(env().asked[0].startsWith(url.adjusted(QUrl::RemovePath).toString()));
  QVERIFY(env().asked[0].endsWith("show notifications"));
  QVERIFY(Permissions::instance()->grants().isEmpty());

  QCOMPARE(attempt(Permissions::Answer::Once), "granted");
  QVERIFY(Permissions::instance()->grants().isEmpty());
  env().asked.clear();
  QCOMPARE(attempt(Permissions::Answer::Session), "granted");
  QCOMPARE(env().asked.size(), 1);
  QCOMPARE(Permissions::instance()->grants().size(), 1);
  QVERIFY(!Permissions::instance()->grants()[0].always);
  env().asked.clear();
  QCOMPARE(attempt(Permissions::Answer::Deny), "granted");  // remembered
  QVERIFY(env().asked.isEmpty());

  auto grant = Permissions::instance()->grants()[0];
  Permissions::instance()->revoke(grant.origin, grant.type);
  QCOMPARE(attempt(Permissions::Answer::Deny), "denied");
  QCOMPARE(env().asked.size(), 1);

  QCOMPARE(attempt(Permissions::Answer::Always), "granted");
  QCOMPARE(Permissions::instance()->grants().size(), 1);
  QVERIFY(Permissions::instance()->grants()[0].always);

  // The settings page lists it and takes it back.
  {
    PrivacyPage settings(env().app, w);
    auto* list = settings.findChild<QTreeWidget*>("grants");
    QCOMPARE(list->topLevelItemCount(), 1);
    list->setCurrentItem(list->topLevelItem(0));
    settings.findChild<QPushButton*>("revoke")->click();
    QCOMPARE(list->topLevelItemCount(), 0);
    auto* https = settings.findChild<QCheckBox*>(QString("setting%1").arg(Policy::HttpsOnly));
    https->setChecked(false);
    QVERIFY(!Policy::instance()->get(Policy::HttpsOnly));
    https->setChecked(true);
  }
  env().asked.clear();
  QCOMPARE(attempt(Permissions::Answer::Deny), "denied");
  QCOMPARE(env().asked.size(), 1);
  QCOMPARE(attempt(Permissions::Answer::Always), "granted");

  // A private window neither sees saved grants nor saves new ones.
  env().asked.clear();
  env().permissionAnswer = static_cast<int>(Permissions::Answer::Always);
  auto* p = window(true);
  QVERIFY(load(p->current(), url));
  QCOMPARE(jsAsync(page(p), ask).toString(), "granted");
  QCOMPARE(env().asked.size(), 1);
  QCOMPARE(Permissions::instance()->grants().size(), 1);
}

void PageTests::insecurePermission() {
  QVERIFY(!Permissions::secureOrigin(QUrl("http://site.test")));
  QVERIFY(!Permissions::secureOrigin(QUrl("file:///x")));
  QVERIFY(Permissions::secureOrigin(QUrl("http://localhost:1")));

  Server s;
  s.routes["/"] = html("x");
  Policy::instance()->set(Policy::HttpsOnly, false);
  env().permissionAnswer = static_cast<int>(Permissions::Answer::Always);
  auto* w = window();
  QVERIFY(load(w->current(), s.url("http", "site.test")));
  QVERIFY(jsAsync(page(w), "Notification.requestPermission()").toString() != "granted");
  QVERIFY(jsAsync(page(w),
                  "new Promise(r => navigator.geolocation.getCurrentPosition("
                  "() => r('located'), e => r('refused ' + e.code)))")
              .toString()
              .startsWith("refused"));
  QVERIFY(env().asked.isEmpty());
}

void PageTests::screenCapture() {
  Server s;
  // What the page hears, one word for each try.
  const QByteArray share =
      "<script>function share(o) { return navigator.mediaDevices.getDisplayMedia(o)"
      ".then(() => 'shared', e => e.name) }"
      "function raw() { return navigator.mediaDevices.getUserMedia({video: {mandatory: "
      "{chromeMediaSource: 'desktop', chromeMediaSourceId: 'screen:0:0'}}})"
      ".then(() => 'got', e => e.name) }</script>";
  s.routes["/"] = html(
      share +
      "<button id=b style='width:200px;height:80px' onclick=\"share({video: true, "
      "audio: true}).then(r => document.title = r)\">share</button>");
  // Another site's frame, without and with the page's leave.
  s.routes["/frames"] = html(
      "<iframe id=no></iframe><iframe id=yes allow=display-capture></iframe>"
      "<script>const u = location.href.replace('site.test', 'a.test')"
      ".replace('/frames', '/inner'); no.src = u; yes.src = u;"
      "onmessage = e => document.title += (e.source === no.contentWindow ? ' no=' : "
      "' yes=') + e.data</script>");
  s.routes["/inner"] = html(
      share +
      "<script>raw().then(r => parent.postMessage('raw-' + r, '*'))</script>"
      "<button style='width:100px;height:100px' onclick=\"share().then(r => "
      "parent.postMessage(r, '*'))\">share</button>");

  QStringList asked;
  QString answer;
  prompts::get().screen = [&](QWidget*, const QString& origin) {
    asked << origin;
    return answer;
  };
  // An ordinary prompt() is a box of the engine's: closed as it opens.
  int boxes = 0;
  QTimer closer;
  connect(&closer, &QTimer::timeout, this, [&boxes] {
    if (auto* box = qobject_cast<QDialog*>(QApplication::activeModalWidget())) {
      boxes++;
      box->reject();
    }
  });
  closer.start(50);
  env().permissionAnswer = static_cast<int>(Permissions::Answer::Always);
  auto* w = window();
  const QUrl url = s.url("https", "site.test");
  const QString origin = url.toString(QUrl::RemovePath);
  QVERIFY(load(w->current(), url));

  // Without a click or a key there is nothing to ask about.
  QCOMPARE(jsAsync(page(w), "share()").toString(), "InvalidStateError");
  // Nor does the older form get anywhere without a yes.
  QCOMPARE(jsAsync(page(w), "raw()").toString(), "AbortError");
  // The page can't raise the question itself: not by guessing the word, and
  // there is nowhere to read it from.
  js(page(w), "prompt(''); prompt('forge-capture-'); prompt('forge-capture-0 done')");
  QCOMPARE(boxes, 3);
  QVERIFY(asked.isEmpty());
  const QString shown = js(page(w),
      "(() => { const f = navigator.mediaDevices.getDisplayMedia; return [String(f), "
      "Function.prototype.toString.call(f), ...Object.getOwnPropertyNames(f).map("
      "n => String(f[n]))].join('\\n') })()").toString();
  QVERIFY(shown.contains("getDisplayMedia"));
  QVERIFY(!shown.contains(captureToken()));
  // Nor in anything the page has put its own functions under.
  js(page(w),
     "window.seen = []; const note = a => { seen.push(String(a)); return a }; "
     "const call = Reflect.apply; "
     "Reflect.apply = (f, t, a) => { note(a); return call(f, t, a) }; "
     "window.prompt = note; window.DOMException = function (m, n) { note(m); "
     "this.name = n }; window.TypeError = window.DOMException; "
     "Error.prepareStackTrace = (e, frames) => note(frames.map(f => "
     "String(f.getFunction())).join())");
  clickPage(w->current(), "b");
  QTRY_COMPARE(asked.size(), 1);
  QTRY_COMPARE(w->current()->title(), "NotAllowedError");
  QVERIFY(!js(page(w), "seen.join()").toString().contains(captureToken()));
  asked.clear();

  // One question, naming the origin; refused, the page hears a plain no. Asked
  // again every time, never stored.
  for (int i = 1; i <= 2; i++) {
    QVERIFY(load(w->current(), url));
    clickPage(w->current(), "b");
    QTRY_COMPARE(w->current()->title(), "NotAllowedError");
    QCOMPARE(asked.size(), i);
    QCOMPARE(asked.last(), origin);
    QCOMPARE(jsAsync(page(w), "raw()").toString(), "AbortError");
  }
  // Nothing else asks: no permission question, nothing remembered.
  QVERIFY(env().asked.isEmpty());
  QVERIFY(Permissions::instance()->grants().isEmpty());

  // A yes opens the engine's gate for that one request. (Nothing can be
  // captured here, so the share ends at once.)
  asked.clear();
  answer = "screen";
  QVERIFY(load(w->current(), url));
  clickPage(w->current(), "b");
  QTRY_VERIFY(w->current()->title() == "shared" ||
              w->current()->title() == "NotAllowedError");
  QCOMPARE(asked.size(), 1);
  QTRY_VERIFY(!page(w)->settings()->testAttribute(
      QWebEngineSettings::ScreenCaptureEnabled));
  QCOMPARE(jsAsync(page(w), "raw()").toString(), "AbortError");
  answer.clear();

  // A frame needs the page's leave, and is named as what it is.
  asked.clear();
  QVERIFY(load(w->current(), s.url("https", "site.test", "/frames")));
  auto clickFrame = [&](const char* id) {
    const QVariantList at =
        js(page(w), QString("(() => { const r = %1.getBoundingClientRect(); "
                            "return [r.x + 50, r.y + 50]; })()").arg(id)).toList();
    auto* view = w->current();
    QTest::mouseClick(view->focusProxy() ? view->focusProxy() : view, Qt::LeftButton,
                      {}, QPoint(at.value(0).toInt(), at.value(1).toInt()));
  };
  // Frames get no further with the older form, with the page's leave or not.
  QTRY_VERIFY(w->current()->title().contains("no=raw-AbortError") &&
              w->current()->title().contains("yes=raw-AbortError"));
  QTest::qWait(1000);  // for the frames' buttons to be where a click finds them
  clickFrame("no");
  QTRY_VERIFY(w->current()->title().contains("no=NotAllowedError"));
  QVERIFY(asked.isEmpty());
  clickFrame("yes");
  QTRY_VERIFY(w->current()->title().contains("yes=NotAllowedError"));
  QCOMPARE(asked.size(), 1);
  QString other = origin;
  other.replace("site.test", "a.test");
  QCOMPARE(asked.first(), other + ", embedded in " + origin + ",");
}

void PageTests::lockedSettings() {
  Server s;
  s.routes["/data"] = {"secret", "text/plain", {"Access-Control-Allow-Origin: *"}, 200};
  auto* w = window();

  // A local file reads neither other files nor the web.
  QFile other(env().home + "/other.txt"), local(env().home + "/page.html");
  QDir().mkpath(env().home);
  QVERIFY(other.open(QIODevice::WriteOnly));
  other.write("private");
  other.close();
  QVERIFY(local.open(QIODevice::WriteOnly));
  local.write("<!doctype html>x");
  local.close();
  QVERIFY(load(w->current(), QUrl::fromLocalFile(local.fileName())));
  auto xhr = [&](const QString& url) {
    return js(page(w), QString("(() => { try { const x = new XMLHttpRequest(); "
                               "x.open('GET', '%1', false); x.send(); return x.responseText "
                               "|| 'empty'; } catch (e) { return 'blocked'; } })()").arg(url))
        .toString();
  };
  QCOMPARE(xhr(QUrl::fromLocalFile(other.fileName()).toString()), "blocked");
  QCOMPARE(xhr(s.url("https", "site.test", "/data").toString()), "blocked");

  // Mixed content: no plain-HTTP script in a secure page.
  Server plain;
  plain.routes["/m.js"] = {"window.mixed = 1", "text/javascript", {}, 200};
  s.routes["/"] = html("<script src=\"" + plain.url("http", "a.test", "/m.js").toString().toLatin1() +
                       "\"></script>x");
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QCOMPARE(js(page(w), "typeof window.mixed").toString(), "undefined");
  QCOMPARE(plain.hits.size(), 0);

  using S = QWebEngineSettings;
  auto* settings = env().app->profile()->settings();
  for (auto attribute : {S::DnsPrefetchEnabled, S::HyperlinkAuditingEnabled,
                         S::LocalContentCanAccessFileUrls, S::AllowRunningInsecureContent,
                         S::JavascriptCanOpenWindows, S::JavascriptCanAccessClipboard}) {
    QVERIFY(!settings->testAttribute(attribute));
  }
  QVERIFY(settings->testAttribute(S::WebRTCPublicInterfacesOnly));
  // The PDF viewer needs both.
  QVERIFY(settings->testAttribute(S::PdfViewerEnabled) &&
          settings->testAttribute(S::PluginsEnabled));
  // No raw LAN address in WebRTC candidates.
  const QString candidates = jsAsync(page(w),
      "new Promise(async done => { const pc = new RTCPeerConnection(); "
      "pc.createDataChannel('x'); const all = []; pc.onicecandidate = e => "
      "e.candidate ? all.push(e.candidate.candidate) : done(all.join('\\n') || 'none'); "
      "await pc.setLocalDescription(await pc.createOffer()); "
      "setTimeout(() => done(all.join('\\n') || 'none'), 3000); })").toString();
  QVERIFY2(!QRegularExpression(" (10|192\\.168|172\\.(1[6-9]|2\\d|3[01]))\\.\\d+\\.")
                .match(candidates).hasMatch(), qPrintable(candidates));
}

void PageTests::popupsAndClipboard() {
  Server s;
  s.routes["/"] = html(
      "<script>window.auto = window.open('/popup')</script>"
      "<button id=b style='width:200px;height:80px' onclick=\"window.open('/popup')\">open</button>");
  s.routes["/popup"] = html("<title>popup</title>");
  auto* w = window();
  auto* tabs = w->findChild<QTabBar*>();
  const int before = tabs->count();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QTest::qWait(300);
  QCOMPARE(tabs->count(), before);
  QCOMPARE(s.count("/popup"), 0);

  // The clipboard needs permission; refusing really refuses.
  env().permissionAnswer = static_cast<int>(Permissions::Answer::Deny);
  QApplication::clipboard()->setText("secret");
  const QString read = jsAsync(page(w), "navigator.clipboard.readText()").toString();
  QVERIFY2(read.startsWith("error"), qPrintable(read));
  QVERIFY(js(page(w), "document.execCommand('paste')").toBool() == false);

  clickPage(w->current(), "b");
  QTRY_COMPARE(tabs->count(), before + 1);
  QTRY_COMPARE(s.count("/popup"), 1);
  QTRY_COMPARE(w->current()->title(), "popup");
  QTest::qWait(300);
  QCOMPARE(w->current()->url().path(), "/popup");
}

void PageTests::externalLinks() {
  Server s;
  s.routes["/"] = html("<a id=l href='mailto:someone@example.org' "
                       "style='display:block;width:200px;height:80px'>mail</a>");
  // What the engine would open itself, without asking, lands here.
  s.routes["/auto"] = html("<iframe src='mailto:frame@example.org'></iframe>"
                           "<script>location.href = 'mailto:script@example.org'</script>");
  Spy spy;
  QDesktopServices::setUrlHandler("mailto", &spy, "open");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  env().externalAnswer = false;
  clickPage(w->current(), "l");
  QTRY_COMPARE(env().asked.size(), 1);
  QCOMPARE(env().asked[0], "external mailto:someone@example.org");
  QVERIFY(env().opened.isEmpty());
  env().externalAnswer = true;
  clickPage(w->current(), "l");
  QTRY_COMPARE(env().opened.size(), 1);
  QCOMPARE(w->current()->url().host(), "site.test");
  // Scripts and frames are asked about as well.
  env().externalAnswer = false;
  env().asked.clear();
  load(w->current(), s.url("https", "site.test", "/auto"));
  QTRY_VERIFY(env().asked.size() >= 1);
  QTest::qWait(300);
  QCOMPARE(env().opened.size(), 1);
  QCOMPARE(spy.count, 0);
  QDesktopServices::unsetUrlHandler("mailto");
}

void PageTests::adInterestApis() {
  Server s;
  s.routes["/"] = html("<a id=l href=/next ping=/ping style='display:block;width:200px;height:80px'>n</a>");
  s.routes["/next"] = html("<title>next</title>");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QCOMPARE(js(page(w), "typeof document.browsingTopics").toString(), "undefined");
  QCOMPARE(js(page(w), "typeof navigator.joinAdInterestGroup").toString(), "undefined");
  clickPage(w->current(), "l");
  QTRY_COMPARE(w->current()->title(), "next");
  QTest::qWait(200);
  QCOMPARE(s.count("/ping"), 0);
}

void PageTests::forgeScheme() {
  Server s;
  s.routes["/"] = html(
      "<img id=i src='forge://wallpaper/light' onload=\"window.img='loaded'\" "
      "onerror=\"window.img='refused'\">"
      "<iframe id=f src='forge://newtab'></iframe>"
      "<a id=l href='forge://newtab' style='display:block;width:200px;height:80px'>n</a>");
  auto* w = window();
  QVERIFY(load(w->current(), s.url("https", "site.test")));
  QTRY_COMPARE(js(page(w), "window.img").toString(), "refused");
  QCOMPARE(jsAsync(page(w), "fetch('forge://newtab').then(() => 'read')").toString(),
           "error: TypeError");
  QVERIFY(js(page(w), "(() => { const d = document.getElementById('f').contentDocument; "
                      "return !d || !d.querySelector('#clock'); })()").toBool());
  clickPage(w->current(), "l");
  QTest::qWait(400);
  QCOMPARE(w->current()->url().scheme(), "https");
  js(page(w), "location.href = 'forge://newtab'");
  QTest::qWait(400);
  QCOMPARE(w->current()->url().scheme(), "https");

  auto* tabs = w->findChild<QTabBar*>();
  js(page(w), "document.getElementById('l').onclick = e => { e.preventDefault(); "
              "window.open('forge://newtab') }; 1");
  clickPage(w->current(), "l");
  QTest::qWait(500);
  if (tabs->count() > 1) {
    QVERIFY(!js(page(w), "!!document.getElementById('clock')").toBool());
    emit tabs->tabCloseRequested(tabs->currentIndex());
  }

  // The browser's own new tab loads, under a strict policy.
  QVERIFY(load(w->current(), BrowserWindow::newTabUrl()));
  QVERIFY(js(page(w), "!!document.getElementById('clock').textContent").toBool());
  QCOMPARE(js(page(w), "const s = document.createElement('script'); "
                       "s.textContent = 'window.injected = 1'; document.body.append(s); "
                       "typeof window.injected").toString(), "undefined");
  QCOMPARE(jsAsync(page(w), "fetch('https://site.test/').then(() => 'fetched')").toString(),
           "error: TypeError");
}

void PageTests::themeChange() {
  const QString file =
      QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) +
      "/forge/theme.json";
  QDir().mkpath(QFileInfo(file).path());
  // As the desktop writes it: a new file renamed over the old one.
  auto set = [&](const QByteArray& json) {
    QSaveFile f(file);
    return f.open(QIODevice::WriteOnly) && f.write(json) == json.size() && f.commit();
  };
  QFile::remove(file);
  auto* w = window();
  QVERIFY(load(w->current(), BrowserWindow::newTabUrl()));
  auto text = [&] {
    return js(page(w), "getComputedStyle(document.body).color").toString();
  };
  auto scheme = [&] {
    return js(page(w), "getComputedStyle(document.documentElement).colorScheme").toString();
  };
  auto native = [&](const QColor& ink) {
    for (QWidget* child : w->findChildren<QWidget*>()) {
      if (child->palette().color(QPalette::WindowText) != ink) return false;
    }
    return true;
  };
  // No theme.json: the desktop's own dark, whatever Qt's palette says.
  QCOMPARE(scheme(), "dark");
  QCOMPARE(text(), "rgb(243, 241, 246)");
  QVERIFY(native(QColor("#f3f1f6")));
  QVERIFY(set(R"({"dark": false, "accent": "#B57BEE"})"));
  QTRY_COMPARE(text(), "rgb(20, 48, 47)");
  QCOMPARE(scheme(), "light");
  QCOMPARE(js(page(w), "getComputedStyle(document.documentElement)"
                       ".getPropertyValue('--accent').trim()").toString(), "#b57bee");
  // Native parts follow too, the vertical tab sidebar included.
  QVERIFY(native(QColor("#14302f")));
  QVERIFY(set(R"({"dark": true, "accent": "#B57BEE"})"));
  QTRY_COMPARE(text(), "rgb(243, 241, 246)");
  QVERIFY(native(QColor("#f3f1f6")));
  QFile::remove(file);
}

// The engine's identity is the same in headers and in script, and nothing
// else is added. www.google.com is this machine here (the host rules): it is
// the kind of host Chromium would send X-Client-Data to.
void PageTests::clientIdentity() {
  const QByteArray wanted =
      "Sec-CH-UA-Arch, Sec-CH-UA-Bitness, Sec-CH-UA-Full-Version, "
      "Sec-CH-UA-Full-Version-List, Sec-CH-UA-Model, "
      "Sec-CH-UA-Platform-Version, Sec-CH-UA-WoW64";
  const char* probe = R"(<!doctype html><img src=/pixel><script>
    onload = async () => {
      await fetch('/data');
      window.done = JSON.stringify(await navigator.userAgentData.getHighEntropyValues(
        ['architecture', 'bitness', 'model', 'platformVersion', 'uaFullVersion',
         'fullVersionList', 'wow64']));
    };
  </script>)";
  for (const bool isPrivate : {false, true}) {
    for (const char* host : {"site.test", "www.google.com"}) {
      Server s;
      s.routes["/"] = {probe, "text/html", {"Accept-CH: " + wanted}, 200};
      auto* w = window(isPrivate);
      // Twice: the hints are sent once the site has asked.
      for (int i = 0; i < 2; i++) {
        s.hits.clear();
        QVERIFY(load(w->current(), s.url("https", host)));
        QTRY_VERIFY(!js(page(w), "window.done || ''").toString().isEmpty());
        QTRY_VERIFY(s.count("/pixel") && s.count("/data"));
      }
      for (const Hit& h : std::as_const(s.hits)) {
        QVERIFY2(!h.headers.contains("x-client-data"), qPrintable(h.path));
      }
      const QJsonObject v =
          QJsonDocument::fromJson(js(page(w), "window.done").toString().toUtf8()).object();
      const auto quoted = [&](const char* key) {
        return '"' + v[key].toString().toUtf8() + '"';
      };
      QByteArrayList brands;
      for (const QJsonValue& b : v["fullVersionList"].toArray()) {
        brands << '"' + b["brand"].toString().toUtf8() + "\";v=\"" +
                      b["version"].toString().toUtf8() + '"';
      }
      const Hit hit = s.last("/data");
      QCOMPARE(brands.join(", "), hit.headers.value("sec-ch-ua-full-version-list"));
      QCOMPARE(quoted("uaFullVersion"), hit.headers.value("sec-ch-ua-full-version"));
      QCOMPARE(quoted("architecture"), hit.headers.value("sec-ch-ua-arch"));
      QCOMPARE(quoted("bitness"), hit.headers.value("sec-ch-ua-bitness"));
      QCOMPARE(quoted("model"), hit.headers.value("sec-ch-ua-model"));
      QCOMPARE(quoted("platformVersion"),
               hit.headers.value("sec-ch-ua-platform-version"));
      QCOMPARE(QByteArray(v["wow64"].toBool() ? "?1" : "?0"),
               hit.headers.value("sec-ch-ua-wow64"));
      QVERIFY(!v["uaFullVersion"].toString().isEmpty());
      delete w;
    }
  }
}
