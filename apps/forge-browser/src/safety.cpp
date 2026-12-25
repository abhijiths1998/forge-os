#include "safety.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLocale>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QPointer>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTimer>

#include <thread>

namespace {

struct List {
  const char* file;
  const char* url;
};
constexpr List kLists[] = {
    {"urlhaus.txt", "https://urlhaus.abuse.ch/downloads/hostfile/"},
    {"phishing.txt",
     "https://malware-filter.gitlab.io/malware-filter/phishing-filter-hosts.txt"},
};
constexpr qint64 kRefreshSecs = 24 * 3600;

}  // namespace

QString SafetyList::directory() {
  return QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + "/safety";
}

SafetyList::SafetyList(QObject* parent)
    : QObject(parent), net_(new QNetworkAccessManager(this)) {
  load();
  const QFileInfo stamp(directory() + "/" + kLists[0].file);
  if (!stamp.exists() ||
      stamp.lastModified().secsTo(QDateTime::currentDateTime()) > kRefreshSecs) {
    QTimer::singleShot(4000, this, &SafetyList::update);
  }
}

// Hosts-file lines ("0.0.0.0 host") or bare host names.
void SafetyList::load() {
  QPointer<SafetyList> self(this);
  const QString dir = directory();
  std::thread([self, dir] {
    auto set = std::make_shared<Set>();
    for (const auto& list : kLists) {
      QFile f(dir + "/" + list.file);
      if (!f.open(QIODevice::ReadOnly)) continue;
      while (!f.atEnd()) {
        const QByteArray line = f.readLine().simplified().toLower();
        if (line.isEmpty() || line.startsWith('#') || line.startsWith('!')) continue;
        const qsizetype space = line.indexOf(' ');
        const QByteArray host = space < 0 ? line : line.mid(space + 1);
        if (host == "localhost" || !host.contains('.')) continue;
        set->insert(host.toStdString());
      }
    }
    QMetaObject::invokeMethod(
        QCoreApplication::instance(),
        [self, set] {
          if (!self) return;
          {
            std::lock_guard lock(self->mutex_);
            self->hosts_ = set;
          }
          emit self->loaded();
        },
        Qt::QueuedConnection);
  }).detach();
}

bool SafetyList::isMalicious(const QUrl& url) const {
  std::shared_ptr<const Set> set;
  {
    std::lock_guard lock(mutex_);
    set = hosts_;
  }
  if (!set || set->empty()) return false;
  QByteArray host = url.host(QUrl::FullyEncoded).toLower().toLatin1();
  if (host.endsWith('.')) host.chop(1);
  // The host or a parent of it (never a bare TLD).
  while (host.contains('.')) {
    if (set->count(host.toStdString())) return true;
    host = host.mid(host.indexOf('.') + 1);
  }
  return false;
}

size_t SafetyList::size() const {
  std::lock_guard lock(mutex_);
  return hosts_ ? hosts_->size() : 0;
}

QString SafetyList::lastUpdated() const {
  const QFileInfo f(directory() + "/" + kLists[0].file);
  return f.exists() ? QLocale().toString(f.lastModified(), QLocale::ShortFormat)
                    : QString();
}

void SafetyList::update() {
  if (pending_ > 0) return;
  QDir().mkpath(directory());
  for (const auto& list : kLists) {
    pending_++;
    QNetworkRequest req{QUrl(QString::fromLatin1(list.url))};
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                     QNetworkRequest::NoLessSafeRedirectPolicy);
    req.setTransferTimeout(30000);
    QNetworkReply* reply = net_->get(req);
    const QString path = directory() + "/" + list.file;
    connect(reply, &QNetworkReply::finished, this, [this, reply, path] {
      reply->deleteLater();
      const QByteArray body = reply->readAll();
      if (reply->error() == QNetworkReply::NoError && body.size() > 256) {
        QSaveFile f(path);
        if (f.open(QIODevice::WriteOnly)) {
          f.write(body);
          f.commit();
        }
      }
      if (--pending_ == 0) load();
    });
  }
}
