// Known-malicious sites, from lists downloaded to disk (URLhaus through
// urlhaus-filter, and the phishing-filter list) and matched locally. Not Google Safe Browsing: it
// knows far less, and only as of the last download.
#pragma once

#include <QDateTime>
#include <QHash>
#include <QList>
#include <QObject>
#include <QString>
#include <QUrl>

#include <memory>
#include <mutex>
#include <string>
#include <unordered_set>

class ListFetch;

class SafetyList : public QObject {
  Q_OBJECT
 public:
  struct Status {
    QString file, name;
    int hosts;          // loaded from the file
    QDateTime updated;  // invalid: never downloaded
    QString error;      // why the last download failed
  };

  explicit SafetyList(QObject* parent = nullptr);

  bool isMalicious(const QUrl& url) const;
  size_t size() const;
  QList<Status> lists() const;
  // Downloads what is stale (also checked hourly).
  void update();
  void setUrl(const QString& file, const QUrl& url);

  static QString directory();

 signals:
  void loaded();

 private:
  void load();

  using Set = std::unordered_set<std::string>;
  mutable std::mutex mutex_;
  std::shared_ptr<const Set> hosts_;
  QHash<QString, int> counts_;
  ListFetch* fetch_;
};
