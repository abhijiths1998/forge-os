// The desktop's look: theme.json, forge_ui's colours and stylesheets.
#include "glass.h"

#include <QApplication>
#include <QDir>
#include <QEnterEvent>
#include <QFile>
#include <QFont>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMenu>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QPalette>
#include <QPixmap>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QStyleFactory>
#include <QTime>

#include <algorithm>
#include <cmath>

namespace glass {

namespace {

QString configDir() {
  return QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) + "/forge";
}

QString stateFile() {
  QString base = qEnvironmentVariable("XDG_STATE_HOME");
  if (base.isEmpty()) base = QDir::homePath() + "/.local/state";
  return base + "/forge/wallpaper";
}

QString readFile(const QString& path) {
  QFile f(path);
  return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
}

QColor white(double a) { return QColor(255, 255, 255, qRound(a * 255)); }

QColor withAlpha(QColor c, double a) {
  c.setAlphaF(float(a));
  return c;
}

double luminance(const QColor& c) {
  auto lin = [](double v) {
    return v <= 0.03928 ? v / 12.92 : std::pow((v + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * lin(c.redF()) + 0.7152 * lin(c.greenF()) + 0.0722 * lin(c.blueF());
}

QString css(const QColor& c) {
  return QString("rgba(%1,%2,%3,%4)")
      .arg(c.red())
      .arg(c.green())
      .arg(c.blue())
      .arg(QString::number(c.alphaF(), 'f', 3));
}

// `template` with each @name replaced by that colour.
QString fill(QString out, const Theme& t, bool isPrivate) {
  const std::pair<const char*, QColor> colors[] = {
      {"@surface", t.surface()},
      {"@tint", t.tint()},
      {"@sidebar", t.sidebar()},
      {"@card", isPrivate ? withAlpha(t.accent, 0.20) : t.card()},
      {"@selected", t.selected()},
      {"@faint", t.faint()},
      {"@selection", withAlpha(t.accent, 0.35)},
      {"@hover", t.hover()},
      {"@text", t.text()},
      {"@dim", t.dim()},
      {"@onAccent", t.onAccent()},
      {"@accent", t.accent},
      {"@thumb", withAlpha(t.text(), t.dim().alphaF() * 0.4)},
  };
  for (const auto& [name, color] : colors) out.replace(name, css(color));
  return out;
}

// Menus and tooltips are windows of their own: without this their rounded
// corners are square black ones.
class RoundPopups : public QObject {
  using QObject::QObject;
  bool eventFilter(QObject* watched, QEvent* event) override {
    if (event->type() == QEvent::Polish && watched->isWidgetType()) {
      auto* w = static_cast<QWidget*>(watched);
      if (qobject_cast<QMenu*>(w) || w->inherits("QComboBoxPrivateContainer") ||
          w->inherits("QTipLabel")) {
        w->setWindowFlags(w->windowFlags() | Qt::FramelessWindowHint |
                          Qt::NoDropShadowWindowHint);
        w->setAttribute(Qt::WA_TranslucentBackground);
      }
    }
    return false;
  }
};

// A wallpaper with light and dark pictures: the one for the mode.
QString forMode(const QString& picture, bool dark) {
  const QFileInfo info(picture);
  QDir contents = info.dir();
  const QString set = contents.dirName();
  if ((set != "images" && set != "images_dark") || !contents.cdUp() ||
      contents.dirName() != "contents") {
    return picture;
  }
  const QString want = dark ? "images_dark" : "images";
  if (set == want && info.isFile()) return picture;
  for (const QString& name : {want, QString(dark ? "images" : "images_dark")}) {
    QString best;
    qint64 area = -1;
    const QDir dir(contents.filePath(name));
    for (const QFileInfo& f : dir.entryInfoList({"*.png", "*.jpg", "*.jpeg", "*.webp"}, QDir::Files)) {
      const QStringList wh = f.completeBaseName().split('x');
      const qint64 a = wh.size() == 2 ? wh[0].toLongLong() * wh[1].toLongLong() : 0;
      if (a > area) {
        area = a;
        best = f.filePath();
      }
    }
    if (!best.isEmpty()) return best;
  }
  return picture;
}

// A dynamic wallpaper's picture for this hour (forge-ipc's wallpapers.rs).
QString dynamicPicture(const QString& folder) {
  const QJsonObject times = QJsonDocument::fromJson(readFile(folder + "/metadata.json").toUtf8())
                                .object()["X-Forge"].toObject()["times"].toObject();
  const int hour = QTime::currentTime().hour();
  const int now = hour >= 6 && hour < 11 ? 0 : hour >= 11 && hour < 17 ? 1
                  : hour >= 17 && hour < 21 ? 2 : 3;
  const char* parts[] = {"morning", "day", "evening", "night"};
  for (int back = 0; back < 4; back++) {
    const QString name = times[parts[(now + 4 - back) % 4]].toString();
    if (name.isEmpty() || name.contains('/') || name.contains('.')) continue;
    for (const char* ext : {"jpg", "png", "webp"}) {
      const QString path = folder + "/contents/times/" + name + "." + ext;
      if (QFile::exists(path)) return path;
    }
  }
  return {};
}

}  // namespace

QColor Theme::tint() const { return dark ? QColor(24, 28, 52) : QColor(244, 249, 246); }
QColor Theme::window() const {
  return onForgeGlass() ? QColor(0, 0, 0, 0) : withAlpha(tint(), dark ? 0.72 : 0.80);
}
QColor Theme::surface() const { return withAlpha(tint(), 0.95); }
QColor Theme::sidebar() const { return white(dark ? 0.05 : 0.20); }
QColor Theme::card() const { return white(dark ? 0.10 : 0.35); }
QColor Theme::selected() const { return white(dark ? 0.18 : 0.55); }
QColor Theme::hover() const { return white(dark ? 0.08 : 0.30); }
QColor Theme::text() const { return dark ? QColor("#f3f1f6") : QColor("#14302f"); }
QColor Theme::dim() const { return withAlpha(text(), dark ? 0.72 : 0.77); }
QColor Theme::faint() const { return dark ? white(0.18) : withAlpha(text(), 0.2); }
QColor Theme::onAccent() const {
  return luminance(accent) > 0.35 ? QColor("#2a1a22") : QColor("#ffffff");
}
QColor Theme::negative() const { return dark ? QColor("#f28b9b") : QColor("#d9576e"); }
QColor Theme::neutral() const { return dark ? QColor("#f6cfa8") : QColor("#d98a3e"); }

bool onForgeGlass() { return qEnvironmentVariable("XDG_CURRENT_DESKTOP") == "Forge"; }

Theme loadTheme() {
  Theme t;
  const QJsonObject o =
      QJsonDocument::fromJson(readFile(configDir() + "/theme.json").toUtf8()).object();
  t.dark = o["dark"].toBool(true);
  const QString hex = o["accent"].toString();
  static const QRegularExpression rgb("^#?([0-9a-fA-F]{6})$");
  if (const auto m = rgb.match(hex); m.hasMatch()) t.accent = QColor('#' + m.captured(1));
  t.radius = std::clamp(o["cornerRadius"].toInt(18), 0, 64);
  t.motion = o["animations"].toDouble(1) != 0;
  return t;
}

QString wallpaperPath(bool dark) {
  QString configured;
  const QString toml = qEnvironmentVariable("FORGE_CONFIG", configDir() + "/forge.toml");
  static const QRegularExpression setting(R"re(^wallpaper\s*=\s*"(.*)")re");
  bool appearance = false;
  for (const QString& line : readFile(toml).split('\n')) {
    const QString l = line.trimmed();
    if (l.startsWith('[')) {
      appearance = l == "[appearance]";
    } else if (const auto m = setting.match(l); appearance && m.hasMatch()) {
      configured = m.captured(1);
    }
  }
  const QString system = qEnvironmentVariable("FORGE_SYSTEM_WALLPAPERS", "/usr/share/wallpapers");
  for (QString path : {configured, readFile(stateFile()).trimmed(),
                       dynamicPicture(system + "/ForgeStillWater"),
                       QString("/usr/share/backgrounds/forge-os/wallpaper.png")}) {
    if (path.startsWith("~/")) path = QDir::homePath() + path.mid(1);
    if (path.isEmpty()) continue;
    path = forMode(path, dark);
    if (QFileInfo(path).isFile()) return path;
  }
  return {};
}

void applyAppStyle(const Theme& t) {
  static RoundPopups* popups = [] {
    auto* filter = new RoundPopups(qApp);
    qApp->installEventFilter(filter);
    QApplication::setStyle(QStyleFactory::create("Fusion"));
    return filter;
  }();
  Q_UNUSED(popups);

  QFont font("Plus Jakarta Sans");
  font.setPixelSize(13);
  font.setWeight(QFont::Medium);
  QApplication::setFont(font);

  QPalette pal;
  const QColor opaque = t.tint();
  pal.setColor(QPalette::Window, opaque);
  pal.setColor(QPalette::Base, opaque);
  pal.setColor(QPalette::AlternateBase, opaque);
  pal.setColor(QPalette::Button, opaque);
  pal.setColor(QPalette::ToolTipBase, opaque);
  for (auto role : {QPalette::WindowText, QPalette::Text, QPalette::ButtonText,
                    QPalette::ToolTipText, QPalette::BrightText}) {
    pal.setColor(role, t.text());
    pal.setColor(QPalette::Disabled, role, withAlpha(t.text(), 0.4));
  }
  pal.setColor(QPalette::PlaceholderText, t.dim());
  pal.setColor(QPalette::Highlight, withAlpha(t.accent, 0.35));
  pal.setColor(QPalette::HighlightedText, t.text());
  pal.setColor(QPalette::Accent, t.accent);
  pal.setColor(QPalette::Link, t.accent);
  QApplication::setPalette(pal);

  qApp->setStyleSheet(fill(
      "QMenu { background: @surface; color: @text; border: none; border-radius: 14px; padding: 6px; }"
      "QMenu::item { background: transparent; border-radius: 9px; padding: 8px 18px 8px 12px; }"
      "QMenu::item:selected { background: @hover; }"
      "QMenu::item:disabled { color: @dim; }"
      "QMenu::icon { padding-left: 10px; }"
      "QMenu::separator { height: 8px; background: transparent; }"
      "QToolTip { background: @tint; color: @text; border: none; border-radius: 8px; padding: 5px 9px; }"
      "QDialogButtonBox { dialogbuttonbox-buttons-have-icons: 0; }"
      "QDialog QLabel { color: @text; background: transparent; }"
      // The desktop's dialogs have no picture beside the question.
      "QMessageBox QLabel#qt_msgboxex_icon_label { min-width: 0; max-width: 0; padding: 0; }"
      "QMessageBox QLabel#qt_msgbox_label { min-width: 340px; }"
      "QPushButton { background: @hover; color: @text; border: none; border-radius: 16px;"
      "  padding: 8px 16px; min-width: 56px; font-weight: 600; }"
      "QPushButton:hover { background: @selected; }"
      "QPushButton:default { background: @accent; color: @onAccent; }"
      "QPushButton:focus { border: 1.5px solid @accent; padding: 6px 14px; }"
      "QLineEdit, QComboBox { background: @card; color: @text; border: 1.5px solid transparent;"
      "  border-radius: 12px; padding: 6px 12px; min-height: 22px;"
      "  selection-background-color: @selection; selection-color: @text; }"
      "QLineEdit:focus, QComboBox:focus { border-color: @accent; }"
      "QLineEdit:disabled { color: @dim; }"
      "QComboBox::drop-down { border: none; width: 24px; }"
      "QComboBox QAbstractItemView { background: @surface; color: @text; border: none;"
      "  border-radius: 12px; padding: 6px; outline: none; selection-background-color: @hover; }"
      "QCheckBox { color: @text; spacing: 10px; background: transparent; }"
      "QCheckBox::indicator { width: 16px; height: 16px; border-radius: 5px; background: @faint;"
      "  border: 1.5px solid transparent; }"
      "QCheckBox::indicator:checked { background: @accent; }"
      "QCheckBox::indicator:focus { border-color: @text; }"
      "QTreeWidget { background: @card; color: @text; border: 1.5px solid transparent;"
      "  border-radius: 12px; padding: 4px; outline: none; }"
      "QTreeWidget:focus { border-color: @accent; }"
      "QTreeWidget::item { padding: 5px 4px; }"
      "QTreeWidget::item:selected { background: @selected; color: @text; }"
      "QHeaderView { background: transparent; }"
      "QHeaderView::section { background: transparent; color: @dim; border: none; padding: 5px 6px;"
      "  font-weight: 600; }"
      "QListView { selection-background-color: @hover; selection-color: @text; }"
      "QAbstractItemView#forgeSuggestions { background: @tint; color: @text; border: none;"
      "  padding: 4px; outline: none; }"
      "QAbstractItemView#forgeSuggestions::item { padding: 6px 10px; }"
      "QScrollBar { background: transparent; border: none; margin: 0; }"
      "QScrollBar:vertical { width: 8px; } QScrollBar:horizontal { height: 8px; }"
      "QScrollBar::handle { background: @thumb; border-radius: 4px; min-height: 28px; min-width: 28px; }"
      "QScrollBar::add-line, QScrollBar::sub-line, QScrollBar::add-page, QScrollBar::sub-page {"
      "  width: 0; height: 0; background: transparent; }",
      t, false));
}

QString chromeStyle(const Theme& theme, bool isPrivate) {
  return fill(
      "QWidget#forgeChrome, QWidget#forgeTabStrip { background: transparent; color: @text; }"
      "QWidget#forgeChrome QToolButton, QWidget#forgeFindBar QToolButton {"
      "  background: transparent; border: none; border-radius: 10px;"
      "  color: @text; padding: 5px; margin: 0; }"
      "QWidget#forgeChrome QToolButton:hover, QWidget#forgeFindBar QToolButton:hover {"
      "  background: @hover; }"
      "QWidget#forgeChrome QToolButton:pressed { background: @selected; }"
      "QWidget#forgeChrome QToolButton:focus, QWidget#forgeFindBar QToolButton:focus {"
      "  border: 1.5px solid @accent; padding: 3.5px; }"
      "QWidget#forgeChrome QToolButton::menu-indicator { image: none; width: 0; }"
      "QLineEdit#forgeAddress, QLineEdit#forgeFindInput {"
      "  background: @card; font-size: 13.5px; padding: 0 12px; min-height: 0; }"
      "QLabel#security { color: @text; font-size: 12.5px; padding: 0 4px; }"
      "QLabel#forgePrivateBadge { background: @accent; color: @onAccent;"
      "  border-radius: 10px; padding: 3px 10px; font-size: 12px; font-weight: 700; }"
      "QTabBar#forgeTabs { background: transparent; border: none; }"
      "QTabBar#forgeTabs::tab { background: transparent; color: @dim; border: none;"
      "  border-radius: 11px; padding: 6px 6px 6px 12px; margin: 0 3px 0 0;"
      "  min-width: 80px; max-width: 220px; }"
      "QTabBar#forgeTabs::tab:hover { background: @hover; color: @text; }"
      "QTabBar#forgeTabs::tab:selected { background: @selected; color: @text; font-weight: 700; }"
      "QWidget#forgeFindBar { background: @card; border-radius: 12px; }"
      "QWidget#forgeFindBar QLabel { background: transparent; color: @text; }"
      "QWidget#forgeSidebar { background: @sidebar; color: @text; }"
      "QWidget#forgeSidebar QListWidget QWidget { color: @text; background: transparent; }"
      "QWidget#forgeSidebar QListWidget { background: transparent; border: none; outline: none; }"
      "QWidget#forgeSidebar QListWidget::item { border-radius: 11px; margin: 0 0 3px 0; }"
      "QWidget#forgeSidebar QListWidget::item:hover { background: @hover; }"
      "QWidget#forgeSidebar QListWidget::item:selected { background: @selected; }"
      "QWidget#forgeSidebar QToolButton { background: transparent; border: none;"
      "  border-radius: 10px; color: @text; padding: 4px; }"
      "QWidget#forgeSidebar QToolButton:hover { background: @hover; }"
      "QLabel#forgeHoverLink, QLabel#fullScreenNotice { background: @surface; color: @text;"
      "  border-radius: 10px; font-size: 12.5px; }"
      "QFrame#interstitial QLabel#interstitialTitle { font-size: 20px; font-weight: 700; }"
      "QFrame#interstitial QLabel#interstitialText { color: @dim; font-size: 14px; }",
      theme, isPrivate);
}

Watcher::Watcher(QObject* parent) : QObject(parent), files_(this) {
  settle_.setSingleShot(true);
  settle_.setInterval(50);  // a writer's several events are one change
  connect(&settle_, &QTimer::timeout, this, &Watcher::check);
  auto soon = [this] { settle_.start(); };
  connect(&files_, &QFileSystemWatcher::fileChanged, this, soon);
  connect(&files_, &QFileSystemWatcher::directoryChanged, this, soon);
  watch();
  seen_ = state();
}

// The files, and their folders for the ones that are renamed into place or
// not there yet (the folder above until a folder exists).
void Watcher::watch() {
  QStringList want;
  for (const QString& file :
       {configDir() + "/theme.json", configDir() + "/forge.toml", stateFile()}) {
    if (QFile::exists(file)) want << file;
    QString dir = QFileInfo(file).path();
    while (!QDir(dir).exists() && dir.size() > 1) dir = QFileInfo(dir).path();
    want << dir;
  }
  want.removeDuplicates();
  const QStringList have = files_.files() + files_.directories();
  for (const QString& path : have) {
    if (!want.contains(path)) files_.removePath(path);
  }
  for (const QString& path : want) {
    if (!have.contains(path)) files_.addPath(path);
  }
}

QString Watcher::state() const {
  const Theme t = loadTheme();
  return QString("%1 %2 %3 %4 %5")
      .arg(t.dark)
      .arg(t.accent.name())
      .arg(t.radius)
      .arg(t.motion)
      .arg(wallpaperPath(t.dark));
}

void Watcher::check() {
  watch();
  const QString now = state();
  if (now == seen_) return;
  seen_ = now;
  emit changed();
}

QIcon icon(const QString& name, const QColor& color, int size) {
  const int dpr = 2;
  QPixmap pm(size * dpr, size * dpr);
  pm.setDevicePixelRatio(dpr);
  pm.fill(Qt::transparent);

  QPainter p(&pm);
  p.setRenderHint(QPainter::Antialiasing, true);
  p.scale(size / 20.0, size / 20.0);

  QPen pen(color, 1.75, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin);
  p.setPen(pen);
  p.setBrush(Qt::NoBrush);

  if (name == "back") {
    p.drawLine(QPointF(15, 10), QPointF(5, 10));
    p.drawPolyline(QPolygonF{QPointF(9.5, 5.5), QPointF(5, 10), QPointF(9.5, 14.5)});
  } else if (name == "forward") {
    p.drawLine(QPointF(5, 10), QPointF(15, 10));
    p.drawPolyline(QPolygonF{QPointF(10.5, 5.5), QPointF(15, 10), QPointF(10.5, 14.5)});
  } else if (name == "reload") {
    p.drawArc(QRectF(4.2, 4.2, 11.6, 11.6), 35 * 16, 290 * 16);
    p.drawPolyline(QPolygonF{QPointF(12.2, 4.3), QPointF(15.2, 6.2), QPointF(12.8, 8.6)});
  } else if (name == "stop" || name == "close") {
    const double d = name == "close" ? 4.2 : 4.5;
    p.drawLine(QPointF(10 - d, 10 - d), QPointF(10 + d, 10 + d));
    p.drawLine(QPointF(10 + d, 10 - d), QPointF(10 - d, 10 + d));
  } else if (name == "plus") {
    p.drawLine(QPointF(10, 5), QPointF(10, 15));
    p.drawLine(QPointF(5, 10), QPointF(15, 10));
  } else if (name == "shield" || name == "shield-off") {
    QPainterPath path;
    path.moveTo(10, 3.0);
    path.lineTo(15.8, 5.4);
    path.lineTo(15.8, 10.2);
    path.cubicTo(15.8, 13.7, 13.2, 16.0, 10, 17.3);
    path.cubicTo(6.8, 16.0, 4.2, 13.7, 4.2, 10.2);
    path.lineTo(4.2, 5.4);
    path.closeSubpath();
    p.drawPath(path);
    if (name == "shield") {
      p.drawPolyline(QPolygonF{QPointF(7.4, 10.2), QPointF(9.3, 12.1), QPointF(12.9, 8.1)});
    } else {
      p.drawLine(QPointF(7.2, 7.2), QPointF(12.8, 12.8));
    }
  } else if (name == "star" || name == "star-filled") {
    QPolygonF star;
    for (int i = 0; i < 10; i++) {
      const double ang = -M_PI_2 + i * M_PI / 5.0;
      const double rad = (i % 2 == 0) ? 7.0 : 3.1;
      star << QPointF(10 + rad * std::cos(ang), 10.3 + rad * std::sin(ang));
    }
    if (name == "star-filled") p.setBrush(color);
    p.drawPolygon(star);
  } else if (name == "menu") {
    p.drawLine(QPointF(4.8, 6.2), QPointF(15.2, 6.2));
    p.drawLine(QPointF(4.8, 10.0), QPointF(15.2, 10.0));
    p.drawLine(QPointF(4.8, 13.8), QPointF(15.2, 13.8));
  } else if (name == "download") {
    p.drawLine(QPointF(10, 3.8), QPointF(10, 12.2));
    p.drawPolyline(QPolygonF{QPointF(6.5, 9.2), QPointF(10, 12.6), QPointF(13.5, 9.2)});
    p.drawLine(QPointF(4.8, 15.8), QPointF(15.2, 15.8));
  } else if (name == "up") {
    p.drawPolyline(QPolygonF{QPointF(5.5, 12), QPointF(10, 7.5), QPointF(14.5, 12)});
  } else if (name == "down") {
    p.drawPolyline(QPolygonF{QPointF(5.5, 8), QPointF(10, 12.5), QPointF(14.5, 8)});
  } else if (name == "sidebar") {
    p.drawRoundedRect(QRectF(3.5, 4.5, 13, 11), 2.2, 2.2);
    p.drawLine(QPointF(8.0, 4.5), QPointF(8.0, 15.5));
  } else if (name == "globe") {
    p.drawEllipse(QPointF(10, 10), 6.8, 6.8);
    p.drawEllipse(QPointF(10, 10), 3.0, 6.8);
    p.drawLine(QPointF(3.2, 10), QPointF(16.8, 10));
  } else if (name == "lock") {
    p.drawRoundedRect(QRectF(5.5, 9.2, 9.0, 6.8), 1.8, 1.8);
    p.drawArc(QRectF(7.1, 4.4, 5.8, 7.4), 0, 180 * 16);
  }
  return QIcon(pm);
}

Qt::Edges resizeEdges(const QPoint& pos, const QSize& size, int margin) {
  Qt::Edges e;
  if (pos.x() < margin) e |= Qt::LeftEdge;
  if (pos.x() >= size.width() - margin) e |= Qt::RightEdge;
  if (pos.y() < margin) e |= Qt::TopEdge;
  if (pos.y() >= size.height() - margin) e |= Qt::BottomEdge;
  return e;
}

// --- WindowDots ---

WindowDots::WindowDots(QWidget* window, QWidget* parent)
    : QWidget(parent), window_(window) {
  setFixedSize(kHit + 2 * kPitch, kHit);
  setMouseTracking(true);
  setObjectName("windowDots");
  setAccessibleName("Close, minimise, maximise");
}

void WindowDots::setTheme(const Theme& theme) {
  theme_ = theme;
  update();
}

// Hit areas are the row's height and reach half way to the next dot.
int WindowDots::hitAt(const QPoint& p) const {
  if (!rect().contains(p)) return -1;
  return std::clamp((p.x() - (kHit - kPitch) / 2) / kPitch, 0, 2);
}

void WindowDots::enterEvent(QEnterEvent*) {
  hovered_ = true;
  update();
}

void WindowDots::leaveEvent(QEvent*) {
  hovered_ = false;
  pressed_ = -1;
  update();
}

void WindowDots::mouseMoveEvent(QMouseEvent* e) {
  const char* tips[] = {"Close window", "Minimise", "Maximise"};
  const int h = hitAt(e->position().toPoint());
  setToolTip(h < 0 ? QString() : QString(tips[h]));
}

void WindowDots::mousePressEvent(QMouseEvent* e) {
  if (e->button() == Qt::LeftButton) pressed_ = hitAt(e->position().toPoint());
}

void WindowDots::mouseReleaseEvent(QMouseEvent* e) {
  if (e->button() != Qt::LeftButton) return;
  const int hit = hitAt(e->position().toPoint());
  const int was = pressed_;
  pressed_ = -1;
  if (hit < 0 || hit != was) return;
  if (hit == 0) emit closeClicked();
  else if (hit == 1) emit minimizeClicked();
  else emit maximizeClicked();
}

void WindowDots::paintEvent(QPaintEvent*) {
  QPainter p(this);
  p.setRenderHint(QPainter::Antialiasing, true);
  const bool quiet = !hovered_ && window_ && !window_->isActiveWindow();
  const QColor faint = theme_.faint();
  for (int i = 0; i < 3; i++) {
    QColor color = i == 0 ? theme_.accent : faint;
    if (quiet) color.setAlphaF(color.alphaF() * (i == 0 ? 0.5f : 0.7f));
    const QPointF c(kHit / 2.0 + i * kPitch, height() / 2.0);
    p.setPen(Qt::NoPen);
    p.setBrush(color);
    p.drawEllipse(c, kDot / 2.0, kDot / 2.0);
    if (!hovered_) continue;
    p.setPen(QPen(i == 0 ? theme_.onAccent() : theme_.text(), 1.2, Qt::SolidLine, Qt::RoundCap));
    constexpr double r = 2.6;
    if (i == 0) {
      p.drawLine(c + QPointF(-r, -r), c + QPointF(r, r));
      p.drawLine(c + QPointF(r, -r), c + QPointF(-r, r));
    } else {
      p.drawLine(c + QPointF(-r, 0), c + QPointF(r, 0));
      if (i == 2) p.drawLine(c + QPointF(0, -r), c + QPointF(0, r));
    }
  }
}

}  // namespace glass
