#include "newtab.h"

#include <QBuffer>
#include <QFile>
#include <QGuiApplication>
#include <QImage>
#include <QPalette>
#include <QRandomGenerator>
#include <QStyleHints>
#include <QUrl>
#include <QWebEngineProfile>
#include <QWebEngineUrlRequestJob>
#include <QWebEngineUrlScheme>

#include "adblock.h"
#include "bookmarks.h"
#include "glass.h"
#include "urls.h"

namespace {

QString escaped(const QString& s) { return s.toHtmlEscaped(); }

}  // namespace

ForgeScheme::ForgeScheme(adblock::Blocker* blocker, QObject* parent)
    : QWebEngineUrlSchemeHandler(parent), blocker_(blocker) {}

void ForgeScheme::registerScheme() {
  QWebEngineUrlScheme scheme("forge");
  scheme.setSyntax(QWebEngineUrlScheme::Syntax::Host);
  // No file access and no exemption from content security policy.
  scheme.setFlags(QWebEngineUrlScheme::SecureScheme);
  QWebEngineUrlScheme::registerScheme(scheme);
}

// Dark if the desktop's window colour is: it changes with the theme even
// when the platform reports no colour scheme.
bool ForgeScheme::darkMode() {
  return glass::loadTheme().dark;
}

namespace {

QString rgba(const QColor& c, double alpha) {
  return QString("rgba(%1, %2, %3, %4)")
      .arg(c.red())
      .arg(c.green())
      .arg(c.blue())
      .arg(alpha);
}

}  // namespace

void ForgeScheme::requestStarted(QWebEngineUrlRequestJob* job) {
  const QUrl url = job->requestUrl();
  // Only the browser's own navigations and pages: a web page gets nothing.
  const QUrl from = job->initiator();
  if (!from.isEmpty() && from.scheme() != "forge") {
    job->fail(QWebEngineUrlRequestJob::RequestDenied);
    return;
  }
  QByteArray body;
  QByteArray type;
  if (url.host() == "newtab") {
    body = newTabPage();
    type = "text/html";
  } else if (url.host() == "wallpaper") {
    body = wallpaper(url.path().mid(1) == "dark" ? "dark" : "light");
    type = "image/jpeg";
  }
  if (body.isEmpty()) {
    job->fail(QWebEngineUrlRequestJob::UrlNotFound);
    return;
  }
  auto* buffer = new QBuffer(job);
  buffer->setData(body);
  job->reply(type, buffer);
}

QByteArray ForgeScheme::newTabPage() const {
  QFile f(":/newtab.html");
  if (!f.open(QIODevice::ReadOnly)) return {};
  QString html = QString::fromUtf8(f.readAll());

  // Bookmarks first, topped up with the sites visited most.
  QList<Entry> tiles = Store::instance()->bookmarks().mid(0, 8);
  // History is the saved profile's: a private window doesn't show it.
  const auto* profile = qobject_cast<QWebEngineProfile*>(parent());
  if (tiles.size() < 8 && !(profile && profile->isOffTheRecord())) {
    for (const auto& e : Store::instance()->topSites(8)) {
      if (tiles.size() >= 8) break;
      if (std::none_of(tiles.begin(), tiles.end(), [&](const Entry& t) {
            return t.url.host() == e.url.host();
          })) {
        tiles.append(e);
      }
    }
  }
  QString cards;
  for (const auto& t : tiles) {
    const QString host = urls::displayHost(t.url.host());
    QString title = urls::visible(t.title.isEmpty() ? host : t.title);
    if (title.size() > 24) title = host.startsWith("www.") ? host.mid(4) : host;
    // A letter tile rather than a fetched favicon: no request leaves the
    // browser just because a new tab opened.
    const QString bare = host.startsWith("www.") ? host.mid(4) : host;
    cards += QString("<a href=\"%1\"><b>%2</b><span>%3</span></a>")
                 .arg(escaped(t.url.toString()),
                      escaped(bare.left(1).toUpper()), escaped(title));
  }

  QString shield;
  if (blocker_->enabled() && blocker_->ruleCount() > 0) {
    shield = QString("Ad blocker on · %1 rules").arg(blocker_->ruleCount());
  }

  const glass::Theme t = glass::loadTheme();
  const auto css = [](const QColor& c) { return rgba(c, c.alphaF()); };
  // Over the picture, the desktop's window glass.
  QColor pane = t.tint();
  pane.setAlphaF(t.dark ? 0.72f : 0.80f);
  QColor shade = t.tint();
  shade.setAlphaF(0.24f);
  const QString colors =
      QString("--text: %1; --dim: %2; --accent: %3; --on-accent: %4; --glass: %5; "
              "--card: %6; --hover: %7; --shade: %8; --back: %9;")
          .arg(css(t.text()), css(t.dim()), t.accent.name(), t.onAccent().name(),
               css(pane), css(t.card()), css(t.selected()), css(shade), t.tint().name()) +
      QString(" --radius: %1px; color-scheme: %2;")
          .arg(t.radius)
          .arg(t.dark ? "dark" : "light");
  QByteArray random(16, 0);
  for (char& c : random) c = static_cast<char>(QRandomGenerator::system()->generate());
  html.replace("{{NONCE}}", QString::fromLatin1(random.toHex()));
  html.replace("{{COLORS}}", colors);
  // Last: titles from the web must not be read as placeholders.
  html.replace("{{SHIELD}}", escaped(shield));
  // A new name for a new picture, so the engine's cache can't serve the old.
  const QString variant = t.dark ? "dark" : "light";
  html.replace("{{VARIANT}}",
               variant + "?v=" + QString::number(qHash(glass::wallpaperPath(t.dark))));
  html.replace("{{TILES}}", cards);
  return html.toUtf8();
}

// The desktop's own wallpaper. A 4K picture would be slow to load in every
// new tab: scale it once.
QByteArray ForgeScheme::wallpaper(const QString& variant) {
  const QString path = glass::wallpaperPath(variant == "dark");
  if (path != wallpaperPaths_.value(variant)) {
    QByteArray out;
    QImage image;
    if (!path.isEmpty() && image.load(path)) {
      QBuffer buffer(&out);
      buffer.open(QIODevice::WriteOnly);
      image.scaledToWidth(1920, Qt::SmoothTransformation).save(&buffer, "JPEG", 88);
    }
    wallpaperPaths_[variant] = path;
    wallpapers_[variant] = out;
  }
  return wallpapers_[variant];
}
