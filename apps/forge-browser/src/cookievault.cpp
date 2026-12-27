#include "cookievault.h"

#include <QDataStream>
#include <QDateTime>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QSaveFile>
#include <QScopeGuard>
#include <QStandardPaths>
#include <QUrl>
#include <QWebEngineCookieStore>
#include <QWebEnginePage>
#include <QWebEngineProfile>

#include <sodium.h>
#include <sqlite3.h>

namespace {

// Magic and format version; authenticated with the rest.
const QByteArray kHeader("FGCV\x01", 5);
constexpr int kNonce = crypto_aead_xchacha20poly1305_ietf_NPUBBYTES;
constexpr int kTag = crypto_aead_xchacha20poly1305_ietf_ABYTES;
static_assert(Keyring::kKeySize == crypto_aead_xchacha20poly1305_ietf_KEYBYTES);

QByteArray id(const QNetworkCookie& c) {
  return c.domain().toUtf8() + '\0' + c.path().toUtf8() + '\0' + c.name();
}

bool expired(const QNetworkCookie& c) {
  return !c.isSessionCookie() && c.expirationDate() <= QDateTime::currentDateTimeUtc();
}

// A nameless cookie with "=" in it can't be set again (it would read as a
// named one), so kept it could never be replaced or removed.
bool storable(const QNetworkCookie& c) {
  return !(c.name().isEmpty() && c.value().contains('=')) &&
         c.name().size() + c.value().size() <= CookieVault::kMaxCookieSize;
}

QByteArray serialize(const QList<QNetworkCookie>& cookies) {
  QByteArray out;
  QDataStream s(&out, QIODevice::WriteOnly);
  s.setVersion(QDataStream::Qt_6_0);
  s << quint32(cookies.size());
  for (const QNetworkCookie& c : cookies) {
    s << c.name() << c.value() << c.domain() << c.path() << c.isSecure() << c.isHttpOnly()
      << qint32(c.sameSitePolicy())
      << qint64(c.isSessionCookie() ? -1 : c.expirationDate().toMSecsSinceEpoch());
  }
  return out;
}

bool parse(const QByteArray& data, QList<QNetworkCookie>& out) {
  QDataStream s(data);
  s.setVersion(QDataStream::Qt_6_0);
  quint32 count = 0;
  s >> count;
  if (count > quint32(CookieVault::kMaxCookies)) return false;
  for (quint32 i = 0; i < count && s.status() == QDataStream::Ok; i++) {
    QByteArray name, value;
    QString domain, path;
    bool secure = false, httpOnly = false;
    qint32 sameSite = 0;
    qint64 expiry = -1;
    s >> name >> value >> domain >> path >> secure >> httpOnly >> sameSite >> expiry;
    QNetworkCookie c(name, value);
    c.setDomain(domain);
    c.setPath(path);
    c.setSecure(secure);
    c.setHttpOnly(httpOnly);
    c.setSameSitePolicy(static_cast<QNetworkCookie::SameSite>(sameSite));
    if (expiry >= 0) c.setExpirationDate(QDateTime::fromMSecsSinceEpoch(expiry).toUTC());
    out << c;
  }
  return s.status() == QDataStream::Ok && out.size() == qsizetype(count);
}

// The engine's own database. Partitioned cookies are left out: restored they
// would lose their partition, and be sent where they weren't.
bool readDatabase(const QString& file, QList<QNetworkCookie>& out) {
  sqlite3* db = nullptr;
  if (sqlite3_open_v2(QFile::encodeName(file).constData(), &db, SQLITE_OPEN_READWRITE,
                      nullptr) != SQLITE_OK) {
    sqlite3_close(db);
    return false;
  }
  sqlite3_busy_timeout(db, 1000);
  sqlite3_stmt* q = nullptr;
  bool ok = sqlite3_prepare_v2(db, "SELECT * FROM cookies", -1, &q, nullptr) == SQLITE_OK;
  if (ok) {
    QHash<QByteArray, int> column;
    for (int i = 0; i < sqlite3_column_count(q); i++) column[sqlite3_column_name(q, i)] = i;
    for (const char* needed : {"host_key", "name", "value", "path", "expires_utc",
                               "is_secure", "is_httponly", "has_expires", "samesite"}) {
      ok = ok && column.contains(needed);
    }
    auto bytes = [&](const char* name) {
      const int i = column.value(name);
      const auto* data = static_cast<const char*>(sqlite3_column_blob(q, i));
      return QByteArray(data, sqlite3_column_bytes(q, i));
    };
    auto number = [&](const char* name) { return sqlite3_column_int64(q, column.value(name)); };
    int step = SQLITE_DONE;
    while (ok && (step = sqlite3_step(q)) == SQLITE_ROW) {
      if (out.size() >= CookieVault::kMaxCookies) {
        step = SQLITE_DONE;
        break;
      }
      if (column.contains("top_frame_site_key") && !bytes("top_frame_site_key").isEmpty()) {
        continue;
      }
      // Qt WebEngine never encrypts values; one that is can't be carried over.
      if (column.contains("encrypted_value") && !bytes("encrypted_value").isEmpty()) continue;
      QNetworkCookie c(bytes("name"), bytes("value"));
      c.setDomain(QString::fromUtf8(bytes("host_key")));
      c.setPath(QString::fromUtf8(bytes("path")));
      c.setSecure(number("is_secure"));
      c.setHttpOnly(number("is_httponly"));
      const qint64 sameSite = number("samesite");  // -1, 0 none, 1 lax, 2 strict
      if (sameSite >= 0 && sameSite <= 2) {
        c.setSameSitePolicy(static_cast<QNetworkCookie::SameSite>(sameSite + 1));
      }
      if (number("has_expires")) {
        // Microseconds since 1601.
        c.setExpirationDate(QDateTime::fromMSecsSinceEpoch(
                                number("expires_utc") / 1000 - 11644473600000LL)
                                .toUTC());
      }
      out << c;
    }
    ok = ok && step == SQLITE_DONE;
  }
  sqlite3_finalize(q);
  sqlite3_close(db);
  return ok;
}

// The database last, and only once the rest has gone: while it is there the
// next start tries again. False if anything is left.
bool removeDatabase() {
  bool gone = true;
  for (const char* tail : {"-journal", "-wal", "-shm", ""}) {
    const QString file = CookieVault::legacyPath() + tail;
    if (!gone && !*tail) break;
    QFile::remove(file);
    gone = gone && !QFileInfo::exists(file);
  }
  return gone;
}

// Takes these cookies out of the old database, overwriting what they held.
bool deleteRows(const QList<QNetworkCookie>& cookies) {
  sqlite3* db = nullptr;
  if (sqlite3_open_v2(QFile::encodeName(CookieVault::legacyPath()).constData(), &db,
                      SQLITE_OPEN_READWRITE, nullptr) != SQLITE_OK) {
    sqlite3_close(db);
    return false;
  }
  sqlite3_busy_timeout(db, 1000);
  sqlite3_stmt* q = nullptr;
  bool ok = sqlite3_exec(db, "PRAGMA secure_delete=ON", nullptr, nullptr, nullptr) == SQLITE_OK &&
            sqlite3_prepare_v2(db,
                               "DELETE FROM cookies WHERE host_key=?1 AND path=?2 AND name=?3",
                               -1, &q, nullptr) == SQLITE_OK;
  for (const QNetworkCookie& c : cookies) {
    if (!ok) break;
    const QByteArray values[] = {c.domain().toUtf8(), c.path().toUtf8(), c.name()};
    for (int i = 0; i < 3; i++) {
      sqlite3_bind_text(q, i + 1, values[i].constData(), values[i].size(), SQLITE_TRANSIENT);
    }
    ok = sqlite3_step(q) == SQLITE_DONE;
    sqlite3_reset(q);
  }
  sqlite3_finalize(q);
  sqlite3_close(db);
  return ok;
}

// What the engine is told. Host-only cookies go in without a Domain, or they'd
// become domain cookies (and __Host- ones would be refused).
void set(QWebEngineCookieStore* store, QNetworkCookie c) {
  const bool hostOnly = !c.domain().startsWith('.');
  QUrl origin;
  origin.setScheme(c.isSecure() ? "https" : "http");
  origin.setHost(hostOnly ? c.domain() : c.domain().mid(1));
  origin.setPath(c.path());
  if (hostOnly) c.setDomain({});
  // Unknown (see the header): Lax, which unlike "unset" never goes with a
  // cross-site POST.
  if (c.sameSitePolicy() == QNetworkCookie::SameSite::Default) {
    c.setSameSitePolicy(QNetworkCookie::SameSite::Lax);
  }
  store->setCookie(c, origin);
}

}  // namespace

