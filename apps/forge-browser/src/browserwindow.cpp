#include "browserwindow.h"

#include <QAction>
#include <QApplication>
#include <QCloseEvent>
#include <QCompleter>
#include <QDesktopServices>
#include <QDir>
#include <QFileDialog>
#include <QFocusEvent>
#include <QHBoxLayout>
#include <QIcon>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QProcess>
#include <QRegion>
#include <QResizeEvent>
#include <QSettings>
#include <QShortcut>
#include <QStackedWidget>
#include <QStandardPaths>
#include <QStringListModel>
#include <QTabBar>
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>
#include <QWindow>
#include <QWebEngineCookieStore>
#include <QWebEngineDownloadRequest>
#include <QWebEngineFindTextResult>
#include <QWebEngineFullScreenRequest>
#include <QWebEngineHistory>
#include <QWebEngineProfile>
#include <QWebEngineView>

#include "adblock.h"
#include "app.h"
#include "bookmarks.h"
#include "downloads.h"
#include "launch.h"
#include "policy.h"
#include "privacypage.h"
#include "urls.h"
#include "tabsidebar.h"
#include "webpage.h"

namespace {

constexpr int kMaxTitle = 28;
const QList<double> kZoomLevels = {0.5, 0.67, 0.75, 0.8, 0.9, 1.0,
                                   1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0};

QToolButton* toolButton(const QString& icon, const QString& tip) {
  auto* b = new QToolButton;
  b->setIcon(QIcon::fromTheme(icon));
  b->setToolTip(tip);
  b->setAutoRaise(true);
  b->setIconSize(QSize(18, 18));
  return b;
}

QString elided(const QString& title) {
  return title.size() > kMaxTitle ? title.left(kMaxTitle - 1) + "…" : title;
}

// QTabBar subclass that keeps sizeHint snug against the last tab pill so the
// "+" button never drifts far right behind hidden scroll buttons. It adds up the
// tabs' own sizes: tabRect() moves when the bar scrolls, so measuring from it made
// the bar narrower, which scrolled it more, until the tabs were out of sight.
class PillTabBar : public QTabBar {
 public:
  using QTabBar::QTabBar;
  QSize sizeHint() const override {
    QSize s = QTabBar::sizeHint();
    if (count() > 0) {
      int width = 0;
      for (int i = 0; i < count(); i++) width += tabSizeHint(i).width();
      s.setWidth(width + 2);
    } else {
      s.setWidth(0);
    }
    return s;
  }
  QSize minimumSizeHint() const override {
    return QSize(0, QTabBar::minimumSizeHint().height());
  }
 protected:
  void tabInserted(int i) override {
    QTabBar::tabInserted(i);
    updateGeometry();
  }
  void tabRemoved(int i) override {
    QTabBar::tabRemoved(i);
    updateGeometry();
  }
  void tabLayoutChange() override {
    QTabBar::tabLayoutChange();
    updateGeometry();
  }
};

}  // namespace

QUrl BrowserWindow::fromUserInput(const QString& input) {
  const QString text = input.trimmed();
  if (text.isEmpty()) return newTabUrl();
  const bool hasScheme = text.contains("://") || text.startsWith("about:") ||
                         text.startsWith("file:") || text.startsWith("forge:");
  const bool looksLikeHost =
      !text.contains(' ') &&
      (text.contains('.') || text.startsWith("localhost") || text.contains(':'));
  if (hasScheme || looksLikeHost) {
    const QUrl url = QUrl::fromUserInput(text);
    // javascript: in the address bar is how "paste this" attacks work.
    if (url.isValid() && url.scheme() != "javascript") return url;
  }
  QUrl search("https://duckduckgo.com/");
  search.setQuery("q=" + QUrl::toPercentEncoding(text));
  return search;
}

