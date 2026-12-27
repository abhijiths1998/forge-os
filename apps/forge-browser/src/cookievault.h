// The saved profile's cookies, on disk only encrypted. The engine keeps them
// in memory (NoPersistentCookies); this follows its cookie store, writes them
// to one authenticated-encrypted file whose key is in the keyring, and puts
// them back at the next start. Without a keyring nothing is written.
//
// Qt's cookie API has no SameSite (on the way out) and no partition key, so a
// cookie set during a run comes back as SameSite=Lax and unpartitioned.
#pragma once

#include <QList>
#include <QMap>
#include <QNetworkCookie>
#include <QObject>
#include <QSet>
#include <QString>
#include <QTimer>

#include <memory>
#include <thread>

#include "keyring.h"

class QWebEngineProfile;

class CookieVault : public QObject {
  Q_OBJECT
 public:
  // Reads the engine's old plaintext database, if any (so this comes before
  // the profile), and starts asking the keyring for the key. Only the holder of
  // the profile lock is `writable`: anyone else changes nothing on disk.
  explicit CookieVault(bool writable, QObject* parent = nullptr);
  ~CookieVault() override;

  // Follows the profile's cookies and puts the saved ones back. Waits for the
  // keyring up to keyWaitMs; call before any page is made.
  void restore(QWebEngineProfile* profile);
  // Writes now, if anything changed.
  void flush();
  // Forgets every cookie, on disk too.
  void clear();
  // Removes the files; for when no vault is running on them. False if one is
  // still there.
  static bool wipe();
  bool writable() const { return writable_; }
  QList<QNetworkCookie> cookies() const { return cookies_.values(); }

  // The engine's own limit is 3300 cookies of 4 KiB; these only bound a
  // runaway or a forged file.
  static constexpr int kMaxCookies = 10000;
  static constexpr int kMaxCookieSize = 4096;  // name and value
  static constexpr qint64 kMaxFileSize = 48 * 1024 * 1024;

  static QString path();
  static QString legacyPath();  // the engine's plaintext database

  // What the user should be told (empty: all is well).
  QString problem() const { return problem_; }

  static inline int keyWaitMs = 5000;

 signals:
  void problemChanged();

 private:
  using Cookies = QMap<QByteArray, QNetworkCookie>;
  enum class Key { Waiting, Ready, Unavailable };
  enum class Read { Ok, Missing, Bad, Unreadable };

  void keyArrived(const Keyring::Result& result);
  // Once there is a key: the file, the old database, and from then on saving.
  void load();
  void putBack(const QList<QNetworkCookie>& cookies);
  void put(const QNetworkCookie& cookie);
  Read read(Cookies& out);
  bool write();
  void report(const QString& problem);
  // A cookie of the old database is gone or replaced and there's no vault to
  // say so: take its row out, or it comes back at the next start.
  void forgetLegacy(const QByteArray& key);
  void dropLegacy();
  void changed();

  QWebEngineProfile* profile_ = nullptr;
  Cookies cookies_;
  Cookies legacy_;
  QSet<QByteArray> removed_;  // before the file was loaded
  QSet<QByteArray> drop_;     // rows to take out of the old database
  QTimer drop_timer_;
  bool writable_;
  bool legacyPending_ = false;  // a database to remove once it's in the vault
  bool unreadable_ = false;     // an old database we can't take over
  bool loaded_ = false;         // nothing is written until then
  bool starting_ = false;       // inside restore()
  bool late_ = false;           // restore() gave up waiting for the key
  bool dirty_ = false;
  Key state_ = Key::Waiting;
  Keyring::Result key_;
  Keyring keyring_;
  std::thread thread_;
  QTimer timer_;
  QString problem_;
};