QString CookieVault::path() {
  return QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) + "/cookies.vault";
}

QString CookieVault::legacyPath() {
  return QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) +
         "/QtWebEngine/default/Cookies";
}

bool CookieVault::wipe() {
  const QFileInfo file(path());
  QDir dir = file.dir();
  // The file, the ones kept aside, and a half-written one.
  for (const QString& name : dir.entryList({file.fileName() + "*"}, QDir::Files)) {
    dir.remove(name);
  }
  const bool left = !dir.entryList({file.fileName() + "*"}, QDir::Files).isEmpty();
  return removeDatabase() && !left;
}

CookieVault::CookieVault(bool writable, QObject* parent)
    : QObject(parent), writable_(writable) {
  // Long enough for a replaced cookie's new value to follow its removal.
  drop_timer_.setSingleShot(true);
  drop_timer_.setInterval(200);
  connect(&drop_timer_, &QTimer::timeout, this, &CookieVault::dropLegacy);
  timer_.setSingleShot(true);
  timer_.setInterval(1500);
  connect(&timer_, &QTimer::timeout, this, &CookieVault::flush);
  if (QFile::exists(legacyPath())) {
    QList<QNetworkCookie> old;
    legacyPending_ = readDatabase(legacyPath(), old);
    unreadable_ = !legacyPending_;
    if (unreadable_) {
      qWarning("forge-browser: the old cookie database can't be read; left in place");
      problem_ = "Cookies saved by an earlier version couldn't be read. They are still on "
                 "disk, unencrypted.";
    }
    for (const QNetworkCookie& c : old) {
      if (!expired(c) && storable(c)) legacy_.insert(id(c), c);
    }
  }
  thread_ = std::thread([this] {
    Keyring::Result result = keyring_.fetchOrCreate();
    QMetaObject::invokeMethod(
        this, [this, result] { keyArrived(result); }, Qt::QueuedConnection);
  });
}