BrowserWindow::BrowserWindow(App* app, bool isPrivate)
    : app_(app),
      private_(isPrivate),
      profile_(isPrivate ? app->privateProfile() : app->profile()),
      blocker_(app->blocker()),
      glassTheme_(glass::loadTheme()) {
  setAttribute(Qt::WA_DeleteOnClose);
  setAttribute(Qt::WA_TranslucentBackground);
  setWindowFlags(windowFlags() | Qt::FramelessWindowHint);
  setMouseTracking(true);
  setWindowIcon(QIcon::fromTheme("org.forgeos.browser"));
  resize(1280, 820);

  // --- Tab strip (integrated top-left Mac lights + pill tabs + new tab).
  tabs_ = new PillTabBar;
  tabs_->setObjectName("forgeTabs");
  tabs_->setDocumentMode(true);
  tabs_->setTabsClosable(false);
  tabs_->setMovable(true);
  tabs_->setExpanding(false);
  tabs_->setUsesScrollButtons(true);
  tabs_->setElideMode(Qt::ElideRight);
  tabs_->setDrawBase(false);
  tabs_->setSizePolicy(QSizePolicy::Maximum, QSizePolicy::Preferred);
  tabs_->setSelectionBehaviorOnRemove(QTabBar::SelectPreviousTab);
  newTabBtn_ = toolButton("tab-new", "New tab (Ctrl+T)");
  newTabBtn_->setFixedSize(28, 28);
  connect(newTabBtn_, &QToolButton::clicked, this, [this] { addTab(); });

  lights_ = new glass::TrafficLights(this);
  connect(lights_, &glass::TrafficLights::closeClicked, this, &QWidget::close);
  connect(lights_, &glass::TrafficLights::minimizeClicked, this, &QWidget::showMinimized);
  connect(lights_, &glass::TrafficLights::maximizeClicked, this, [this] {
    if (isMaximized()) showNormal();
    else showMaximized();
  });

  tabStrip_ = new QWidget;
  tabStrip_->setObjectName("forgeTabStrip");
  tabStrip_->setFixedHeight(40);
  tabStrip_->installEventFilter(this);
  tabRow_ = new QHBoxLayout(tabStrip_);
  tabRow_->setContentsMargins(12, 6, 12, 2);
  tabRow_->setSpacing(4);
  tabRow_->addWidget(lights_, 0, Qt::AlignVCenter);
  tabRow_->addSpacing(6);
  tabRow_->addWidget(tabs_, 0, Qt::AlignVCenter);
  tabRow_->addWidget(newTabBtn_, 0, Qt::AlignVCenter);
  tabRow_->addStretch(1);
  if (private_) {
    auto* badge = new QLabel("Private");
    badge->setObjectName("forgePrivateBadge");
    tabRow_->addWidget(badge, 0, Qt::AlignVCenter);
  }

  // --- Toolbar.
  back_ = toolButton("go-previous", "Back (Alt+Left)");
  forward_ = toolButton("go-next", "Forward (Alt+Right)");
  reload_ = toolButton("view-refresh", "Reload (F5)");
  for (QToolButton* b : {back_, forward_, reload_}) b->setFixedSize(30, 30);
  address_ = new QLineEdit;
  address_->setObjectName("forgeAddress");
  address_->setPlaceholderText("Search or enter address");
  address_->setClearButtonEnabled(true);
  address_->setMinimumHeight(32);
  suggestions_ = new QStringListModel(this);
  completer_ = new QCompleter(suggestions_, this);
  completer_->setCompletionMode(QCompleter::UnfilteredPopupCompletion);
  completer_->setCaseSensitivity(Qt::CaseInsensitive);
  address_->setCompleter(completer_);
  address_->installEventFilter(this);
  // Walking the suggestions is the user's text too (the completer sets it as
  // if the program had).
  connect(completer_, qOverload<const QString&>(&QCompleter::highlighted), this,
          [this] { address_->setModified(true); });
  security_ = new QLabel;
  security_->setObjectName("security");
  security_->setTextFormat(Qt::RichText);
  security_->setContentsMargins(4, 0, 4, 0);
  shield_ = toolButton("security-high", "Shields");
  shield_->setObjectName("shields");
  shield_->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
  shield_->setPopupMode(QToolButton::InstantPopup);
  shield_->setMinimumHeight(30);
  star_ = toolButton("bookmark-new", "Bookmark this page (Ctrl+D)");
  star_->setFixedSize(30, 30);
  menu_ = toolButton("application-menu", "Menu");
  menu_->setFixedSize(30, 30);
  menu_->setPopupMode(QToolButton::InstantPopup);
  downloads_ = toolButton("folder-download", "Downloads");
  downloads_->setFixedSize(30, 30);
  downloads_->setPopupMode(QToolButton::InstantPopup);
  downloads_->setMenu(new QMenu(this));
  downloads_->hide();

  toolBar_ = new QWidget;
  toolBar_->installEventFilter(this);
  toolRow_ = new QHBoxLayout(toolBar_);
  toolRow_->setContentsMargins(10, 4, 10, 8);
  toolRow_->setSpacing(4);
  for (QWidget* w : {static_cast<QWidget*>(back_), static_cast<QWidget*>(forward_),
                     static_cast<QWidget*>(reload_)}) {
    toolRow_->addWidget(w);
  }
  toolRow_->addSpacing(4);
  toolRow_->addWidget(security_);
  toolRow_->addWidget(address_, 1);
  toolRow_->addSpacing(4);
  toolRow_->addWidget(shield_);
  toolRow_->addWidget(downloads_);
  toolRow_->addWidget(star_);
  toolRow_->addWidget(menu_);

  chrome_ = new QWidget;
  chrome_->setObjectName("forgeChrome");
  auto* chromeLayout = new QVBoxLayout(chrome_);
  chromeLayout->setContentsMargins(0, 0, 0, 0);
  chromeLayout->setSpacing(0);
  chromeLayout->addWidget(tabStrip_);
  chromeLayout->addWidget(toolBar_);

  // --- Notice.
  notice_ = new QWidget;
  notice_->setObjectName("forgeFindBar");  // the same glass
  auto* noticeRow = new QHBoxLayout(notice_);
  noticeRow->setContentsMargins(12, 5, 12, 5);
  noticeText_ = new QLabel;
  noticeText_->setObjectName("notice");
  noticeText_->setTextFormat(Qt::PlainText);
  noticeText_->setWordWrap(true);
  auto* noticeClose = toolButton("window-close", "Dismiss");
  noticeRow->addWidget(noticeText_, 1);
  noticeRow->addWidget(noticeClose);
  notice_->hide();
  connect(noticeClose, &QToolButton::clicked, notice_, &QWidget::hide);

  // --- Find bar.
  findBar_ = new QWidget;
  findBar_->setObjectName("forgeFindBar");
  auto* findRow = new QHBoxLayout(findBar_);
  findRow->setContentsMargins(12, 5, 12, 5);
  findText_ = new QLineEdit;
  findText_->setObjectName("forgeFindInput");
  findText_->setPlaceholderText("Find in page");
  findText_->setMaximumWidth(320);
  findText_->setMinimumHeight(28);
  findPrevBtn_ = toolButton("go-up", "Previous (Shift+Enter)");
  findNextBtn_ = toolButton("go-down", "Next (Enter)");
  findCloseBtn_ = toolButton("window-close", "Close (Esc)");
  findRow->addWidget(findText_);
  findRow->addWidget(findPrevBtn_);
  findRow->addWidget(findNextBtn_);
  findRow->addStretch();
  findRow->addWidget(findCloseBtn_);
  findBar_->hide();
  connect(findText_, &QLineEdit::textEdited, this, [this] { find(); });
  connect(findText_, &QLineEdit::returnPressed, this, [this] {
    find(QApplication::keyboardModifiers() & Qt::ShiftModifier);
  });
  connect(findPrevBtn_, &QToolButton::clicked, this, [this] { find(true); });
  connect(findNextBtn_, &QToolButton::clicked, this, [this] { find(); });
  connect(findCloseBtn_, &QToolButton::clicked, this, [this] {
    findBar_->hide();
    if (current()) current()->findText(QString());
  });

  // --- Pages.
  stack_ = new QStackedWidget;
  hoverLink_ = new QLabel(stack_);
  hoverLink_->setObjectName("forgeHoverLink");
  hoverLink_->setAutoFillBackground(false);
  hoverLink_->setContentsMargins(8, 3, 8, 3);
  hoverLink_->hide();

  // Pages, with the vertical tab sidebar docked to their left (or floating
  // over them when it auto-hides).
  content_ = new QWidget;
  content_->setAutoFillBackground(true);
  content_->setAttribute(Qt::WA_OpaquePaintEvent);
  content_->installEventFilter(this);
  auto* contentLayout = new QHBoxLayout(content_);
  contentLayout->setContentsMargins(0, 0, 0, 0);
  contentLayout->setSpacing(0);
  contentLayout->addWidget(stack_, 1);
  sidebar_ = new TabSidebar(tabs_, content_, contentLayout);

  auto* central = new QWidget;
  central->setAttribute(Qt::WA_TranslucentBackground);
  auto* layout = new QVBoxLayout(central);
  // Thin 3px inset keeps the liquid-glass outer rim crisp around pages.
  layout->setContentsMargins(3, 0, 3, 3);
  layout->setSpacing(0);
  layout->addWidget(chrome_);
  layout->addWidget(notice_);
  layout->addWidget(findBar_);
  layout->addWidget(content_, 1);
  setCentralWidget(central);

  connect(tabs_, &QTabBar::currentChanged, this, &BrowserWindow::currentChanged);
  connect(tabs_, &QTabBar::tabCloseRequested, this, &BrowserWindow::closeTab);
  connect(tabs_, &QTabBar::tabMoved, this, [this](int from, int to) {
    QWidget* w = stack_->widget(from);
    stack_->removeWidget(w);
    stack_->insertWidget(to, w);
    stack_->setCurrentIndex(tabs_->currentIndex());
    sidebar_->refresh();
  });
  connect(sidebar_, &TabSidebar::newTabRequested, this, [this] { addTab(); });
  connect(sidebar_, &TabSidebar::closeRequested, this, &BrowserWindow::closeTab);
  connect(sidebar_, &TabSidebar::modeChanged, this, [](TabSidebar::Mode mode) {
    QSettings().setValue("tabs/sidebarMode", static_cast<int>(mode));
  });
  connect(back_, &QToolButton::clicked, this, [this] { current()->back(); });
  connect(forward_, &QToolButton::clicked, this, [this] { current()->forward(); });
  connect(reload_, &QToolButton::clicked, this, [this] {
    auto* v = current();
    if (v->page()->isLoading()) {
      v->stop();
    } else {
      v->reload();
    }
  });
  connect(address_, &QLineEdit::returnPressed, this, &BrowserWindow::navigate);
  connect(address_, &QLineEdit::textEdited, this, &BrowserWindow::suggest);
  connect(completer_, qOverload<const QString&>(&QCompleter::activated), this,
          [this](const QString& text) {
            address_->setText(text.section("  —  ", -1));
            navigate();
          });
  connect(star_, &QToolButton::clicked, this, &BrowserWindow::toggleBookmark);
  connect(blocker_, &adblock::Blocker::blocked, this, [this](const QString& host) {
    if (current() && current()->url().host().toLower() == host) updateShield();
  });

  buildMenu();
  buildShieldMenu();
  addShortcuts();
  applyGlass();

  QSettings settings;
  sidebar_->setMode(static_cast<TabSidebar::Mode>(
      settings.value("tabs/sidebarMode", TabSidebar::Expanded).toInt()));
  setVerticalTabs(settings.value("tabs/vertical", false).toBool());
}

