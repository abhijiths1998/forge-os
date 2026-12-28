// The desktop's look for Prospector's widgets: theme.json with forge_ui's
// colours (apps/forge_ui/lib/src/palette.dart), the app-wide and window
// stylesheets, the window dots, the wallpaper and crisp vector icons.
#pragma once

#include <QColor>
#include <QIcon>
#include <QString>
#include <QTimer>
#include <QFileSystemWatcher>
#include <QWidget>

namespace glass {

// ForgePalette, resolved from theme.json. The defaults are the desktop's own:
// dark, Forge Glass's accent.
struct Theme {
  bool dark = true;
  QColor accent = QColor("#7f8ef5");
  int radius = 18;    // window corners
  bool motion = true;  // "animations": 0 turns it off

  QColor tint() const;       // the window's colour, opaque
  QColor window() const;     // behind everything: nothing on Forge's own glass
  QColor surface() const;    // menus, dialogs, tooltips
  QColor sidebar() const;
  QColor card() const;       // fields and tiles
  QColor selected() const;
  QColor hover() const;
  QColor faint() const;     // the quiet window dots, an unchecked box
  QColor text() const;
  QColor dim() const;
  QColor onAccent() const;
  QColor negative() const;
  QColor neutral() const;
  bool operator==(const Theme&) const = default;
};

// Whether the compositor draws the window's glass (a Forge session).
bool onForgeGlass();

// $XDG_CONFIG_HOME/forge/theme.json, or the desktop's defaults.
Theme loadTheme();

// The desktop's wallpaper for this mode, chosen as hearth-comp chooses it.
// Empty if there is none.
QString wallpaperPath(bool dark);

// Palette, font and stylesheet for menus, dialogs, tooltips and the rest.
void applyAppStyle(const Theme& theme);

// The browser window's own chrome, on top of the app style.
QString chromeStyle(const Theme& theme, bool isPrivate);

// Tells when theme.json or the wallpaper changes. Watches files: no polling.
class Watcher : public QObject {
  Q_OBJECT
 public:
  explicit Watcher(QObject* parent = nullptr);

 signals:
  void changed();

 private:
  void watch();
  void check();
  QString state() const;
  QFileSystemWatcher files_;
  QTimer settle_;
  QString seen_;
};

// Crisp built-in vector icons (never empty even without an icon theme).
QIcon icon(const QString& name, const QColor& color, int size = 18);

// Determine resize edges near the frameless window's border.
Qt::Edges resizeEdges(const QPoint& pos, const QSize& size, int margin = 7);

// The desktop's window dots (forge_ui's WindowDots): the accent closes, two
// quiet ones minimise and maximise, symbols show under the pointer.
class WindowDots : public QWidget {
  Q_OBJECT
 public:
  static constexpr int kHit = 28, kPitch = 21, kDot = 12;
  explicit WindowDots(QWidget* window, QWidget* parent = nullptr);
  void setTheme(const Theme& theme);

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
  Theme theme_;
  bool hovered_ = false;
  int pressed_ = -1;
};

}  // namespace glass
