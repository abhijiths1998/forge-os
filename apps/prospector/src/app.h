// The running browser: its profiles, lists and windows.
#pragma once

#include <QList>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QStringList>

#include "launch.h"

class BrowserWindow;
class CookieVault;
namespace glass {
class Watcher;
}
class QLocalServer;
class QWebEngineProfile;
class SafetyList;

namespace adblock {
class Blocker;
}

class App : public QObject {
  Q_OBJECT
 public:
  // `lock`: the profile lock if the caller already holds it.
  explicit App(QObject* parent = nullptr, launch::ProfileLock* lock = nullptr);
  CookieVault* vault() const { return vault_; }
  ~App() override;

  adblock::Blocker* blocker() const { return blocker_; }
  SafetyList* safety() const { return safety_; }
  QWebEngineProfile* profile() const { return profile_; }
  // Off the record, made on demand, gone with the last private window.
  QWebEngineProfile* privateProfile();
  bool hasPrivateProfile() const { return private_ != nullptr; }

  // Null if it has to wait for saved cookies: it opens once they are back.
  BrowserWindow* openWindow(const QStringList& pages, bool isPrivate = false);
  BrowserWindow* activeWindow(bool isPrivate) const;
  QList<BrowserWindow*> windows() const;

  // Listen for later invocations.
  void serve();
  // History, cookies, cache and open-tab list, now.
  void clearData();

  static QString storageDir();
  static QString cacheDir();
  // Removes the saved profile's files; only while no profile is using them.
  static void wipeStorage();
  // Saved cookies are on their way back into the engine: make no pages yet.
  bool restoringCookies() const { return restoring_; }

 protected:
  bool eventFilter(QObject* watched, QEvent* event) override;

 private:
  QWebEngineProfile* profile_;
  QWebEngineProfile* private_ = nullptr;
  adblock::Blocker* blocker_;
  SafetyList* safety_;
  QLocalServer* server_ = nullptr;
  CookieVault* vault_;
  glass::Watcher* theme_;  // theme.json and the wallpaper, followed live
  bool restoring_ = false;
  QString noticed_;  // the problem last shown
  QList<QStringList> queued_;  // windows asked for during the restore
  launch::ProfileLock own_lock_;
  QPointer<BrowserWindow> noticeWindow_;

  void restoreCookies();
  void showCookieNotice(BrowserWindow* w);
  void handle(QByteArray message);
};