QWebEngineView* BrowserWindow::current() const {
  return qobject_cast<QWebEngineView*>(stack_->currentWidget());
}

QWebEngineView* BrowserWindow::viewAt(int index) const {
  return qobject_cast<QWebEngineView*>(stack_->widget(index));
}

int BrowserWindow::indexOf(QWebEngineView* view) const {
  return stack_->indexOf(view);
}

QList<QUrl> BrowserWindow::tabUrls() const {
  QList<QUrl> urls;
  for (int i = 0; i < stack_->count(); i++) urls.append(viewAt(i)->url());
  return urls;
}

QWebEngineView* BrowserWindow::addTab(const QUrl& url, bool background,
                                      WebPage* page) {
  auto* view = new QWebEngineView;
  const bool plain = page == nullptr;  // not opened by a link or script
  if (plain) page = new WebPage(app_, profile_);
  page->setParent(view);
  page->setBackgroundColor(glassTheme_.base);
  view->setPage(page);

  // Foreground tabs open next to the current one; background ones (restored
  // tabs, middle-clicked links) queue at the end, in order.
  const int index = background ? tabs_->count() : tabs_->currentIndex() + 1;
  stack_->insertWidget(index, view);
  tabs_->insertTab(index, "New Tab");
  setTabCloseButton(index);
  sidebar_->refresh();

  connect(view, &QWebEngineView::titleChanged, this, [this, view](const QString& t) {
    const int i = indexOf(view);
    if (i < 0) return;
    tabs_->setTabText(i, elided(t.isEmpty() ? "New Tab" : t));
    tabs_->setTabToolTip(i, urls::tooltip(t));
    tabs_->updateGeometry();
    sidebar_->refresh();
    if (view == current()) updateChrome();
  });
  connect(view, &QWebEngineView::iconChanged, this, [this, view](const QIcon& icon) {
    if (int i = indexOf(view); i >= 0) {
      tabs_->setTabIcon(i, icon);
      sidebar_->refresh();
    }
  });
  connect(view, &QWebEngineView::urlChanged, this, [this, view](const QUrl&) {
    if (view != current()) return;
    // The page went elsewhere: an edit the user has left behind goes too.
    if (!address_->hasFocus()) address_->setModified(false);
    updateChrome();
  });
  connect(view, &QWebEngineView::loadStarted, this, [this, view] {
    blocker_->resetCount(view->url().host().toLower());
    if (view == current()) updateChrome();
  });
  connect(page, &WebPage::warningChanged, this, [this, view] {
    if (view == current()) {
      address_->clearFocus();
      updateChrome();
    }
  });
  connect(view, &QWebEngineView::loadFinished, this, [this, view](bool ok) {
    if (ok && !private_) Store::instance()->recordVisit(view->title(), view->url());
    if (view == current()) updateChrome();
  });
  connect(page, &QWebEnginePage::linkHovered, this, [this, view](const QString& link) {
    if (view != current()) return;
    hoverLink_->setText(link.isEmpty() ? link : urls::displayUrl(QUrl(link)));
    hoverLink_->adjustSize();
    hoverLink_->move(0, stack_->height() - hoverLink_->height());
    hoverLink_->setVisible(!link.isEmpty());
    hoverLink_->raise();
  });
  connect(page, &QWebEnginePage::windowCloseRequested, this, [this, view] {
    closeTab(indexOf(view));
  });
  connect(page, &QWebEnginePage::fullScreenRequested, this,
          [this, view](QWebEngineFullScreenRequest r) { fullScreen(view, r); });
  connect(page, &WebPage::newPageRequested, this,
          [this](WebPage* p, bool bg, bool window) {
            if (window) {
              auto* w = app_->openWindow({"about:blank"}, private_);
              if (!w) return;
              w->addTab(QUrl(), false, p);
              w->closeTab(w->indexOf(w->viewAt(0)));
            } else {
              addTab(QUrl(), bg, p);
            }
          });

  if (!url.isEmpty()) {
    view->load(url);
  } else if (plain) {
    // A plain new tab; pages opened by links load themselves.
    view->load(newTabUrl());
  }
  if (!background) {
    tabs_->setCurrentIndex(index);
    // Only the user's own new tab starts in the address bar: a page must not
    // be able to park the focus there.
    if (plain && (url.isEmpty() || isNewTab(url))) {
      address_->setFocus();
    } else if (!plain) {
      view->setFocus();
    }
  }
  return view;
}

void BrowserWindow::closeTab(int index) {
  QWebEngineView* view = viewAt(index);
  if (view == nullptr) return;
  if (view == fullScreenView_) leaveFullScreen();
  if (!isNewTab(view->url())) closed_.append(view->url());
  tabs_->removeTab(index);
  sidebar_->refresh();
  stack_->removeWidget(view);
  view->deleteLater();
  if (tabs_->count() == 0) close();
}

