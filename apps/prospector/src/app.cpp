#include "app.h"

#include <QApplication>
#include <QDir>
#include <QEvent>
#include <QEventLoop>
#include <QFile>
#include <QLocalServer>
#include <QLocalSocket>
#include <QSettings>
#include <QStandardPaths>
#include <QTimer>
#include <QWebEngineCookieStore>
#include <QWebEngineProfile>
#include <QWebEngineView>

#include <utility>

#include "adblock.h"
#include "bookmarks.h"
#include "browserwindow.h"
#include "cookievault.h"
#include "glass.h"
#include "launch.h"
#include "policy.h"
#include "profile.h"
#include "safety.h"
#include "webpage.h"

QString App::storageDir() {
  return QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) +
         "/QtWebEngine/default";
}

QString App::cacheDir() {
  return QStandardPaths::writableLocation(QStandardPaths::CacheLocation) +
         "/QtWebEngine/default";
}

void App::wipeStorage() {
  QDir(storageDir()).removeRecursively();
  QDir(cacheDir()).removeRecursively();
  CookieVault::wipe();
  Store::instance()->clearHistory();
  QSettings().remove("session/tabs");
}

App::App(QObject* parent, launch::ProfileLock* lock) : QObject(parent) {
  if (!lock) lock = &own_lock_;
  const bool mine = lock->tryLock();
  // Also here: the last exit may have been a crash or a power cut.
  if (mine && Policy::instance()->get(Policy::ClearOnExit)) wipeStorage();
  Policy::instance()->applyDns();
  blocker_ = new adblock::Blocker(this);
  safety_ = new SafetyList(this);
  // Before the profile: it reads the engine's old cookie database.
  vault_ = new CookieVault(mine, this);
  connect(vault_, &CookieVault::problemChanged, this, [this] {
    if (vault_->problem().isEmpty()) {
      if (noticeWindow_) noticeWindow_->showNotice({});
      noticed_.clear();
      return;
    }
    showCookieNotice(noticeWindow_ && noticeWindow_->isVisible() ? noticeWindow_.data()
                                                                : activeWindow(false));
  });
  profile_ = new QWebEngineProfile("default", this);
  configureProfile(profile_, this);
  qApp->installEventFilter(this);
  glass::applyAppStyle(glass::loadTheme());  // before the first widget
  theme_ = new glass::Watcher(this);
  connect(theme_, &glass::Watcher::changed, this, [this] {
    for (BrowserWindow* w : windows()) w->themeChanged();
  });
}

App::~App() {
  qApp->removeEventFilter(this);
  delete server_;  // no new windows from here on
  // Pages before their profiles.
  qDeleteAll(windows());
  // Cookie changes still on their way from the engine.
  QEventLoop loop;
  QTimer::singleShot(200, &loop, &QEventLoop::quit);
  loop.exec();
  const bool holder = vault_->writable();
  delete vault_;  // writes what's left
  delete private_;
  delete profile_;
  if (holder && Policy::instance()->get(Policy::ClearOnExit)) wipeStorage();
}

QWebEngineProfile* App::privateProfile() {
  if (private_ == nullptr) {
    private_ = new QWebEngineProfile(this);
    configureProfile(private_, this);
  }
  return private_;
}

QList<BrowserWindow*> App::windows() const {
  QList<BrowserWindow*> out;
  for (QWidget* w : QApplication::topLevelWidgets()) {
    if (auto* b = qobject_cast<BrowserWindow*>(w)) out << b;
  }
  return out;
}

BrowserWindow* App::activeWindow(bool isPrivate) const {
  if (auto* w = qobject_cast<BrowserWindow*>(QApplication::activeWindow());
      w && w->isPrivate() == isPrivate) {
    return w;
  }
  for (BrowserWindow* w : windows()) {
    if (w->isVisible() && w->isPrivate() == isPrivate) return w;
  }
  return nullptr;
}

