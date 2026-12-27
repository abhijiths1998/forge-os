#include "safety.h"

#include "listfetch.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QPointer>
#include <QStandardPaths>

#include <thread>

namespace {

struct List {
  const char* file;
  const char* name;
  const char* url;
  int minHosts;  // a download with fewer is broken
};
constexpr List kLists[] = {
    {"urlhaus.txt", "URLhaus malware list",
     "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-hosts.txt", 500},
    {"phishing.txt", "Phishing list",
     "https://malware-filter.gitlab.io/malware-filter/phishing-filter-hosts.txt", 2000},
};
// The lists say "Expires: 12 hours".
constexpr qint64 kRefreshSecs = 12 * 3600;

// The host on a hosts-file line ("0.0.0.0 host") or a bare host name; empty
// for comments and anything else.
QByteArray hostOn(const QByteArray& raw) {
  const QByteArray line = raw.simplified().toLower();
  if (line.isEmpty() || line.startsWith('#') || line.startsWith('!')) return {};
  const qsizetype space = line.indexOf(' ');
  if (space >= 0) {
    const QByteArray address = line.left(space);
    if (address != "0.0.0.0" && address != "127.0.0.1") return {};
  }
  const QByteArray host = line.mid(space + 1);
  if (host == "localhost" || !host.contains('.')) return {};
  for (const char c : host) {
    // Anything but markup and spaces: some entries are not plain ASCII.
    if (c == ' ' || c == '<' || c == '>' || c == '"' || c == '/') return {};
  }
  return host;
}

// A whole hosts file: enough hosts, little else, and not cut off mid-line.
bool isHostList(const QByteArray& body, int minHosts) {
  if (!body.endsWith('\n')) return false;
  int hosts = 0, other = 0;
  for (const QByteArray& raw : body.split('\n')) {
    const QByteArray line = raw.trimmed();
    if (line.isEmpty() || line.startsWith('#') || line.startsWith('!')) continue;
    hostOn(line).isEmpty() ? other++ : hosts++;
  }
  return hosts >= minHosts && other <= hosts / 20;
}

}  // namespace

QString SafetyList::directory() {
  return QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + "/safety";
}

SafetyList::SafetyList(QObject* parent) : QObject(parent) {
  QList<ListFetch::Source> sources;
  for (const auto& list : kLists) {
    sources.append({list.file, QUrl(QString::fromLatin1(list.url)),
                    [min = list.minHosts](const QByteArray& body) {
                      return isHostList(body, min);
                    }});
  }
  fetch_ = new ListFetch(directory(), sources, kRefreshSecs, this);
  // Also after a failure, so what is shown about the lists is current.
  connect(fetch_, &ListFetch::done, this, &SafetyList::load);
  load();
}

void SafetyList::load() {
  QPointer<SafetyList> self(this);
  const QString dir = directory();
  std::thread([self, dir] {
    auto set = std::make_shared<Set>();
    QHash<QString, int> counts;
    for (const auto& list : kLists) {
      QFile f(dir + "/" + list.file);
      if (!f.open(QIODevice::ReadOnly)) continue;
      while (!f.atEnd()) {
        const QByteArray host = hostOn(f.readLine());
        if (host.isEmpty()) continue;
        set->insert(host.toStdString());
        counts[list.file]++;
      }
    }
    QMetaObject::invokeMethod(
        QCoreApplication::instance(),
        [self, set, counts] {
          if (!self) return;
          {
            std::lock_guard lock(self->mutex_);
            self->hosts_ = set;
          }
          self->counts_ = counts;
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

QList<SafetyList::Status> SafetyList::lists() const {
  QList<Status> out;
  for (const auto& list : kLists) {
    const QFileInfo f(directory() + "/" + list.file);
    out.append({list.file, list.name, counts_.value(list.file),
                f.exists() ? f.lastModified() : QDateTime(),
                fetch_->error(list.file)});
  }
  return out;
}

void SafetyList::setUrl(const QString& file, const QUrl& url) {
  fetch_->setUrl(file, url);
}

void SafetyList::update() { fetch_->update(); }