void BrowserWindow::currentChanged(int index) {
  if (index < 0) return;
  stack_->setCurrentIndex(index);
  // Another tab has no business being without its address bar.
  if (fullScreenView_ && current() != fullScreenView_) {
    fullScreenView_->triggerPageAction(QWebEnginePage::ExitFullScreen);
    leaveFullScreen();
  }
  hoverLink_->hide();
  if (current() != shown_) {
    shown_ = current();
    address_->setModified(false);
  }
  sidebar_->refresh();
  updateChrome();
}

void BrowserWindow::updateChrome() {
  QWebEngineView* v = current();
  if (v == nullptr) return;
  auto* page = qobject_cast<WebPage*>(v->page());
  const QUrl blocked = page ? page->blockedUrl() : QUrl();
  // Only what has really arrived: a tab opened by a page has a URL before it
  // has that page, and whoever opened it can write into the blank one.
  const QUrl committed = v->history()->count() > 0 ? v->url() : QUrl();
  QUrl url = blocked.isEmpty() ? committed : blocked;
  if (page && page->passingThrough(url)) url = QUrl();
  // Rewritten even with the focus in it, unless the user is typing there.
  if (!address_->isModified()) {
    address_->setText(isNewTab(url) ? QString() : urls::displayUrl(url));
    address_->setCursorPosition(0);
  }
  updateSecurity(url);
  back_->setEnabled(v->history()->canGoBack());
  forward_->setEnabled(v->history()->canGoForward());
  const bool loading = v->page()->isLoading();
  reload_->setIcon(glass::icon(loading ? "stop" : "reload", glassTheme_.text, 16));
  reload_->setToolTip(loading ? "Stop (Esc)" : "Reload (F5)");
  const bool web = url.scheme() == "http" || url.scheme() == "https";
  star_->setEnabled(web);
  star_->setIcon(glass::icon(Store::instance()->isBookmarked(url) ? "star-filled" : "star",
                             Store::instance()->isBookmarked(url) ? glassTheme_.accent : glassTheme_.text,
                             16));
  setWindowTitle((v->title().isEmpty() ? "New Tab" : v->title()) +
                 (private_ ? " (Private) — Forge Browser" : " — Forge Browser"));
  updateShield();
}

// "Secure" or "Not secure", and the real host with the part that says who
// owns it in bold.
void BrowserWindow::updateSecurity(const QUrl& url) {
  auto* page = qobject_cast<WebPage*>(current()->page());
  const bool web = url.scheme() == "http" || url.scheme() == "https";
  // In horizontal-tab mode the top-right pill badge already marks Private.
  QString text = (private_ && vertical_) ? "Private" : QString();
  if (web) {
    const bool secure = url.scheme() == "https" &&
                        !Policy::instance()->badCertificate(url.host()) &&
                        (!page || page->blockedUrl().isEmpty());
    const QString host = urls::displayHost(url.host());
    const QString domain = urls::displayHost(urls::registrableDomain(url.host()));
    const QString sub = host.endsWith(domain) ? host.chopped(domain.size()) : QString();
    text += QString("%1%2 · %3<b>%4</b>")
                .arg(text.isEmpty() ? "" : " · ", secure ? "Secure" : "Not secure",
                     sub.right(30).toHtmlEscaped(),
                     (host.endsWith(domain) ? domain : host).toHtmlEscaped());
  }
  security_->setText(text);
  security_->setVisible(!text.isEmpty());
}

void BrowserWindow::updateShield() {
  QWebEngineView* v = current();
  if (v == nullptr) return;
  const QString host = v->url().host().toLower();
  const bool web = !host.isEmpty();
  Policy* policy = Policy::instance();
  const bool ads = blocker_->enabled() && !(web && blocker_->allowedOn(host, private_));
  const bool all = ads && (!web || (policy->on(Shield::ThirdPartyCookies, host, private_) &&
                                    policy->on(Shield::Https, host, private_) &&
                                    policy->on(Shield::Fingerprint, host, private_)));
  const int count = web ? blocker_->blockedCount(host) : 0;
  const QColor sc = all ? glassTheme_.accent : (ads ? QColor("#febc2e") : QColor("#ff5f57"));
  shield_->setIcon(glass::icon(ads ? "shield" : "shield-off", sc, 16));
  shield_->setText(ads && count > 0 ? QString::number(count) : QString());
  shield_->setToolTip(QString("Shields%1: %2 requests blocked on this page")
                          .arg(all ? "" : " (partly off)")
                          .arg(count));
}

void BrowserWindow::setTabCloseButton(int index) {
  auto* close = new QToolButton;
  close->setIcon(glass::icon("close", glassTheme_.dim, 12));
  close->setIconSize(QSize(12, 12));
  close->setFixedSize(18, 18);
  close->setAutoRaise(true);
  close->setToolTip("Close tab (Ctrl+W)");
  close->setStyleSheet("QToolButton { background: transparent; border: none; border-radius: 9px; padding: 0; margin-right: 2px; }"
                       "QToolButton:hover { background: rgba(255,255,255,0.22); }");
  connect(close, &QToolButton::clicked, this, [this, close] {
    for (int i = 0; i < tabs_->count(); i++) {
      if (tabs_->tabButton(i, QTabBar::RightSide) == close) {
        closeTab(i);
        return;
      }
    }
  });
  tabs_->setTabButton(index, QTabBar::RightSide, close);
}

void BrowserWindow::applyGlass() {
  glassTheme_ = glass::loadTheme();
  glassCache_ = {};
  setStyleSheet(glass::chromeStyle(glassTheme_, private_));
  const QColor fg = glassTheme_.text;
  back_->setIcon(glass::icon("back", fg, 16));
  forward_->setIcon(glass::icon("forward", fg, 16));
  reload_->setIcon(glass::icon("reload", fg, 16));
  newTabBtn_->setIcon(glass::icon("plus", fg, 15));
  downloads_->setIcon(glass::icon("download", fg, 16));
  menu_->setIcon(glass::icon("menu", fg, 16));
  findPrevBtn_->setIcon(glass::icon("up", fg, 14));
  findNextBtn_->setIcon(glass::icon("down", fg, 14));
  findCloseBtn_->setIcon(glass::icon("close", fg, 14));
  for (int i = 0; i < tabs_->count(); i++) setTabCloseButton(i);
  if (content_) {
    QPalette pal = QGuiApplication::palette();
    pal.setColor(QPalette::Window, glassTheme_.base);
    pal.setColor(QPalette::WindowText, glassTheme_.text);
    content_->setPalette(pal);
  }
  for (int i = 0; i < stack_->count(); i++) {
    if (auto* v = viewAt(i)) v->page()->setBackgroundColor(glassTheme_.base);
  }
  updateChrome();
  applyViewportMask();
  update();
}

