#include "listfetch.h"

#include <QDir>
#include <QFileInfo>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QSaveFile>
#include <QTimer>

#include <algorithm>
#include <memory>

namespace {
constexpr int kCheckMs = 3600 * 1000;
constexpr int kStartMs = 4000;
constexpr qint64 kMaxBackoffHours = 12;
// Several times the largest list; counted as it arrives, after decompression.
constexpr qsizetype kMaxBytes = 32 * 1024 * 1024;
}  // namespace

ListFetch::ListFetch(const QString& dir, const QList<Source>& sources,
                     qint64 maxAgeSecs, QObject* parent)
    : QObject(parent), dir_(dir), sources_(sources), max_age_(maxAgeSecs),
      net_(new QNetworkAccessManager(this)) {
  auto* timer = new QTimer(this);
  connect(timer, &QTimer::timeout, this, &ListFetch::update);
  timer->start(kCheckMs);
  QTimer::singleShot(kStartMs, this, &ListFetch::update);
}

void ListFetch::setUrl(const QString& file, const QUrl& url) {
  for (auto& s : sources_) {
    if (s.file == file) s.url = url;
  }
  state_.remove(file);
}

void ListFetch::update() {
  if (pending_ > 0) return;
  QDir().mkpath(dir_);
  const QDateTime now = QDateTime::currentDateTime();
  changed_ = false;
  for (const auto& source : std::as_const(sources_)) {
    const QFileInfo f(dir_ + "/" + source.file);
    if (f.exists() && f.lastModified().secsTo(now) < max_age_) continue;
    const State state = state_.value(source.file);
    if (state.notBefore.isValid() && now < state.notBefore) continue;
    pending_++;
    QNetworkRequest req{source.url};
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                     QNetworkRequest::NoLessSafeRedirectPolicy);
    req.setTransferTimeout(30000);
    QNetworkReply* reply = net_->get(req);
    auto body = std::make_shared<QByteArray>();
    connect(reply, &QNetworkReply::readyRead, this, [reply, body] {
      body->append(reply->readAll());
      if (body->size() > kMaxBytes) reply->abort();
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, source, body] {
      body->append(reply->readAll());
      finished(reply, source, *body);
    });
  }
}

void ListFetch::finished(QNetworkReply* reply, const Source& source,
                         const QByteArray& body) {
  reply->deleteLater();
  const int status =
      reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
  QString error;
  if (body.size() > kMaxBytes) {
    error = "the download was too large";
  } else if (status != 0 && status != 200) {
    error = QString("HTTP %1").arg(status);
  } else if (reply->error() != QNetworkReply::NoError) {
    error = reply->errorString();
  } else {
    if (!source.valid(body)) {
      error = "the download was not a list";
    } else {
      QSaveFile f(dir_ + "/" + source.file);
      if (!f.open(QIODevice::WriteOnly) || f.write(body) != body.size() ||
          !f.commit()) {
        error = f.errorString();
      }
    }
  }

  State& state = state_[source.file];
  state.error = error;
  if (error.isEmpty()) {
    state.failures = 0;
    state.notBefore = {};
    changed_ = true;
  } else {
    // 1, 2, 4, 8, then 12 hours; a little short so the hourly check that
    // falls due is not missed.
    const qint64 hours =
        std::min(kMaxBackoffHours, qint64(1) << std::min(state.failures, 4));
    state.failures++;
    state.notBefore = QDateTime::currentDateTime().addSecs(hours * 3600 - 300);
    qWarning("list %s not updated: %s", qPrintable(source.file), qPrintable(error));
  }
  if (--pending_ == 0) emit done(changed_);
}