CookieVault::~CookieVault() {
  dropLegacy();
  flush();
  keyring_.cancel();
  if (thread_.joinable()) thread_.join();
  for (auto& key : key_.keys) sodium_memzero(key.data(), key.size());
}

void CookieVault::keyArrived(const Keyring::Result& result) {
  key_ = result;
  if (key_.keys.empty()) {
    state_ = Key::Unavailable;
    qWarning("forge-browser: no cookie key: %s", key_.error.c_str());
    report("The keyring is unavailable, so cookies are kept only until you close the "
           "browser. Sites you sign in to won't be remembered.");
    return;
  }
  state_ = Key::Ready;
  // Before restore() there is nothing to load into yet.
  if (profile_ && !loaded_) load();
}

void CookieVault::restore(QWebEngineProfile* profile) {
  if (profile_) return;
  profile_ = profile;
  starting_ = true;
  const auto done = qScopeGuard([this] { starting_ = false; });
  auto* store = profile->cookieStore();
  connect(store, &QWebEngineCookieStore::cookieAdded, this, &CookieVault::put);
  connect(store, &QWebEngineCookieStore::cookieRemoved, this,
          [this](const QNetworkCookie& c) {
            if (!loaded_) removed_.insert(id(c));
            forgetLegacy(id(c));
            if (cookies_.remove(id(c))) changed();
          });

  if (state_ == Key::Waiting) {
    QEventLoop loop;
    QTimer deadline;
    deadline.setSingleShot(true);
    connect(&deadline, &QTimer::timeout, &loop, &QEventLoop::quit);
    QTimer poll;
    connect(&poll, &QTimer::timeout, &loop, [this, &loop] {
      if (state_ != Key::Waiting) loop.quit();
    });
    deadline.start(keyWaitMs);
    poll.start(10);
    loop.exec();
  }
  if (state_ == Key::Ready) {
    if (!loaded_) load();
    return;
  }
  if (state_ == Key::Waiting) {
    late_ = true;
    report("The keyring hasn't answered. Saved sign-ins come back once you unlock it; "
           "until then cookies are not saved.");
  }
  // No key (yet): the old database still signs the user in for this run.
  cookies_.insert(legacy_);
  putBack(legacy_.values());
}