void BrowserWindow::applyViewportMask() {
  if (!content_) return;
  if (isMaximized() || isFullScreen()) {
    content_->clearMask();
    return;
  }
  const QRectF r(content_->rect());
  constexpr double rad = 15.0;
  constexpr int segs = 24;
  QPolygon poly;
  poly << QPoint(int(r.left()), int(r.top()))
       << QPoint(int(r.right()) + 1, int(r.top()));
  // Bottom-right arc (0 -> -90 deg).
  const double brx = r.right() + 1 - rad, bry = r.bottom() + 1 - rad;
  for (int i = 0; i <= segs; i++) {
    const double a = (i * M_PI_2) / segs;
    poly << QPoint(qRound(brx + rad * std::cos(a)), qRound(bry + rad * std::sin(a)));
  }
  // Bottom-left arc (90 -> 180 deg).
  const double blx = r.left() + rad, bly = r.bottom() + 1 - rad;
  for (int i = 0; i <= segs; i++) {
    const double a = M_PI_2 + (i * M_PI_2) / segs;
    poly << QPoint(qRound(blx + rad * std::cos(a)), qRound(bly + rad * std::sin(a)));
  }
  content_->setMask(QRegion(poly, Qt::WindingFill));
}

void BrowserWindow::paintEvent(QPaintEvent*) {
  QPainter p(this);
  p.setRenderHint(QPainter::Antialiasing, true);
  p.setCompositionMode(QPainter::CompositionMode_Source);
  p.fillRect(rect(), Qt::transparent);
  p.setCompositionMode(QPainter::CompositionMode_SourceOver);
  if (isFullScreen()) return;
  const int dpr = std::max(1, int(std::ceil(devicePixelRatioF())));
  const double rad = isMaximized() ? 0.0 : 18.0;
  if (glassCache_.isNull() || glassCacheSize_ != size() || glassCacheDpr_ != dpr) {
    glassCache_ = glass::renderSlab(width(), height(), dpr, rad, 24.0, glassTheme_, false);
    glassCacheSize_ = size();
    glassCacheDpr_ = dpr;
  }
  if (!glassCache_.isNull()) p.drawImage(QPoint(0, 0), glassCache_);

  // Keep the web viewport backing store strictly opaque inside its rounded
  // corners so Qt WebEngine pages never inherit the translucent chrome alpha.
  if (content_ && content_->isVisible()) {
    const QRect cr(content_->mapTo(this, QPoint(0, 0)), content_->size());
    QPainterPath path;
    if (isMaximized()) {
      path.addRect(cr);
    } else {
      constexpr double innerRad = 15.0;
      const QRectF rf(cr);
      path.moveTo(rf.left(), rf.top());
      path.lineTo(rf.right(), rf.top());
      path.lineTo(rf.right(), rf.bottom() - innerRad);
      path.arcTo(QRectF(rf.right() - 2 * innerRad, rf.bottom() - 2 * innerRad,
                        2 * innerRad, 2 * innerRad),
                 0, -90);
      path.lineTo(rf.left() + innerRad, rf.bottom());
      path.arcTo(QRectF(rf.left(), rf.bottom() - 2 * innerRad,
                        2 * innerRad, 2 * innerRad),
                 270, -90);
      path.closeSubpath();
    }
    p.setCompositionMode(QPainter::CompositionMode_Source);
    p.fillPath(path, glassTheme_.base);
    p.setCompositionMode(QPainter::CompositionMode_SourceOver);
    // Subtle hairline separating liquid-glass chrome from the page surface.
    p.setPen(QPen(QColor(255, 255, 255, glassTheme_.dark ? 32 : 70), 1.0));
    p.drawLine(QPointF(cr.left(), cr.top() - 0.5),
               QPointF(cr.right(), cr.top() - 0.5));
  }
}

void BrowserWindow::resizeEvent(QResizeEvent* event) {
  QMainWindow::resizeEvent(event);
  applyViewportMask();
  update();
}

void BrowserWindow::changeEvent(QEvent* event) {
  QMainWindow::changeEvent(event);
  if (event->type() == QEvent::ActivationChange && lights_) lights_->update();
  if (event->type() == QEvent::WindowStateChange) {
    glassCache_ = {};
    if (auto* l = centralWidget() ? centralWidget()->layout() : nullptr) {
      const bool flat = isMaximized() || isFullScreen();
      l->setContentsMargins(flat ? 0 : 3, 0, flat ? 0 : 3, flat ? 0 : 3);
    }
    applyViewportMask();
    update();
  }
}

void BrowserWindow::mousePressEvent(QMouseEvent* event) {
  if (event->button() == Qt::LeftButton && windowHandle() && !isMaximized() && !isFullScreen()) {
    const Qt::Edges edges = glass::resizeEdges(event->position().toPoint(), size());
    if (edges != Qt::Edges()) {
      windowHandle()->startSystemResize(edges);
      return;
    }
  }
  QMainWindow::mousePressEvent(event);
}

void BrowserWindow::mouseMoveEvent(QMouseEvent* event) {
  if (!isMaximized() && !isFullScreen()) {
    const Qt::Edges e = glass::resizeEdges(event->position().toPoint(), size());
    if ((e == (Qt::LeftEdge | Qt::TopEdge)) || (e == (Qt::RightEdge | Qt::BottomEdge)))
      setCursor(Qt::SizeFDiagCursor);
    else if ((e == (Qt::RightEdge | Qt::TopEdge)) || (e == (Qt::LeftEdge | Qt::BottomEdge)))
      setCursor(Qt::SizeBDiagCursor);
    else if (e & (Qt::LeftEdge | Qt::RightEdge))
      setCursor(Qt::SizeHorCursor);
    else if (e & (Qt::TopEdge | Qt::BottomEdge))
      setCursor(Qt::SizeVerCursor);
    else
      unsetCursor();
  }
  QMainWindow::mouseMoveEvent(event);
}

void BrowserWindow::mouseDoubleClickEvent(QMouseEvent* event) {
  if (event->button() == Qt::LeftButton && tabStrip_->geometry().contains(event->position().toPoint())) {
    if (isMaximized()) showNormal();
    else showMaximized();
    return;
  }
  QMainWindow::mouseDoubleClickEvent(event);
}

void BrowserWindow::themeChanged() {
  applyGlass();
  for (int i = 0; i < stack_->count(); i++) {
    if (isNewTab(viewAt(i)->url())) viewAt(i)->reload();
  }
}

void BrowserWindow::navigate() {
  const QUrl url = fromUserInput(address_->text());
  address_->setModified(false);
  current()->load(url);
  current()->setFocus();
}

