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

constexpr const char* kStillWaterDir =
    "/usr/share/wallpapers/ForgeStillWater/contents/";
constexpr const char* kWallpaperDir =
    "/usr/share/wallpapers/ForgeGlass/contents/";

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
  const QString colors =
      QString("--text: %1; --dim: %2; --accent: %3; --on-accent: %4; --glass: %5; "
              "--rim: %6; --shade: %7; --back: %8; color-scheme: %9;")
          .arg(t.text.name(),
               rgba(t.text, 0.72),
               t.accent.name(),
               t.dark ? "#161826" : "#ffffff",
               rgba(t.base, t.dark ? 0.36 : 0.44),
               rgba(t.text, 0.22),
               t.dark ? "rgba(10, 14, 30, 0.24)" : "rgba(244, 249, 246, 0.14)",
               t.base.name(), t.dark ? "dark" : "light");
  QByteArray random(16, 0);
  for (char& c : random) c = static_cast<char>(QRandomGenerator::system()->generate());
  html.replace("{{NONCE}}", QString::fromLatin1(random.toHex()));
  html.replace("{{COLORS}}", colors);
  // Last: titles from the web must not be read as placeholders.
  html.replace("{{SHIELD}}", escaped(shield));
  html.replace("{{VARIANT}}", darkMode() ? "dark" : "light");
  html.replace("{{TILES}}", cards);
  return html.toUtf8();
}

// The 4K PNG would be slow to load in every new tab: scale it once.
QByteArray ForgeScheme::wallpaper(const QString& variant) {
  if (wallpapers_.contains(variant)) return wallpapers_[variant];
  QImage image;
  const QStringList candidates = {
      QString(kStillWaterDir) + (variant == "dark" ? "times/night.jpg" : "times/day.jpg"),
      QString(kStillWaterDir) + (variant == "dark" ? "images_dark/3840x2160.png" : "images/3840x2160.png"),
      QString(kWallpaperDir) + (variant == "dark" ? "images_dark/3840x2160.png" : "images/3840x2160.png"),
      QString(kWallpaperDir) + "images/3840x2160.png",
  };
  for (const QString& path : candidates) {
    if (QFile::exists(path) && image.load(path) && !image.isNull()) break;
  }
  QByteArray out;
  if (!image.isNull()) {
    QBuffer buffer(&out);
    buffer.open(QIODevice::WriteOnly);
    image.scaledToWidth(1920, Qt::SmoothTransformation)
        .save(&buffer, "JPEG", 88);
  }
  wallpapers_[variant] = out;
  return out;
}
