// The running browser: its profiles, lists and windows.
#pragma once

#include <QList>
#include <QObject>
#include <QString>
#include <QStringList>

class BrowserWindow;
class QLocalServer;
class QWebEngineProfile;
class SafetyList;

namespace adblock {
class Blocker;
}

class App : public QObject {
  Q_OBJECT
 public:
  explicit App(QObject* parent = nullptr);
  ~App() override;

  adblock::Blocker* blocker() const { return blocker_; }
  SafetyList* safety() const { return safety_; }
  QWebEngineProfile* profile() const { return profile_; }
  // Off the record, made on demand, gone with the last private window.
  QWebEngineProfile* privateProfile();
  bool hasPrivateProfile() const { return private_ != nullptr; }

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

 protected:
  bool eventFilter(QObject* watched, QEvent* event) override;

 private:
  QWebEngineProfile* profile_;
  QWebEngineProfile* private_ = nullptr;
  adblock::Blocker* blocker_;
  SafetyList* safety_;
  QLocalServer* server_ = nullptr;
};
