#include "launch.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLocalSocket>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QUrl>

#include <algorithm>

#include <fcntl.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <unistd.h>

#include "urls.h"

#include "../../common/app_dir.hpp"

namespace launch {
namespace {

// The engine switches people really use (GPU, Wayland, scaling, logging to
// the terminal), and the ones Forge sets itself. Anything else is refused: a
// deny list would have to know every way to run a program, log keys or send
// traffic elsewhere, and keep up with them.
constexpr const char* kAllowed[] = {
    "enable-features", "disable-features",  // their values are checked too
    "ozone-platform", "ozone-platform-hint", "enable-wayland-ime",
    "wayland-text-input-version", "gtk-version",
    "disable-gpu", "disable-gpu-compositing", "disable-software-rasterizer",
    "enable-gpu-rasterization", "enable-zero-copy", "ignore-gpu-blocklist",
    "enable-native-gpu-memory-buffers", "disable-gpu-memory-buffer-video-frames",
    "enable-accelerated-video-decode", "disable-accelerated-video-decode",
    "enable-accelerated-video-encode", "disable-accelerated-2d-canvas",
    "use-gl", "use-angle", "use-vulkan", "enable-vulkan", "disable-vulkan",
    "render-node-override", "num-raster-threads", "disable-partial-raster",
    "disable-gpu-vsync", "disable-frame-rate-limit", "disable-dev-shm-usage",
    "force-device-scale-factor", "high-dpi-support", "force-dark-mode",
    "enable-smooth-scrolling", "disable-smooth-scrolling", "disable-pinch",
    "touch-events", "autoplay-policy", "password-store", "lang",
    "disable-webgl", "disable-webgl2", "disable-3d-apis", "enable-quic",
    "disable-quic", "enable-low-end-device-mode", "renderer-process-limit",
    "process-per-site", "disable-background-networking",
    "disable-background-timer-throttling", "disable-renderer-backgrounding",
    "disable-reading-from-canvas", "enable-logging", "log-level", "v",
    "disable-domain-reliability", "disable-breakpad",
    "disable-client-side-phishing-detection", "no-pings", "widevine-path",
};

// Forge's own options and Qt's harmless ones, on the command line only.
constexpr const char* kOwn[] = {
    "private", "allow-unsafe-flags", "help", "help-all", "h", "version",
    "platform", "style", "reverse",
};

// Features whose switching would weaken the sandbox or the web's own walls.
constexpr const char* kGuarded[] = {
    "sandbox", "isolat", "siteperprocess", "inprocess", "websecurity", "samesite",
    "cors", "privatenetwork", "localnetwork", "insecure", "mixedcontent",
    "certificate", "https", "partition", "debug", "devtools", "safebrowsing",
    "opaqueresponse",
};

QStringList widevinePaths() {
  const QString tail = "WidevineCdm/_platform_specific/linux_x64/libwidevinecdm.so";
  return {"/usr/lib/chromium/" + tail, "/opt/google/chrome/" + tail,
          QDir::homePath() + "/.local/lib/" + tail};
}

// Is this one switch harmless?
bool allowed(const QString& word, bool commandLine) {
  if (!word.startsWith('-')) return false;
  const QString body = word.mid(word.startsWith("--") ? 2 : 1);
  const QString name = body.section('=', 0, 0).toLower();
  const QString value = body.section('=', 1);
  bool known = std::any_of(std::begin(kAllowed), std::end(kAllowed),
                           [&](const char* a) { return name == a; });
  if (!known && commandLine) {
    known = std::any_of(std::begin(kOwn), std::end(kOwn),
                        [&](const char* a) { return name == a; });
  }
  if (!known) return false;
  if (name == "enable-features" || name == "disable-features") {
    for (const QString& raw : value.split(',', Qt::SkipEmptyParts)) {
      const QString feat = raw.trimmed().toLower();
      if (name == "enable-features" &&
          (feat == "strictoriginisolation" ||
           feat == "blockinsecureprivatenetworkrequests")) {
        continue;
      }
      if (std::any_of(std::begin(kGuarded), std::end(kGuarded),
                      [&](const char* g) { return feat.contains(g); })) {
        return false;
      }
    }
    return true;
  }
  // A library the engine loads: only from where Widevine lives.
  if (name == "widevine-path") return widevinePaths().contains(value);
  return true;
}

}  // namespace

QString ProfileLock::path() {
  return QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) + "/profile.lock";
}

ProfileLock::~ProfileLock() {
  if (fd_ >= 0) ::close(fd_);
}

