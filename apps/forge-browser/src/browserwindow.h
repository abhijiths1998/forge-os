// A Forge Browser window: tabs, toolbar, address bar, find bar.
#pragma once

#include <QImage>
#include <QList>
#include <QMainWindow>
#include <QPointer>
#include <QUrl>

#include "glass.h"

class QCompleter;
class QLabel;
class QLineEdit;
class QStackedWidget;
class QStringListModel;
class QTabBar;
class QToolButton;
class QWebEngineDownloadRequest;
class QWebEngineFullScreenRequest;
class QWebEngineProfile;
class App;
class QWebEngineView;
class QWidget;
class TabSidebar;
class WebPage;

namespace adblock {
class Blocker;
}

class BrowserWindow : public QMainWindow {
  Q_OBJECT
 public:
  BrowserWindow(App* app, bool isPrivate);

  bool isPrivate() const { return private_; }
  QWebEngineView* current() const;
  // Redraws what was made from the old palette.
  void themeChanged();

  QWebEngineView* addTab(const QUrl& url = QUrl(), bool background = false,
                         WebPage* page = nullptr);
  QList<QUrl> tabUrls() const;

  // A bar under the toolbar, until closed; empty hides it.
  void showNotice(const QString& text);

  // Show a download in this window's downloads button.
  void trackDownload(QWebEngineDownloadRequest* download);

  static QUrl newTabUrl() { return QUrl("forge://newtab"); }
  static bool isNewTab(const QUrl& url) {
    return url.scheme() == "forge" && url.host() == "newtab";
  }
  // Text from the address bar as a URL, or a web search.
  static QUrl fromUserInput(const QString& text);

 protected:
  void closeEvent(QCloseEvent* event) override;
  bool eventFilter(QObject* watched, QEvent* event) override;
  void paintEvent(QPaintEvent* event) override;
  void resizeEvent(QResizeEvent* event) override;
  void mousePressEvent(QMouseEvent* event) override;
  void mouseMoveEvent(QMouseEvent* event) override;
  void mouseDoubleClickEvent(QMouseEvent* event) override;
  void changeEvent(QEvent* event) override;

 private:
  QWebEngineView* viewAt(int index) const;
  int indexOf(QWebEngineView* view) const;
  void closeTab(int index);
  void currentChanged(int index);
  void updateChrome();
  void updateShield();
  void updateSecurity(const QUrl& url);
  void navigate();
  void suggest(const QString& text);
  void toggleBookmark();
  void showFind();
  void find(bool backwards = false);
  void zoom(int step);  // 0 resets
  void openDevTools();
  void fullScreen(QWebEngineView* view, QWebEngineFullScreenRequest request);
  // Toolbar, sidebar, find bar and window as they were before a page's full
  // screen.
  void leaveFullScreen();
  void buildMenu();
  void buildShieldMenu();
  void addShortcuts();
  // Tabs in a sidebar on the left (TabSidebar) instead of across the top.
  void setVerticalTabs(bool vertical);
  void applyGlass();
  void applyViewportMask();
  void setTabCloseButton(int index);

  App* app_;
  bool private_;
  QWebEngineProfile* profile_;
  adblock::Blocker* blocker_;
  glass::Theme glassTheme_;
  QImage glassCache_;
  QSize glassCacheSize_;
  int glassCacheDpr_ = 0;
  glass::TrafficLights* lights_ = nullptr;
  QToolButton* newTabBtn_ = nullptr;
  QToolButton* findPrevBtn_ = nullptr;
  QToolButton* findNextBtn_ = nullptr;
  QToolButton* findCloseBtn_ = nullptr;
  QWidget* content_ = nullptr;
  QLabel* security_;
  QTabBar* tabs_;
  QStackedWidget* stack_;
  QWidget* chrome_;  // tab bar + toolbar, hidden in full screen
  QWidget* tabStrip_;  // the horizontal tab row
  class QHBoxLayout* tabRow_ = nullptr;
  QWidget* toolBar_ = nullptr;
  class QHBoxLayout* toolRow_ = nullptr;
  TabSidebar* sidebar_;
  QAction* verticalAction_;
  bool vertical_ = false;
  QToolButton* back_;
  QToolButton* forward_;
  QToolButton* reload_;
  QLineEdit* address_;
  QPointer<QWebEngineView> shown_;  // the tab the address bar is about
  QLabel* fullScreenNotice_ = nullptr;
  QStringListModel* suggestions_;
  QCompleter* completer_;
  QToolButton* shield_;
  QToolButton* star_;
  QToolButton* menu_;
  QToolButton* downloads_;
  QList<QWebEngineDownloadRequest*> downloadList_;
  QWidget* notice_;
  QLabel* noticeText_;
  QWidget* findBar_;
  QLineEdit* findText_;
  QLabel* hoverLink_;
  QList<QUrl> closed_;  // for Ctrl+Shift+T
  bool wasMaximized_ = false;
  QPointer<QWebEngineView> fullScreenView_;  // the tab whose page has the screen
  bool wasFullScreen_ = false;
  bool wasFinding_ = false;
};
