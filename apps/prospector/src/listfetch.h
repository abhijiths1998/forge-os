// Keeps downloaded lists on disk fresh: each file is judged by its own date,
// checked hourly while the browser runs, and replaced only by a download
// that is HTTP 200 and looks like a list. A failure keeps the old file and
// waits longer each time before trying again.
#pragma once

#include <QByteArray>
#include <QDateTime>
#include <QHash>
#include <QList>
#include <QObject>
#include <QString>
#include <QUrl>

#include <functional>

class QNetworkAccessManager;
class QNetworkReply;

class ListFetch : public QObject {
  Q_OBJECT
 public:
  struct Source {
    QString file;
    QUrl url;
    std::function<bool(const QByteArray&)> valid;
  };

  ListFetch(const QString& dir, const QList<Source>& sources, qint64 maxAgeSecs,
            QObject* parent);

  // Fetches the lists that are missing or stale and not waiting after a failure.
  void update();
  // Why the last download of `file` failed; empty if it didn't.
  QString error(const QString& file) const { return state_.value(file).error; }
  // Another place to get `file` from (the tests' own server).
  void setUrl(const QString& file, const QUrl& url);

 signals:
  // A round of downloads is over; `changed` if any file was replaced.
  void done(bool changed);

 private:
  struct State {
    int failures = 0;
    QDateTime notBefore;
    QString error;
  };

  void finished(QNetworkReply* reply, const Source& source, const QByteArray& body);

  QString dir_;
  QList<Source> sources_;
  qint64 max_age_;
  QHash<QString, State> state_;
  QNetworkAccessManager* net_;
  int pending_ = 0;
  bool changed_ = false;
};
