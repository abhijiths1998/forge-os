#include "glass.h"

#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QPalette>
#include <QStandardPaths>
#include <QtMath>

#include <algorithm>
#include <cmath>

namespace glass {
namespace {

inline double sdRBox(double px, double py, double hw, double hh, double r) {
  const double qx = std::abs(px) - hw + r;
  const double qy = std::abs(py) - hh + r;
  const double ox = qx > 0.0 ? qx : 0.0;
  const double oy = qy > 0.0 ? qy : 0.0;
  return std::min(std::max(qx, qy), 0.0) + std::hypot(ox, oy) - r;
}

inline double smooth(double e0, double e1, double x) {
  const double t = std::clamp((x - e0) / (e1 - e0), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

inline void over(double& dr, double& dg, double& db, double& da,
                 double sr, double sg, double sb, double sa) {
  if (sa <= 0.0) return;
  sa = std::min(sa, 1.0);
  const double inv = 1.0 - sa;
  dr = sr * sa + dr * inv;
  dg = sg * sa + dg * inv;
  db = sb * sa + db * inv;
  da = sa + da * inv;
}

QString rgbaCss(const QColor& c, double a) {
  return QString("rgba(%1,%2,%3,%4)")
      .arg(c.red())
      .arg(c.green())
      .arg(c.blue())
      .arg(QString::number(a, 'f', 3));
}

}  // namespace

Theme loadTheme() {
  Theme t;
  const QString cfg = QStandardPaths::writableLocation(QStandardPaths::ConfigLocation);
  QFile f(cfg + "/forge/theme.json");
  bool hasJson = false;
  if (f.open(QIODevice::ReadOnly)) {
    const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
    if (doc.isObject()) {
      hasJson = true;
      const QJsonObject o = doc.object();
      if (o.contains("dark") && o.value("dark").isBool()) {
        t.dark = o.value("dark").toBool();
      }
      if (o.contains("accent") && o.value("accent").isString()) {
        const QColor c(o.value("accent").toString());
        if (c.isValid()) t.accent = c;
      }
    }
  }
  if (hasJson) {
    if (t.dark) {
      t.base = QColor::fromHslF(std::max(0.0, double(t.accent.hslHueF())),
                                std::min(0.32, double(t.accent.hslSaturationF()) * 0.45),
                                0.085);
      t.text = QColor("#f3f1f6");
      t.dim = QColor(243, 241, 246, 178);
    } else {
      t.base = QColor::fromHslF(std::max(0.0, double(t.accent.hslHueF())),
                                std::min(0.18, double(t.accent.hslSaturationF()) * 0.25),
                                0.94);
      t.text = QColor("#14302f");
      t.dim = QColor(20, 48, 47, 175);
    }
  } else {
    // No theme.json (e.g. standalone Qt / qt6ct / tests): follow live QPalette.
    const QPalette pal = QGuiApplication::palette();
    t.base = pal.color(QPalette::Window);
    t.text = pal.color(QPalette::WindowText);
    t.dark = t.base.lightnessF() < 0.5;
    t.dim = QColor(t.text.red(), t.text.green(), t.text.blue(), 178);
  }
  return t;
}

QImage renderSlab(int lw, int lh, int dpr, double radius, double bevelW,
                  const Theme& theme, bool isPill) {
  if (lw <= 0 || lh <= 0) return {};
  dpr = std::max(1, dpr);
  const int pw = lw * dpr, ph = lh * dpr;
  QImage img(pw, ph, QImage::Format_ARGB32_Premultiplied);
  img.setDevicePixelRatio(dpr);

  const double hw = lw * 0.5, hh = lh * 0.5;
  const double r = std::min(radius, std::min(hw, hh));
  double Lx = -0.55, Ly = -0.83;
  const double invL = 1.0 / std::hypot(Lx, Ly);
  Lx *= invL;
  Ly *= invL;

  const QColor b = theme.base;
  const QColor ac = theme.accent;
  const double acH = std::max(0.0, double(ac.hslHueF()));
  const QColor c2 = QColor::fromHslF(std::fmod(acH + 0.11, 1.0),
                                    std::min(0.85, double(ac.hslSaturationF()) + 0.10),
                                    theme.dark ? 0.68 : 0.55);
  const double coolR = ac.redF() * 0.65 + 0.35 * 0.45;
  const double coolG = ac.greenF() * 0.65 + 0.35 * 0.88;
  const double coolB = ac.blueF() * 0.65 + 0.35 * 1.00;
  const double warmR = c2.redF() * 0.65 + 0.35 * 1.00;
  const double warmG = c2.greenF() * 0.65 + 0.35 * 0.78;
  const double warmB = c2.blueF() * 0.65 + 0.35 * 0.72;

  const double centerA = isPill ? (theme.dark ? 0.32 : 0.46) : (theme.dark ? 0.52 : 0.62);
  const double rimScale = isPill ? 1.0 : 1.05;

  for (int py = 0; py < ph; py++) {
    const double y = (py + 0.5) / dpr;
    const double oy = y - hh;
    const double nyDome = oy / std::max(hh, 1.0);
    auto* row = reinterpret_cast<QRgb*>(img.scanLine(py));

    for (int px = 0; px < pw; px++) {
      const double x = (px + 0.5) / dpr;
      const double ox = x - hw;
      const double d = sdRBox(ox, oy, hw, hh, r);
      if (d > 1.2) {
        row[px] = 0;
        continue;
      }
      const double cov = std::clamp(0.5 - d, 0.0, 1.0);

      const double gx = sdRBox(ox + 1.0, oy, hw, hh, r) - sdRBox(ox - 1.0, oy, hw, hh, r);
      const double gy = sdRBox(ox, oy + 1.0, hw, hh, r) - sdRBox(ox, oy - 1.0, hw, hh, r);
      const double glen = std::hypot(gx, gy);
      const double nx = glen > 1e-4 ? gx / glen : 0.0;
      const double ny = glen > 1e-4 ? gy / glen : -1.0;
      const double a = nx * Lx + ny * Ly;

      const double t = std::clamp(-d / bevelW, 0.0, 1.0);
      const double u = 1.0 - t;
      const double curve = u * u * (1.6 - 0.6 * u);

      // Porter-Duff premultiplied body tint.
      double ca = centerA;
      double cr = b.redF() * ca, cg = b.greenF() * ca, cb = b.blueF() * ca;

      // Subtle glossy wet dome sheen across upper edge.
      const double nxDome = ox / std::max(hw, 1.0);
      const double diag = (-0.55 * nxDome - 0.83 * nyDome) * 0.5 + 0.5;
      const double sheen = std::pow(std::clamp(diag, 0.0, 1.0), 4.0) * (isPill ? 0.14 : 0.10);
      const double arcY = nyDome + (isPill ? 0.45 : 0.90 - 0.04 * nxDome * nxDome);
      const double gloss = std::exp(-(arcY * arcY) / (isPill ? 0.12 : 0.014)) *
                           (1.0 - 0.5 * nxDome * nxDome) * (isPill ? 0.18 : 0.12);
      over(cr, cg, cb, ca, 1.0, 1.0, 1.0, sheen + gloss);

      // Internal dark refraction trough just inside the lip.
      const double troughPos = isPill ? 4.0 : 8.0;
      const double troughW = isPill ? 2.2 : 4.0;
      const double trough = std::exp(-std::pow((d + troughPos) / troughW, 2.0)) *
                            (0.45 + 0.55 * std::max(a, 0.0)) * (theme.dark ? 0.22 : 0.10);
      over(cr, cg, cb, ca, 0.0, 0.0, 0.02, trough);

      // Chromatic prismatic dispersion inside the curved meniscus bevel.
      if (u > 0.01) {
        const double disp = curve * smooth(0.0, 0.55, u);
        const double phase = 0.5 + 0.5 * std::sin(std::atan2(ny, nx) * 2.0 + 0.85);
        const double pr = coolR + (warmR - coolR) * phase;
        const double pg = coolG + (warmG - coolG) * phase;
        const double pb = coolB + (warmB - coolB) * phase;
        over(cr, cg, cb, ca, pr, pg, pb, disp * (0.12 + 0.22 * std::abs(a)) * rimScale);

        const double spec = std::pow(std::max(a, 0.0), 2.1) +
                            0.72 * std::pow(std::max(-a, 0.0), 2.8);
        over(cr, cg, cb, ca, 1.0, 1.0, 1.0, disp * u * (0.05 + 0.30 * spec) * rimScale);
      }

      // Opposite inner caustic bounce glow.
      const double cPos = isPill ? 7.0 : 14.0;
      const double cW = isPill ? 2.6 : 4.4;
      const double caustic = std::exp(-std::pow((d + cPos) / cW, 2.0)) *
                             std::pow(std::max(-a, 0.0), 1.7) * 0.24;
      over(cr, cg, cb, ca, 0.65 + 0.35 * c2.redF(), 0.65 + 0.35 * c2.greenF(),
           0.65 + 0.35 * c2.blueF(), caustic);

      // Sharp outer Fresnel specular rim.
      const double rimEdge = smooth(2.0, 0.25, std::abs(d + 1.1));
      if (rimEdge > 0.001) {
        const double spec = std::pow(std::max(a, 0.0), 2.0) +
                            0.78 * std::pow(std::max(-a, 0.0), 2.6);
        const double rimA = rimEdge * (0.16 + 0.78 * spec) * rimScale;
        const double wt = std::clamp(0.45 + 0.55 * spec, 0.0, 1.0);
        double rr = (a > 0.15 ? coolR : warmR);
        double rg = (a > 0.15 ? coolG : warmG);
        double rb = (a > 0.15 ? coolB : warmB);
        rr = rr + (1.0 - rr) * wt;
        rg = rg + (1.0 - rg) * wt;
        rb = rb + (1.0 - rb) * wt;
        over(cr, cg, cb, ca, rr, rg, rb, rimA);
      }

      const double fa = std::clamp(ca, 0.0, 1.0) * cov;
      if (fa <= 1e-4) {
        row[px] = 0;
      } else {
        const int A = std::clamp(int(std::lrint(fa * 255.0)), 0, 255);
        const int R = std::clamp(int(std::lrint(std::clamp(cr, 0.0, 1.0) * cov * 255.0)), 0, A);
        const int G = std::clamp(int(std::lrint(std::clamp(cg, 0.0, 1.0) * cov * 255.0)), 0, A);
        const int B = std::clamp(int(std::lrint(std::clamp(cb, 0.0, 1.0) * cov * 255.0)), 0, A);
        row[px] = qRgba(R, G, B, A);
      }
    }
  }
  return img;
}

QString chromeStyle(const Theme& theme, bool isPrivate) {
  const QString txt = theme.text.name();
  const QString dim = rgbaCss(theme.text, theme.dark ? 0.68 : 0.66);
  const QString hoverBg = rgbaCss(theme.text, theme.dark ? 0.13 : 0.10);
  const QString activeBg = rgbaCss(theme.text, theme.dark ? 0.17 : 0.14);
  const QString activeRim = rgbaCss(theme.text, theme.dark ? 0.24 : 0.20);
  const QString pillBg = isPrivate
                             ? "rgba(86, 52, 128, 0.34)"
                             : (theme.dark ? "rgba(8, 12, 26, 0.34)" : "rgba(255, 255, 255, 0.56)");
  const QString pillBorder = rgbaCss(theme.text, theme.dark ? 0.18 : 0.16);
  const QString focusBorder = rgbaCss(theme.accent, 0.85);
  const QString sep = rgbaCss(theme.text, theme.dark ? 0.14 : 0.14);
  const QString badge = isPrivate ? "rgba(182, 146, 255, 0.28)" : rgbaCss(theme.accent, 0.22);

  return QString(
             "QWidget#forgeChrome, QWidget#forgeFindBar, QWidget#forgeTabStrip {"
             "  background: transparent; color: %1; font-family: \"Plus Jakarta Sans\", sans-serif;"
             "}"
             "QWidget#forgeChrome QToolButton, QWidget#forgeFindBar QToolButton {"
             "  background: transparent; border: none; border-radius: 9px;"
             "  color: %1; padding: 5px; margin: 0; font-size: 12px; font-weight: 500;"
             "}"
             "QWidget#forgeChrome QToolButton:hover, QWidget#forgeFindBar QToolButton:hover {"
             "  background: %3;"
             "}"
             "QWidget#forgeChrome QToolButton:pressed {"
             "  background: %4;"
             "}"
             "QWidget#forgeChrome QToolButton::menu-indicator { image: none; width: 0; }"
             "QLineEdit#forgeAddress, QLineEdit#forgeFindInput {"
             "  background: %6; color: %1;"
             "  border: 1px solid %7; border-radius: 16px;"
             "  padding: 0 14px; font-size: 13px; selection-background-color: %8;"
             "}"
             "QLineEdit#forgeAddress:focus, QLineEdit#forgeFindInput:focus {"
             "  border: 1.5px solid %8;"
             "  background: %9;"
             "}"
             "QLabel#security { color: %1; font-size: 12px; padding: 0 4px; }"
             "QLabel#forgePrivateBadge {"
             "  background: %10; color: %1; border: 1px solid %7;"
             "  border-radius: 10px; padding: 2px 9px; font-size: 11px; font-weight: 600;"
             "}"
             "QTabBar#forgeTabs {"
             "  background: transparent; border: none;"
             "}"
             "QTabBar#forgeTabs::tab {"
             "  background: transparent; color: %2;"
             "  border: 1px solid transparent; border-radius: 10px;"
             "  padding: 5px 8px 5px 12px; margin: 2px 3px 2px 0;"
             "  font-size: 12px; font-weight: 500; min-width: 80px; max-width: 220px;"
             "}"
             "QTabBar#forgeTabs::tab:hover {"
             "  background: %3; color: %1;"
             "}"
             "QTabBar#forgeTabs::tab:selected {"
             "  background: %4; color: %1;"
             "  border: 1px solid %5;"
             "}"
             "QWidget#forgeFindBar {"
             "  border-top: 1px solid %11;"
             "}"
             "QWidget#forgeSidebar {"
             "  background: %12; border-right: 1px solid %11; color: %1;"
             "}"
             "QWidget#forgeSidebar QListWidget QWidget { color: %1; }"
             "QWidget#forgeSidebar QListWidget {"
             "  background: transparent; border: none; outline: none;"
             "}"
             "QWidget#forgeSidebar QListWidget::item {"
             "  border-radius: 9px; margin: 1px 0;"
             "}"
             "QWidget#forgeSidebar QListWidget::item:hover {"
             "  background: %3;"
             "}"
             "QWidget#forgeSidebar QListWidget::item:selected {"
             "  background: %4;"
             "}"
             "QWidget#forgeSidebar QToolButton {"
             "  background: transparent; border: none; border-radius: 8px; color: %1; padding: 4px;"
             "}"
             "QWidget#forgeSidebar QToolButton:hover { background: %3; }"
             "QLabel#forgeHoverLink {"
             "  background: %13; color: %1; border: 1px solid %7;"
             "  border-radius: 8px; font-size: 11px; padding: 3px 9px;"
             "}")
      .arg(txt, dim, hoverBg, activeBg, activeRim, pillBg, pillBorder, focusBorder,
           isPrivate ? "rgba(92, 56, 138, 0.46)"
                     : (theme.dark ? "rgba(10, 16, 34, 0.50)" : "rgba(255, 255, 255, 0.78)"),
           badge, sep,
           theme.dark ? "rgba(10, 14, 28, 0.48)" : "rgba(244, 249, 246, 0.58)",
           theme.dark ? "rgba(12, 16, 32, 0.86)" : "rgba(244, 249, 246, 0.90)");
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

// --- TrafficLights ---

TrafficLights::TrafficLights(QWidget* window, QWidget* parent)
    : QWidget(parent), window_(window) {
  setFixedSize(62, 28);
  setMouseTracking(true);
  setCursor(Qt::ArrowCursor);
}

int TrafficLights::hitAt(const QPoint& p) const {
  for (int i = 0; i < 3; i++) {
    const QPointF c(10.0 + i * 20.0, height() * 0.5);
    if (std::hypot(p.x() - c.x(), p.y() - c.y()) <= 8.5) return i;
  }
  return -1;
}

void TrafficLights::enterEvent(QEnterEvent*) {
  hovered_ = true;
  update();
}

void TrafficLights::leaveEvent(QEvent*) {
  hovered_ = false;
  pressed_ = -1;
  update();
}

void TrafficLights::mouseMoveEvent(QMouseEvent* e) {
  const int h = hitAt(e->position().toPoint());
  if (h == 0) setToolTip("Close window");
  else if (h == 1) setToolTip("Minimise");
  else if (h == 2) setToolTip("Maximise");
  else setToolTip({});
}

void TrafficLights::mousePressEvent(QMouseEvent* e) {
  if (e->button() != Qt::LeftButton) return;
  pressed_ = hitAt(e->position().toPoint());
  update();
}

void TrafficLights::mouseReleaseEvent(QMouseEvent* e) {
  if (e->button() != Qt::LeftButton) return;
  const int hit = hitAt(e->position().toPoint());
  const int was = pressed_;
  pressed_ = -1;
  update();
  if (hit < 0 || hit != was) return;
  if (hit == 0) emit closeClicked();
  else if (hit == 1) emit minimizeClicked();
  else emit maximizeClicked();
}

void TrafficLights::paintEvent(QPaintEvent*) {
  QPainter p(this);
  p.setRenderHint(QPainter::Antialiasing, true);
  const bool active = !window_ || window_->isActiveWindow();
  static const QColor fills[3] = {QColor("#ff5f57"), QColor("#febc2e"), QColor("#28c840")};
  static const QColor hoverFills[3] = {QColor("#ff6e66"), QColor("#ffc84a"), QColor("#36d44e")};
  static const QColor glyphs[3] = {QColor("#4d0000"), QColor("#6e4500"), QColor("#005200")};

  for (int i = 0; i < 3; i++) {
    const QPointF c(10.0 + i * 20.0, height() * 0.5);
    if (active || hovered_) {
      p.setBrush(pressed_ == i ? fills[i].darker(115) : (hovered_ ? hoverFills[i] : fills[i]));
      p.setPen(QPen(QColor(0, 0, 0, 72), 0.7));
    } else {
      p.setBrush(QColor(255, 255, 255, 62));
      p.setPen(Qt::NoPen);
    }
    p.drawEllipse(c, 6.0, 6.0);

    if (hovered_) {
      p.setPen(QPen(glyphs[i], 1.35, Qt::SolidLine, Qt::RoundCap));
      if (i == 0) {
        p.drawLine(c + QPointF(-2.5, -2.5), c + QPointF(2.5, 2.5));
        p.drawLine(c + QPointF(2.5, -2.5), c + QPointF(-2.5, 2.5));
      } else if (i == 1) {
        p.drawLine(c + QPointF(-3.0, 0), c + QPointF(3.0, 0));
      } else {
        p.drawLine(c + QPointF(-3.0, 0), c + QPointF(3.0, 0));
        p.drawLine(c + QPointF(0, -3.0), c + QPointF(0, 3.0));
      }
    }
  }
}

}  // namespace glass
