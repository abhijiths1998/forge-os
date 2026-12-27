// Site permissions: deny unless the user allows, once, until exit, or always.
#pragma once

#include <QHash>
#include <QList>
#include <QObject>
#include <QString>
#include <QUrl>
#include <QWebEnginePermission>

class QWebEngineProfile;

class Permissions : public QObject {
  Q_OBJECT
 public:
  enum class Answer { Deny, Once, Session, Always };
  struct Grant {
    QString origin;
    int type;
    bool always;
  };

  static Permissions* instance();

  // Grant or deny, asking if nothing is remembered. A session's grants are
  // the profile's alone, and an off-the-record profile neither sees nor makes
  // permanent ones. True if the engine's memory of the grant should be cleared
  // when the page is left (it was "once").
  bool handle(QWebEnginePermission permission, QWebEngineProfile* profile,
              QWidget* parent);

  // Only pages that arrived securely may ask at all.
  static bool secureOrigin(const QUrl& origin);
  static QString describe(int type);

  // What a normal window, or a private one, has been given.
  QList<Grant> grants(bool offTheRecord = false) const;
  void revoke(const QString& origin, int type, bool offTheRecord = false);

 private:
  // By profile kind (false: saved, true: private), then "origin|type".
  QHash<QString, int> session_[2];
  // What the engine was told, to take back on revoke (it remembers for the run).
  QHash<QString, QList<QWebEnginePermission>> granted_[2];
  // Forgets the private grants with the profile they were made in.
  QObject* private_profile_ = nullptr;
};
