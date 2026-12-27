// Process start: refusing to run unsandboxed, Widevine, extra switches and
// the single-instance socket.
#pragma once

#include <QByteArray>
#include <QString>
#include <QStringList>

namespace launch {

// Held by the one browser that may write this profile. An flock: the kernel
// lets it go when the process dies, however it dies.
class ProfileLock {
 public:
  ProfileLock() = default;
  ~ProfileLock();
  ProfileLock(const ProfileLock&) = delete;
  ProfileLock& operator=(const ProfileLock&) = delete;
  // True if held (now or already).
  bool tryLock();
  bool held() const { return fd_ >= 0; }
  static QString path();

 private:
  int fd_ = -1;
};

// What in the arguments or environment would weaken the engine's security,
// or empty. --allow-unsafe-flags (developers only) skips this.
QString unsafeRequest(const QStringList& args);
// Switches that turn off the ad-interest APIs, and Widevine's path. Must run
// before WebEngine starts.
void setChromiumFlags();
void useSystemWidevine();
// "sandboxed (seccomp, own user namespace)" or "NOT sandboxed", from /proc.
QString sandboxStatus(qint64 rendererPid);

// The name the profile is kept under, which Qt turns into the data, settings
// and cache folders (forgeos/<name>): "forge-browser" where a profile from
// before 2.0 is there and no new one is. Nothing is moved.
QString profileName();

QString socketPath();
// Is the other end of this local socket run by the same user?
bool ownPeer(qintptr socket);
// Hands URLs to the running browser ("" opens a window). False: none running.
bool forwardToRunning(const QStringList& urls, bool isPrivate = false);
// The message asks for a private window.
bool wantsPrivate(const QByteArray& message);
// The URLs another program sent, keeping only ones it may open.
QStringList acceptedUrls(const QByteArray& message);

}  // namespace launch