// Walking away from an edit puts the page's address back.
bool BrowserWindow::eventFilter(QObject* watched, QEvent* event) {
  if (watched == content_ &&
      (event->type() == QEvent::Resize || event->type() == QEvent::Show)) {
    applyViewportMask();
    update();
  }
  if (watched == tabStrip_ || watched == toolBar_) {
    auto* bar = static_cast<QWidget*>(watched);
    if (event->type() == QEvent::MouseButtonPress) {
      auto* me = static_cast<QMouseEvent*>(event);
      if (me->button() == Qt::LeftButton && windowHandle() &&
          bar->childAt(me->position().toPoint()) == nullptr) {
        windowHandle()->startSystemMove();
        return true;
      }
    } else if (event->type() == QEvent::MouseButtonDblClick) {
      auto* me = static_cast<QMouseEvent*>(event);
      if (me->button() == Qt::LeftButton &&
          bar->childAt(me->position().toPoint()) == nullptr) {
        if (isMaximized()) showNormal();
        else showMaximized();
        return true;
      }
    }
  }
  if (watched == address_ && event->type() == QEvent::FocusOut) {
    const auto reason = static_cast<QFocusEvent*>(event)->reason();
    // Not for the suggestions, a context menu or another window.
    if (reason != Qt::PopupFocusReason && reason != Qt::ActiveWindowFocusReason) {
      address_->setModified(false);
      QTimer::singleShot(0, this, &BrowserWindow::updateChrome);
    }
  }
  return QMainWindow::eventFilter(watched, event);
}

void BrowserWindow::suggest(const QString& text) {
  QStringList items;
  for (const auto& e : Store::instance()->suggest(text)) {
    const QString url = urls::displayUrl(e.url);
    items << (e.title.isEmpty() ? url : urls::visible(e.title.left(60)) + "  —  " + url);
  }
  suggestions_->setStringList(items);
}

void BrowserWindow::toggleBookmark() {
  QWebEngineView* v = current();
  Store::instance()->toggleBookmark(v->title(), v->url());
  updateChrome();
}

void BrowserWindow::showFind() {
  findBar_->show();
  findText_->setFocus();
  findText_->selectAll();
}

void BrowserWindow::find(bool backwards) {
  QWebEnginePage::FindFlags flags;
  if (backwards) flags |= QWebEnginePage::FindBackward;
  current()->findText(findText_->text(), flags);
}

void BrowserWindow::zoom(int step) {
  QWebEngineView* v = current();
  if (step == 0) {
    v->setZoomFactor(1.0);
    return;
  }
  const double z = v->zoomFactor();
  if (step > 0) {
    for (double level : kZoomLevels) {
      if (level > z + 0.01) {
        v->setZoomFactor(level);
        return;
      }
    }
  } else {
    for (auto it = kZoomLevels.rbegin(); it != kZoomLevels.rend(); ++it) {
      if (*it < z - 0.01) {
        v->setZoomFactor(*it);
        return;
      }
    }
  }
}

void BrowserWindow::openDevTools() {
  auto* tools = new QWebEngineView;
  tools->setAttribute(Qt::WA_DeleteOnClose);
  tools->setWindowTitle("Developer Tools — " + current()->title());
  tools->resize(1000, 700);
  current()->page()->setDevToolsPage(tools->page());
  tools->show();
}

void BrowserWindow::fullScreen(QWebEngineView* view,
                               QWebEngineFullScreenRequest request) {
  // A tab out of sight must not take over the screen.
  if (request.toggleOn() && view != current()) {
    request.reject();
    return;
  }
  request.accept();
  if (!request.toggleOn()) {
    leaveFullScreen();
    return;
  }
  delete fullScreenNotice_;
  fullScreenNotice_ = nullptr;
  if (!fullScreenView_) {
    wasMaximized_ = isMaximized();
    wasFullScreen_ = isFullScreen();
    wasFinding_ = !findBar_->isHidden();
  }
  fullScreenView_ = view;
  chrome_->hide();
  findBar_->hide();
  sidebar_->setActive(false);
  showFullScreen();
    // With the toolbar gone a page can draw its own: say who is drawing.
    auto* notice = new QLabel(
        QString("%1 is full screen. Press Esc to leave.")
            .arg(urls::displayHost(request.origin().host())),
        this);
    notice->setObjectName("fullScreenNotice");
    notice->setTextFormat(Qt::PlainText);
    notice->setAutoFillBackground(true);
    notice->setContentsMargins(14, 8, 14, 8);
    notice->adjustSize();
    notice->move((width() - notice->width()) / 2, 24);
    notice->show();
    notice->raise();
    fullScreenNotice_ = notice;
  QTimer::singleShot(5000, notice, &QWidget::hide);
}

void BrowserWindow::leaveFullScreen() {
  if (!fullScreenView_) return;
  fullScreenView_ = nullptr;
  delete fullScreenNotice_;
  fullScreenNotice_ = nullptr;
  chrome_->show();
  findBar_->setVisible(wasFinding_);
  sidebar_->setActive(vertical_);
  if (wasFullScreen_) {
    showFullScreen();
  } else if (wasMaximized_) {
    showMaximized();
  } else {
    showNormal();
  }
}

