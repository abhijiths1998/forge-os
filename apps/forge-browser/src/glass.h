// Liquid glass rendering helpers for Forge Browser: SDF meniscus slab/pill
// surfaces, theme loader (theme.json), Mac-style traffic lights, and crisp
// vector toolbar icons so nothing depends on the system icon theme.
#pragma once

#include <QColor>
#include <QIcon>
#include <QImage>
#include <QWidget>

namespace glass {

struct Theme {
  bool dark = true;
  QColor accent = QColor("#7f8ef5");
  QColor base = QColor("#0e1326");
  QColor text = QColor("#f3f1f6");
  QColor dim = QColor(243, 241, 246, 178);
};

// Loads ~/.config/forge/theme.json, falling back to Still Water dark defaults.
Theme loadTheme();

// Renders a sculpted liquid-glass rounded slab (Porter-Duff premultiplied):
// faint theme tint, curved specular dome, dark refraction trough, chromatic
// edge dispersion, caustic bounce glow, and sharp Fresnel rim.
QImage renderSlab(int lw, int lh, int dpr, double radius, double bevelW,
                  const Theme& theme, bool isPill);

// Draws a liquid-glass stylesheet snippet for browser chrome widgets.
QString chromeStyle(const Theme& theme, bool isPrivate);

// Crisp built-in vector icons (never empty even without an icon theme).
QIcon icon(const QString& name, const QColor& color, int size = 18);

// Determine resize edges near the frameless window's border.
Qt::Edges resizeEdges(const QPoint& pos, const QSize& size, int margin = 7);

// Top-left macOS-style traffic light buttons (Close / Minimise / Maximise).
class TrafficLights : public QWidget {
  Q_OBJECT
 public:
  explicit TrafficLights(QWidget* window, QWidget* parent = nullptr);

 signals:
  void closeClicked();
  void minimizeClicked();
  void maximizeClicked();

 protected:
  void enterEvent(QEnterEvent* event) override;
  void leaveEvent(QEvent* event) override;
  void paintEvent(QPaintEvent* event) override;
  void mouseMoveEvent(QMouseEvent* event) override;
  void mousePressEvent(QMouseEvent* event) override;
  void mouseReleaseEvent(QMouseEvent* event) override;

 private:
  int hitAt(const QPoint& p) const;
  QWidget* window_;
  bool hovered_ = false;
  int pressed_ = -1;
};

}  // namespace glass