// Into the engine, and (at startup) wait until it has them.
void CookieVault::putBack(const QList<QNetworkCookie>& cookies) {
  if (cookies.isEmpty()) return;
  auto* store = profile_->cookieStore();
  std::unique_ptr<QWebEnginePage> warmup;
  QSet<QByteArray> waiting;
  QEventLoop loop;
  // One the engine refuses is never announced: a pause ends the wait too.
  QTimer quiet;
  quiet.setSingleShot(true);
  connect(&quiet, &QTimer::timeout, &loop, &QEventLoop::quit);
  if (starting_) {
    // The engine holds cookies back until something loads.
    warmup = std::make_unique<QWebEnginePage>(profile_);
    warmup->load(QUrl("about:blank"));
    connect(store, &QWebEngineCookieStore::cookieAdded, &loop,
            [&](const QNetworkCookie& c) {
              waiting.remove(id(c));
              quiet.start(500);
              if (waiting.isEmpty()) loop.quit();
            });
  }
  // Insecure ones first: they may not be set over an existing secure one.
  for (bool secure : {false, true}) {
    for (const QNetworkCookie& c : cookies) {
      if (c.isSecure() != secure) continue;
      waiting.insert(id(c));
      set(store, c);
    }
  }
  if (!starting_) return;
  QTimer::singleShot(3000, &loop, &QEventLoop::quit);
  loop.exec();
}

void CookieVault::load() {
  Cookies saved;
  const Read result = read(saved);
  // The file is there and must stay: run from memory, the old database too.
  const auto leaveIt = [this](const QString& why) {
    report(why);
    cookies_.insert(legacy_);
    putBack(legacy_.values());
  };
  if (result == Read::Unreadable) {
    leaveIt("Saved cookies can't be opened; new ones are not saved this time.");
    return;
  }
  if (result == Read::Bad && writable_) {
    QString aside = path() + ".bad";
    if (QFile::exists(aside)) {
      aside += "-" + QString::number(QDateTime::currentMSecsSinceEpoch());
    }
    if (!QFile::rename(path(), aside)) {
      leaveIt("Saved cookies are damaged; new ones are not saved this time.");
      return;
    }
    report("Saved cookies couldn't be decrypted, so you're signed out. The file was kept "
           "as " + QFileInfo(aside).fileName() + ".");
  }

  // The old database, under the vault, under what this run has seen.
  Cookies merged = legacy_;
  merged.insert(saved);
  QList<QNetworkCookie> restore;
  for (auto it = merged.cbegin(); it != merged.cend(); ++it) {
    if (removed_.contains(it.key()) || expired(it.value())) continue;
    if (cookies_.contains(it.key()) && cookies_[it.key()] != legacy_.value(it.key())) continue;
    cookies_.insert(it.key(), it.value());
    restore << it.value();
  }
  loaded_ = true;
  removed_.clear();
  // Came back from a late keyring: that notice is stale.
  if (late_ && result != Read::Bad) {
    problem_.clear();
    emit problemChanged();
  }
  dirty_ = legacyPending_ || cookies_ != saved;
  flush();
  putBack(restore);
}

void CookieVault::put(const QNetworkCookie& cookie) {
  const QByteArray key = id(cookie);
  const bool gone = expired(cookie) || !storable(cookie);
  if (auto old = legacy_.constFind(key); old != legacy_.constEnd()) {
    if (gone || old->value() != cookie.value()) {
      forgetLegacy(key);
    } else {
      drop_.remove(key);  // the same again
    }
  }
  if (gone) {
    // The saved one must not come back either, once the file is read.
    if (!loaded_) removed_.insert(key);
    if (cookies_.remove(key)) changed();
    return;
  }
  if (!cookies_.contains(key) && cookies_.size() >= kMaxCookies) return;
  QNetworkCookie c = cookie;
  if (auto it = cookies_.constFind(key); it != cookies_.constEnd()) {
    // The engine doesn't say SameSite: what we know of an unchanged one stays.
    if (it->value() == c.value()) c.setSameSitePolicy(it->sameSitePolicy());
    if (*it == c) return;
  }
  cookies_.insert(key, c);
  removed_.remove(key);
  changed();
}

void CookieVault::changed() {
  dirty_ = true;
  // Not restarted: a busy page can't put the write off for ever.
  if (loaded_ && !timer_.isActive()) timer_.start();
}