void BrowserWindow::buildMenu() {
  auto* m = new QMenu(this);
  m->addAction(QIcon::fromTheme("tab-new"), "New tab", QKeySequence::AddTab,
               this, [this] { addTab(); });
  m->addAction(QIcon::fromTheme("window-new"), "New window", QKeySequence::New,
               this, [this] { app_->openWindow({}); });
  m->addAction(QIcon::fromTheme("view-private"), "New private window",
               QKeySequence("Ctrl+Shift+N"), this,
               [this] { app_->openWindow({}, true); });
  m->addAction(QIcon::fromTheme("edit-undo"), "Reopen closed tab",
               QKeySequence("Ctrl+Shift+T"), this, [this] {
                 if (!closed_.isEmpty()) addTab(closed_.takeLast());
               });
  verticalAction_ = m->addAction(QIcon::fromTheme("view-split-left-right"),
                                 "Vertical tabs", QKeySequence("Ctrl+Shift+,"),
                                 this, [this](bool on) { setVerticalTabs(on); });
  verticalAction_->setCheckable(true);
  m->addAction(QIcon::fromTheme("view-hidden"), "Auto-hide tab sidebar",
               QKeySequence("Ctrl+\\"), this, [this] {
                 if (!vertical_) {
                   setVerticalTabs(true);
                   if (sidebar_->mode() == TabSidebar::AutoHide) return;
                 }
                 sidebar_->toggleAutoHide();
               });
  m->addSeparator();

  auto* bookmarks = m->addMenu(QIcon::fromTheme("bookmarks"), "Bookmarks");
  connect(bookmarks, &QMenu::aboutToShow, this, [this, bookmarks] {
    bookmarks->clear();
    const auto& list = Store::instance()->bookmarks();
    if (list.isEmpty()) bookmarks->addAction("No bookmarks yet")->setEnabled(false);
    for (const auto& e : list) {
      const QUrl url = e.url;
      bookmarks->addAction(urls::visible(e.title.left(60)), this, [this, url] { current()->load(url); });
    }
  });
  m->addAction(QIcon::fromTheme("folder-download"), "Downloads folder", this, [] {
    QDesktopServices::openUrl(QUrl::fromLocalFile(
        QStandardPaths::writableLocation(QStandardPaths::DownloadLocation)));
  });
  m->addAction(QIcon::fromTheme("preferences-security"), "Privacy && security…",
               this, [this] {
                 auto* page = new PrivacyPage(app_, this);
                 page->setAttribute(Qt::WA_DeleteOnClose);
                 page->open();
               });
  m->addAction(QIcon::fromTheme("edit-clear-history"), "Clear history and cookies",
               this, [this] {
                 if (QMessageBox::question(this, "Clear history",
                                           "Clear browsing history, cookies and cache?") !=
                     QMessageBox::Yes) {
                   return;
                 }
                 app_->clearData();
                 for (int i = 0; i < stack_->count(); i++) viewAt(i)->history()->clear();
               });
  m->addSeparator();
  m->addAction(QIcon::fromTheme("edit-find"), "Find in page", QKeySequence::Find,
               this, &BrowserWindow::showFind);
  m->addAction(QIcon::fromTheme("zoom-in"), "Zoom in", this, [this] { zoom(1); })
      ->setShortcuts({QKeySequence("Ctrl++"), QKeySequence("Ctrl+=")});
  m->addAction(QIcon::fromTheme("zoom-out"), "Zoom out", QKeySequence::ZoomOut,
               this, [this] { zoom(-1); });
  m->addAction(QIcon::fromTheme("zoom-original"), "Actual size",
               QKeySequence("Ctrl+0"), this, [this] { zoom(0); });
  m->addAction(QIcon::fromTheme("document-save-as"), "Save page as PDF…",
               QKeySequence::Print, this, [this] {
                 const QString path = QFileDialog::getSaveFileName(
                     this, "Save as PDF",
                     QStandardPaths::writableLocation(QStandardPaths::DownloadLocation) +
                         "/" + current()->title() + ".pdf",
                     "PDF (*.pdf)");
                 if (!path.isEmpty()) current()->printToPdf(path);
               });
  m->addAction(QIcon::fromTheme("code-context"), "Developer tools",
               QKeySequence("F12"), this, &BrowserWindow::openDevTools);
  m->addSeparator();
  m->addAction(QIcon::fromTheme("org.forgeos.browser"), "Make default browser",
               this, [this] {
                 const bool ok = QProcess::execute(
                                     "xdg-settings",
                                     {"set", "default-web-browser",
                                      "org.forgeos.browser.desktop"}) == 0;
                 QMessageBox::information(
                     this, "Default browser",
                     ok ? "Forge Browser is now your default browser."
                        : "Couldn't set the default browser (xdg-settings failed).");
               });
  m->addAction(QIcon::fromTheme("help-about"), "About Forge Browser", this, [this] {
    QMessageBox::about(
        this, "Forge Browser",
        QString("<b>Forge Browser</b><br>Forge OS's web browser, on Qt WebEngine %1 "
                "(Chromium %2).<br>Chromium security patches up to: <b>%3</b><br>"
                "Page process: %4<br><br>Built-in ad and tracker blocking with "
                "EasyList, EasyPrivacy and Peter Lowe's list: %5 rules.")
            .arg(qWebEngineVersion(), qWebEngineChromiumVersion(),
                 qWebEngineChromiumSecurityPatchVersion(),
                 launch::sandboxStatus(current()->page()->renderProcessPid()))
            .arg(blocker_->ruleCount()));
  });
  menu_->setMenu(m);
  // A QMenu is a window of its own: its shortcuts only fire while it's open
  // unless the window has the actions too.
  addActions(m->actions());
}

void BrowserWindow::buildShieldMenu() {
  auto* m = new QMenu(this);
  m->setObjectName("shieldsMenu");
  connect(m, &QMenu::aboutToShow, this, [this, m] {
    m->clear();
    const QString host = current()->url().host().toLower();
    Policy* policy = Policy::instance();
    auto reload = [this] {
      if (auto* p = qobject_cast<WebPage*>(current()->page())) {
        p->refreshSiteCss(current()->url());
      }
      updateShield();
      current()->reload();
    };
    if (!host.isEmpty()) {
      m->addSection(urls::displayHost(urls::registrableDomain(host)));
      auto toggle = [this, m](const QString& name, bool on, bool usable, auto fn) {
        auto* a = m->addAction(name);
        a->setCheckable(true);
        a->setChecked(on);
        a->setEnabled(usable);
        connect(a, &QAction::toggled, this, fn);
      };
      toggle("Block ads and trackers", !blocker_->allowedOn(host, private_),
             blocker_->enabled(), [this, host, reload](bool block) {
               if (private_) {
                 blocker_->setPrivateAllowedOn(host, !block);
               } else {
                 blocker_->setAllowedOn(host, !block);
               }
               reload();
             });
      const std::tuple<const char*, Shield, Policy::Setting> shields[] = {
          {"Block third-party cookies", Shield::ThirdPartyCookies,
           Policy::BlockThirdPartyCookies},
          {"Upgrade to HTTPS", Shield::Https, Policy::HttpsOnly},
          {"Fingerprint protection", Shield::Fingerprint, Policy::Fingerprint},
      };
      for (const auto& [name, shield, setting] : shields) {
        toggle(name, policy->on(shield, host, private_), policy->get(setting),
               [this, host, shield = shield, reload](bool on) {
                 if (private_) {
                   Policy::instance()->setPrivateSite(shield, host, on);
                 } else {
                   Policy::instance()->setSite(shield, host, on, true);
                 }
                 reload();
               });
      }
      m->addAction(QString("%1 requests blocked on this page")
                       .arg(blocker_->blockedCount(host)))
          ->setEnabled(false);
      m->addSeparator();
    }
    auto* all = m->addAction("Ad blocker on");
    all->setCheckable(true);
    all->setChecked(blocker_->enabled());
    connect(all, &QAction::toggled, this, [this, reload](bool on) {
      blocker_->setEnabled(on);
      reload();
    });
    const QString when = blocker_->lastUpdated();
    m->addAction(QString("Update filter lists%1")
                     .arg(when.isEmpty() ? QString() : " (last: " + when + ")"),
                 blocker_, &adblock::Blocker::updateLists);
    m->addAction("Privacy && security settings…", this, [this] {
      auto* page = new PrivacyPage(app_, this);
      page->setAttribute(Qt::WA_DeleteOnClose);
      page->open();
    });
  });
  shield_->setMenu(m);
}

