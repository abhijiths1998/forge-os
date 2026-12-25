// Known-malicious sites, from lists downloaded to disk (URLhaus and the
// phishing-filter list) and matched locally. Not Google Safe Browsing: it
// knows far less, and only as of the last download.
#pragma once

#include <QObject>
#include <QString>
#include <QUrl>

#include <memory>
#include <mutex>
#include <string>
#include <unordered_set>

class QNetworkAccessManager;

class SafetyList : public QObject {
  Q_OBJECT
 public:
  explicit SafetyList(QObject* parent = nullptr);

  bool isMalicious(const QUrl& url) const;
  size_t size() const;
  QString lastUpdated() const;
  void update();

  static QString directory();

 signals:
  void loaded();

 private:
  void load();

  using Set = std::unordered_set<std::string>;
  mutable std::mutex mutex_;
  std::shared_ptr<const Set> hosts_;
  QNetworkAccessManager* net_;
  int pending_ = 0;
};
