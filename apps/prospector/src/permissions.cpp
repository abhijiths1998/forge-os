#include "permissions.h"

#include <QHostAddress>
#include <QSettings>
#include <QWebEngineProfile>

#include "prompts.h"

namespace {

QString keyFor(const QString& origin, int type) {
  return origin + "|" + QString::number(type);
}

QString originOf(const QUrl& u) {
  return u.adjusted(QUrl::RemovePath | QUrl::RemoveQuery | QUrl::RemoveFragment |
                    QUrl::RemoveUserInfo)
      .toString(QUrl::FullyEncoded);
}

// QSettings treats '/' in keys as groups: keep one list of "origin|type".
QStringList stored() { return QSettings().value("permissions/always").toStringList(); }

}  // namespace

Permissions* Permissions::instance() {
  static Permissions* p = new Permissions;
  return p;
}

bool Permissions::secureOrigin(const QUrl& origin) {
  if (origin.scheme() == "https") return true;
  const QString host = origin.host();
  return origin.scheme() == "http" &&
         (host == "localhost" || host.endsWith(".localhost") ||
          QHostAddress(host).isLoopback());
}

QString Permissions::describe(int type) {
  using T = QWebEnginePermission::PermissionType;
  switch (static_cast<T>(type)) {
    case T::MediaAudioCapture: return "use your microphone";
    case T::MediaVideoCapture: return "use your camera";
    case T::MediaAudioVideoCapture: return "use your camera and microphone";
    case T::DesktopVideoCapture:
    case T::DesktopAudioVideoCapture: return "share your screen";
    case T::Geolocation: return "know your location";
    case T::Notifications: return "show notifications";
    case T::ClipboardReadWrite: return "read and change your clipboard";
    case T::LocalFontsAccess: return "see your installed fonts";
    case T::MouseLock: return "lock your mouse pointer";
    default: return "use a device feature";
  }
}

bool Permissions::handle(QWebEnginePermission permission,
                         QWebEngineProfile* profile, QWidget* parent) {
  const bool offTheRecord = profile->isOffTheRecord();
  if (offTheRecord && private_profile_ != profile) {
    private_profile_ = profile;
    connect(profile, &QObject::destroyed, this, [this, profile] {
      if (private_profile_ != profile) return;
      session_[1].clear();
      granted_[1].clear();
      private_profile_ = nullptr;
    });
  }
  auto& session = session_[offTheRecord];
  auto& granted = granted_[offTheRecord];
  using T = QWebEnginePermission::PermissionType;
  const T type = permission.permissionType();
  // The engine would keep a "no" for the run; forget it, so the next time is
  // asked again and a later "yes" is possible.
  auto deny = [&permission] {
    permission.deny();
    permission.reset();
  };
  if (type == T::Unsupported || !secureOrigin(permission.origin())) {
    deny();
    return false;
  }
  const QString origin = originOf(permission.origin());
  const int t = static_cast<int>(type);
  const QString key = keyFor(origin, t);
  // Screen capture is asked every single time (the chooser follows).
  const bool screen =
      type == T::DesktopVideoCapture || type == T::DesktopAudioVideoCapture;
  if (!screen &&
      (session.contains(key) || (!offTheRecord && stored().contains(key)))) {
    permission.grant();
    granted[key].append(permission);
    return false;
  }
  const Answer answer = prompts::get().permission(
      parent, origin, describe(t), !screen, !screen && !offTheRecord);
  if (answer == Answer::Deny) {
    deny();
    return false;
  }
  if (!screen && answer == Answer::Session) session.insert(key, t);
  if (!screen && !offTheRecord && answer == Answer::Always) {
    QStringList list = stored();
    list << key;
    QSettings().setValue("permissions/always", list);
  }
  permission.grant();
  if (!screen) granted[key].append(permission);
  return screen || answer == Answer::Once;
}

QList<Permissions::Grant> Permissions::grants(bool offTheRecord) const {
  QList<Grant> out;
  if (!offTheRecord) {
    for (const QString& key : stored()) {
      out.append({key.section('|', 0, 0), key.section('|', 1).toInt(), true});
    }
  }
  const auto& session = session_[offTheRecord];
  for (auto it = session.begin(); it != session.end(); ++it) {
    out.append({it.key().section('|', 0, 0), it.value(), false});
  }
  return out;
}

void Permissions::revoke(const QString& origin, int type, bool offTheRecord) {
  const QString key = keyFor(origin, type);
  session_[offTheRecord].remove(key);
  if (!offTheRecord) {
    QStringList list = stored();
    list.removeAll(key);
    QSettings().setValue("permissions/always", list);
  }
  for (const auto& p : granted_[offTheRecord].take(key)) p.reset();
}