void BrowserWindow::addShortcuts() {
  auto key = [this](const QKeySequence& seq, auto fn) {
    auto* s = new QShortcut(seq, this);
    connect(s, &QShortcut::activated, this, fn);
  };
  key(QKeySequence("Ctrl+L"), [this] {
    address_->setFocus();
    address_->selectAll();
  });
  key(QKeySequence("Alt+D"), [this] {
    address_->setFocus();
    address_->selectAll();
  });
  key(QKeySequence("Ctrl+W"), [this] { closeTab(tabs_->currentIndex()); });
  key(QKeySequence("Ctrl+Tab"), [this] {
    tabs_->setCurrentIndex((tabs_->currentIndex() + 1) % tabs_->count());
  });
  key(QKeySequence("Ctrl+Shift+Tab"), [this] {
    tabs_->setCurrentIndex((tabs_->currentIndex() + tabs_->count() - 1) %
                           tabs_->count());
  });
  for (int i = 1; i <= 9; i++) {
    key(QKeySequence(QString("Ctrl+%1").arg(i)), [this, i] {
      tabs_->setCurrentIndex(i == 9 ? tabs_->count() - 1 : i - 1);
    });
  }
  key(QKeySequence("F5"), [this] { current()->reload(); });
  key(QKeySequence("Ctrl+R"), [this] { current()->reload(); });
  key(QKeySequence("Ctrl+Shift+R"), [this] {
    current()->triggerPageAction(QWebEnginePage::ReloadAndBypassCache);
  });
  key(QKeySequence("Alt+Left"), [this] { current()->back(); });
  key(QKeySequence("Alt+Right"), [this] { current()->forward(); });
  key(QKeySequence("Ctrl+D"), [this] { toggleBookmark(); });
  key(QKeySequence("F11"), [this] {
    if (fullScreenView_) {
      fullScreenView_->triggerPageAction(QWebEnginePage::ExitFullScreen);
    } else if (isFullScreen()) {
      chrome_->show();
      wasMaximized_ ? showMaximized() : showNormal();
    } else {
      wasMaximized_ = isMaximized();
      showFullScreen();
    }
  });
  key(QKeySequence("Esc"), [this] {
    if (findBar_->isVisible()) {
      findBar_->hide();
      current()->findText(QString());
    } else if (current()->page()->isLoading()) {
      current()->stop();
    } else if (isFullScreen()) {
      current()->triggerPageAction(QWebEnginePage::ExitFullScreen);
    }
  });
}

void BrowserWindow::closeEvent(QCloseEvent* event) {
  // The last window closed: remember its tabs for next time (never a
  // private one's).
  if (private_) {
    event->accept();
    return;
  }
  int windows = 0;
  for (QWidget* w : QApplication::topLevelWidgets()) {
    auto* b = qobject_cast<BrowserWindow*>(w);
    if (b && !b->isPrivate() && b->isVisible()) windows++;
  }
  if (windows <= 1) {
    QStringList urls;
    for (const QUrl& u : tabUrls()) {
      if (!isNewTab(u) && !u.isEmpty()) urls << u.toString();
    }
    QSettings().setValue("session/tabs", urls);
  }
  event->accept();
}

void BrowserWindow::showNotice(const QString& text) {
  noticeText_->setText(text);
  notice_->setVisible(!text.isEmpty());
}

void BrowserWindow::trackDownload(QWebEngineDownloadRequest* download) {
  downloadList_.append(download);
  downloads_->show();
  connect(download, &QObject::destroyed, this,
          [this, download] { downloadList_.removeAll(download); });

  // The menu is rebuilt each time it opens, so progress is current.
  QMenu* m = downloads_->menu();
  disconnect(m, &QMenu::aboutToShow, nullptr, nullptr);
  connect(m, &QMenu::aboutToShow, this, [this, m] {
    m->clear();
    for (QWebEngineDownloadRequest* d : downloadList_) {
      const QString name = d->downloadFileName();
      const QString shown = urls::visible(name);
      QString state;
      switch (d->state()) {
        case QWebEngineDownloadRequest::DownloadInProgress:
          state = d->totalBytes() > 0
                      ? QString("%1%").arg(100 * d->receivedBytes() / d->totalBytes())
                      : QLocale().formattedDataSize(d->receivedBytes());
          break;
        case QWebEngineDownloadRequest::DownloadCompleted: state = "done"; break;
        case QWebEngineDownloadRequest::DownloadCancelled: state = "cancelled"; break;
        case QWebEngineDownloadRequest::DownloadInterrupted: state = "failed"; break;
        default: state = "waiting"; break;
      }
      const QString path = d->downloadDirectory() + "/" + name;
      auto* a = m->addAction(QIcon::fromTheme("document-save"),
                             QString("%1 — %2").arg(shown, state));
      if (d->state() == QWebEngineDownloadRequest::DownloadCompleted) {
        // Never launch something that could run: show its folder instead.
        const QString open = downloads::risky(name) ? d->downloadDirectory() : path;
        connect(a, &QAction::triggered, this, [open] {
          QDesktopServices::openUrl(QUrl::fromLocalFile(open));
        });
      } else if (d->state() == QWebEngineDownloadRequest::DownloadInProgress) {
        connect(a, &QAction::triggered, d, &QWebEngineDownloadRequest::cancel);
        a->setToolTip("Click to cancel");
      }
    }
    m->addSeparator();
    m->addAction(QIcon::fromTheme("folder-download"), "Open Downloads folder", [] {
      QDesktopServices::openUrl(QUrl::fromLocalFile(
          QStandardPaths::writableLocation(QStandardPaths::DownloadLocation)));
    });
  });

  // Highlight the button while anything is still downloading.
  auto refresh = [this] {
    int active = 0;
    for (auto* d : downloadList_) {
      if (d->state() == QWebEngineDownloadRequest::DownloadInProgress) active++;
    }
    downloads_->setToolButtonStyle(active ? Qt::ToolButtonTextBesideIcon
                                          : Qt::ToolButtonIconOnly);
    downloads_->setText(active ? QString::number(active) : QString());
  };
  connect(download, &QWebEngineDownloadRequest::stateChanged, this, refresh);
  refresh();
}

void BrowserWindow::setVerticalTabs(bool vertical) {
  vertical_ = vertical;
  tabStrip_->setVisible(!vertical);
  // Keep Mac traffic lights visible in the toolbar when the tab strip hides.
  if (vertical) {
    tabRow_->removeWidget(lights_);
    toolRow_->insertWidget(0, lights_, 0, Qt::AlignVCenter);
    toolRow_->setContentsMargins(12, 8, 12, 8);
  } else {
    toolRow_->removeWidget(lights_);
    tabRow_->insertWidget(0, lights_, 0, Qt::AlignVCenter);
    toolRow_->setContentsMargins(10, 4, 10, 8);
  }
  lights_->show();
  sidebar_->setActive(vertical && !(isFullScreen() && chrome_->isHidden()));
  sidebar_->refresh();
  verticalAction_->setChecked(vertical);
  QSettings().setValue("tabs/vertical", vertical);
  updateChrome();
}