void App::restoreCookies() {
  if (restoring_) return;
  restoring_ = true;
  vault_->restore(profile_);
  restoring_ = false;
}

// Each problem once, in one window.
void App::showCookieNotice(BrowserWindow* w) {
  const QString problem = vault_->problem();
  if (!w || w->isPrivate() || problem.isEmpty() || problem == noticed_) return;
  noticed_ = problem;
  noticeWindow_ = w;
  w->showNotice(problem);
}

BrowserWindow* App::openWindow(const QStringList& pages, bool isPrivate) {
  // Before the first page asks for anything.
  if (!isPrivate) {
    if (restoring_) {
      queued_ << pages;
      return nullptr;
    }
    restoreCookies();
    for (const QStringList& later : std::exchange(queued_, {})) {
      QTimer::singleShot(0, this, [this, later] { openWindow(later); });
    }
  }
  auto* w = new BrowserWindow(this, isPrivate);
  if (isPrivate) {
    connect(w, &QObject::destroyed, this, [this] {
      QTimer::singleShot(0, this, [this] {
        for (BrowserWindow* other : windows()) {
          if (other->isPrivate()) return;
        }
        if (private_) private_->deleteLater();
        private_ = nullptr;
        Policy::instance()->forgetPrivate();
        blocker_->forgetPrivate();
      });
    });
  }
  if (pages.isEmpty()) {
    w->addTab();
  } else {
    w->addTab(QUrl(pages.first()));
    for (const QString& u : pages.mid(1)) w->addTab(QUrl(u), true);
  }
  w->show();
  showCookieNotice(w);
  return w;
}

void App::serve() {
  const QString path = launch::socketPath();
  QLocalServer::removeServer(path);
  server_ = new QLocalServer(this);
  server_->setSocketOptions(QLocalServer::UserAccessOption);
  server_->listen(path);
  connect(server_, &QLocalServer::newConnection, this, [this] {
    QLocalSocket* socket = server_->nextPendingConnection();
    if (!launch::ownPeer(socket->socketDescriptor())) {
      socket->deleteLater();
      return;
    }
    connect(socket, &QLocalSocket::disconnected, socket, &QObject::deleteLater);
    connect(socket, &QLocalSocket::readyRead, this, [this, socket] {
      handle(socket->readAll());
    });
  });
}

void App::handle(QByteArray message) {
  // Another launch while cookies are being put back: answered after.
  if (restoring_) {
    QTimer::singleShot(100, this, [this, message] { handle(message); });
    return;
  }
  const bool isPrivate = launch::wantsPrivate(message);
  if (isPrivate) message.remove(0, 7);
  const QStringList got = launch::acceptedUrls(message);
  // Something was asked for, all of it refused: do nothing.
  if (got.isEmpty() && !message.trimmed().isEmpty()) return;
  BrowserWindow* w = activeWindow(isPrivate);
  if (w == nullptr || got.isEmpty()) {
    w = openWindow(got, isPrivate);
  } else {
    for (const QString& u : got) w->addTab(QUrl(u));
  }
  w->raise();
  w->activateWindow();
}

void App::clearData() {
  Store::instance()->clearHistory();
  profile_->clearHttpCache();
  profile_->cookieStore()->deleteAllCookies();
  vault_->clear();
  profile_->clearAllVisitedLinks();
  QSettings().remove("session/tabs");
}

bool App::eventFilter(QObject* watched, QEvent* event) {
  if ((event->type() == QEvent::MouseButtonPress || event->type() == QEvent::KeyPress) &&
      watched->isWidgetType()) {
    for (auto* w = static_cast<QWidget*>(watched); w; w = w->parentWidget()) {
      if (auto* view = qobject_cast<QWebEngineView*>(w)) {
        if (auto* page = qobject_cast<WebPage*>(view->page())) page->noteInput();
        break;
      }
    }
  }
  return false;
}