bool ProfileLock::tryLock() {
  if (fd_ >= 0) return true;
  QDir().mkpath(QFileInfo(path()).path());
  const int fd = ::open(QFile::encodeName(path()).constData(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (fd < 0) return false;
  if (::flock(fd, LOCK_EX | LOCK_NB) != 0) {
    ::close(fd);
    return false;
  }
  fd_ = fd;
  return true;
}

QString unsafeRequest(const QStringList& args) {
  if (args.contains("--allow-unsafe-flags")) return {};
  // Qt hands the engine the command line too, and after --webEngineArgs (or
  // --) every word of it.
  bool raw = false;
  for (const QString& arg : args) {
    if (arg == "--" || arg.compare("--webEngineArgs", Qt::CaseInsensitive) == 0) {
      if (arg != "--") return arg;
      raw = true;
    } else if (arg.startsWith('-') && arg.size() > 1) {
      if (raw || !allowed(arg, true)) return arg;
    }
  }
  // Quotes would make our reading of the words and the engine's differ; none
  // of the allowed switches needs them.
  const QString env = qEnvironmentVariable("QTWEBENGINE_CHROMIUM_FLAGS");
  if (env.contains('"') || env.contains('\'')) return "QTWEBENGINE_CHROMIUM_FLAGS (quotes)";
  static const QRegularExpression spaces("\\s+");
  for (const QString& word : env.split(spaces, Qt::SkipEmptyParts)) {
    if (!allowed(word, false)) return word;
  }
  for (const char* name : {"QTWEBENGINE_DISABLE_SANDBOX", "QTWEBENGINE_REMOTE_DEBUGGING",
                           "QTWEBENGINEPROCESS_PATH"}) {
    if (!qEnvironmentVariableIsEmpty(name)) return name;
  }
  return {};
}

void setChromiumFlags() {
  // The engine would write every TLS session's keys to this file.
  qunsetenv("SSLKEYLOGFILE");
  QByteArray flags = qgetenv("QTWEBENGINE_CHROMIUM_FLAGS");
  if (!flags.isEmpty()) flags += ' ';
  flags +=
      "--disable-features=BrowsingTopics,InterestGroupStorage,Fledge,"
      "AttributionReporting,SharedStorageAPI,OptimizationHints,MediaRouter,"
      "NetworkPrediction,PrefetchPrivacyChanges,Translate,"
      "AutofillServerCommunication"
      " --enable-features=StrictOriginIsolation,BlockInsecurePrivateNetworkRequests"
      " --disable-domain-reliability --disable-background-networking"
      " --disable-breakpad --disable-client-side-phishing-detection --no-pings";
  qputenv("QTWEBENGINE_CHROMIUM_FLAGS", flags);
}

// Widevine (Netflix, Spotify, Prime Video): Arch's chromium-widevine puts
// the CDM in /usr/lib/chromium, which Qt WebEngine doesn't search on its
// own (only Chrome's paths and ~/.config/{chromium,google-chrome}), so
// point it at the first CDM found: chromium-widevine's, Google Chrome's,
// or one a user dropped in ~/.local/lib.
void useSystemWidevine() {
  QByteArray flags = qgetenv("QTWEBENGINE_CHROMIUM_FLAGS");
  if (flags.contains("--widevine-path")) return;
  for (const QString& cdm : widevinePaths()) {
    if (!QFile::exists(cdm)) continue;
    if (!flags.isEmpty()) flags += ' ';
    flags += "--widevine-path=" + QFile::encodeName(cdm);
    qputenv("QTWEBENGINE_CHROMIUM_FLAGS", flags);
    return;
  }
}

QString sandboxStatus(qint64 pid) {
  QFile status(QString("/proc/%1/status").arg(pid));
  if (pid <= 0 || !status.open(QIODevice::ReadOnly)) return "unknown (no renderer)";
  const bool seccomp = status.readAll().contains("Seccomp:\t2");
  const QString theirs = QFileInfo(QString("/proc/%1/ns/user").arg(pid)).symLinkTarget();
  const QString ours = QFileInfo("/proc/self/ns/user").symLinkTarget();
  // An unreadable link also means the kernel is keeping us out.
  const bool ns = theirs.isEmpty() || theirs != ours;
  if (!seccomp) return "NOT sandboxed";
  return ns ? "sandboxed (seccomp, own user namespace)" : "sandboxed (seccomp)";
}

QString profileName() {
  const auto base = [](QStandardPaths::StandardLocation where) {
    return std::filesystem::path(
        QFile::encodeName(QStandardPaths::writableLocation(where) + "/forgeos").toStdString());
  };
  const auto data = base(QStandardPaths::GenericDataLocation);
  const auto config = base(QStandardPaths::GenericConfigLocation);
  const auto there = [&](const std::string& name) {
    return forge::present(data / name) || forge::present(config / (name + ".conf"));
  };
  return !there("prospector") && there("forge-browser") ? "forge-browser" : "prospector";
}

QString socketPath() {
  QString run = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation);
  // Not a folder others can write to, or they could be there first and be
  // sent the addresses meant for the browser. Qt's own fallback is under /tmp.
  if (run.isEmpty() || run.startsWith(QDir::tempPath() + "/runtime-")) {
    run = QDir::homePath() + "/.cache/forgeos";
    QDir().mkpath(run);
  }
  // The name it has always had, so that an old and a new browser running at
  // the same time still find each other.
  return run + QString("/forge-browser-%1").arg(getuid());
}

bool ownPeer(qintptr socket) {
  ucred peer{};
  socklen_t size = sizeof peer;
  return getsockopt(static_cast<int>(socket), SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0 &&
         peer.uid == getuid();
}

bool wantsPrivate(const QByteArray& message) {
  return message == "private" || message.startsWith("private\n");
}

bool forwardToRunning(const QStringList& urls, bool isPrivate) {
  QLocalSocket socket;
  socket.connectToServer(socketPath());
  if (!socket.waitForConnected(300)) return false;
  // Another user listening there gets nothing.
  if (!ownPeer(socket.socketDescriptor())) return false;
  QStringList lines = urls.isEmpty() ? QStringList{""} : urls;
  if (isPrivate) lines.prepend("private");
  socket.write(lines.join('\n').toUtf8());
  socket.waitForBytesWritten(1000);
  socket.disconnectFromServer();
  return true;
}

QStringList acceptedUrls(const QByteArray& message) {
  QStringList out;
  for (const QString& line :
       QString::fromUtf8(message.left(65536)).split('\n', Qt::SkipEmptyParts)) {
    const QUrl url(line, QUrl::TolerantMode);
    if (urls::allowedExternally(url) && out.size() < 50) out << url.toString();
  }
  return out;
}

}  // namespace launch