CookieVault::Read CookieVault::read(Cookies& out) {
  QFile f(path());
  if (!f.exists()) return Read::Missing;
  if (!f.open(QIODevice::ReadOnly)) return Read::Unreadable;
  if (f.size() > kMaxFileSize) return Read::Bad;
  const QByteArray data = f.readAll();
  const qsizetype body = data.size() - kHeader.size() - kNonce;
  if (body < kTag || !data.startsWith(kHeader)) return Read::Bad;
  const auto* nonce = reinterpret_cast<const unsigned char*>(data.constData()) + kHeader.size();
  QByteArray plain(body - kTag, Qt::Uninitialized);
  for (const Keyring::Key& key : key_.keys) {
    unsigned long long size = 0;
    if (crypto_aead_xchacha20poly1305_ietf_decrypt(
            reinterpret_cast<unsigned char*>(plain.data()), &size, nullptr, nonce + kNonce,
            body, reinterpret_cast<const unsigned char*>(kHeader.constData()), kHeader.size(),
            nonce, key.data()) != 0) {
      continue;
    }
    QList<QNetworkCookie> cookies;
    const bool ok = parse(plain, cookies);
    sodium_memzero(plain.data(), plain.size());
    if (!ok) return Read::Bad;
    for (const QNetworkCookie& c : cookies) out.insert(id(c), c);
    return Read::Ok;
  }
  return Read::Bad;
}

void CookieVault::forgetLegacy(const QByteArray& key) {
  if (!writable_ || !legacyPending_ || !legacy_.contains(key)) return;
  drop_.insert(key);
  drop_timer_.start();
}

void CookieVault::dropLegacy() {
  drop_timer_.stop();
  if (!legacyPending_ || drop_.isEmpty()) return;
  QList<QNetworkCookie> rows;
  for (const QByteArray& key : std::as_const(drop_)) rows << legacy_.take(key);
  drop_.clear();
  if (!deleteRows(rows)) {
    report("A sign-in you ended couldn't be removed from the cookies an earlier version "
           "saved.");
  }
}

bool CookieVault::write() {
  if (state_ != Key::Ready || !writable_) return false;
  QList<QNetworkCookie> keep;
  for (const QNetworkCookie& c : std::as_const(cookies_)) {
    if (!expired(c)) keep << c;
  }
  QByteArray plain = serialize(keep);
  QByteArray nonce(kNonce, Qt::Uninitialized);
  randombytes_buf(nonce.data(), nonce.size());
  QByteArray sealed(plain.size() + kTag, Qt::Uninitialized);
  unsigned long long size = 0;
  crypto_aead_xchacha20poly1305_ietf_encrypt(
      reinterpret_cast<unsigned char*>(sealed.data()), &size,
      reinterpret_cast<const unsigned char*>(plain.constData()), plain.size(),
      reinterpret_cast<const unsigned char*>(kHeader.constData()), kHeader.size(), nullptr,
      reinterpret_cast<const unsigned char*>(nonce.constData()), key_.keys.front().data());
  sodium_memzero(plain.data(), plain.size());

  QDir().mkpath(QFileInfo(path()).path());
  QSaveFile f(path());
  if (!f.open(QIODevice::WriteOnly) ||
      !f.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner)) {
    return false;
  }
  f.write(kHeader);
  f.write(nonce);
  f.write(sealed);
  return f.commit();
}

void CookieVault::flush() {
  timer_.stop();
  if (!loaded_ || !dirty_ || !writable_) return;
  if (!write()) {
    report(legacyPending_ ? "Cookies from an earlier version couldn't be encrypted. They "
                            "are still on disk, unencrypted."
                          : "Cookies couldn't be saved (is the disk full?).");
    return;
  }
  dirty_ = false;
  if (!legacyPending_) return;
  // The old database goes only once the vault is known to hold it all.
  Cookies check;
  if (read(check) != Read::Ok || check != cookies_) return;
  if (!removeDatabase()) {
    report("Cookies from an earlier version couldn't be deleted. They are still on disk, "
           "unencrypted.");
    return;
  }
  legacyPending_ = false;
  legacy_.clear();
  drop_.clear();
}

void CookieVault::clear() {
  timer_.stop();
  cookies_.clear();
  legacy_.clear();
  removed_.clear();
  drop_.clear();
  legacyPending_ = false;
  unreadable_ = false;
  dirty_ = false;
  if (writable_ && !wipe()) {
    legacyPending_ = QFile::exists(legacyPath());
    report("Some saved cookies couldn't be deleted. They are still on disk.");
  }
}

void CookieVault::report(const QString& problem) {
  QString text = problem;
  if ((unreadable_ || (legacyPending_ && !legacy_.isEmpty())) && !text.contains("unencrypted")) {
    text += " Sign-ins saved by an earlier version are still on disk, unencrypted.";
  }
  if (problem_ == text) return;
  problem_ = text;
  emit problemChanged();
}
