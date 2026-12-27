// Forge Browser: Forge OS's web browser. Qt WebEngine (Chromium) with
// built-in ad and tracker blocking; Qt Widgets, themed by forge-theme-sync's
// Forge Glass palette (qt6ct) like every Qt app on the desktop.
//
// One process per user: `forge-browser URL...` from another app (or the
// launcher) hands its URLs to the running browser over a local socket and
// exits, and they open as tabs.
#include <QApplication>
#include <QCommandLineParser>
#include <QDir>
#include <QElapsedTimer>
#include <QSettings>
#include <QThread>

#include <cstdio>

#include <sys/resource.h>

#include "app.h"
#include "browserwindow.h"
#include "launch.h"
#include "newtab.h"
#include "policy.h"

namespace {

// Memory holds the cookies and their key: leave none of it in a crash dump.
// Both settings pass to the engine's processes. (Not PR_SET_DUMPABLE: the
// desktop portals, so screen sharing, refuse a process that sets it.)
void noCoreDumps() {
  const rlimit none{0, 0};
  setrlimit(RLIMIT_CORE, &none);
  // For a dump handler that ignores the limit: map no memory into it.
  if (FILE* f = std::fopen("/proc/self/coredump_filter", "w")) {
    std::fputs("0", f);
    std::fclose(f);
  }
}

int browse(QApplication& app, launch::ProfileLock& lock) {
  QCommandLineParser cli;
  cli.setApplicationDescription("Forge OS web browser");
  cli.addHelpOption();
  cli.addOption({"private", "Open in a private window"});
  cli.addOption({"allow-unsafe-flags", "For development: allow engine switches "
                                       "that weaken security"});
  cli.addPositionalArgument("urls", "Pages to open", "[url...]");
  cli.process(app);
  QStringList urls;
  for (const QString& arg : cli.positionalArguments()) {
    urls << BrowserWindow::fromUserInput(arg).toString();
  }
  urls = launch::acceptedUrls(urls.join('\n').toUtf8());
  const bool isPrivate = cli.isSet("private");
  // One process: two would write the same profile.
  // The lock settles who that is when two start together.
  QElapsedTimer waited;
  waited.start();
  for (;;) {
    const bool mine = lock.tryLock();
    if (launch::forwardToRunning(urls, isPrivate)) return 0;
    if (mine) break;
    // The holder isn't listening yet, or is just closing.
    if (waited.elapsed() > 15000) {
      std::fprintf(stderr,
                   "forge-browser: another browser is using this profile and does not "
                   "answer.\n");
      return 1;
    }
    QThread::msleep(50);
  }

  App browser(nullptr, &lock);
  browser.serve();
  // First window: the URLs asked for, else the tabs from last time.
  QStringList pages = urls;
  if (pages.isEmpty() && !isPrivate) {
    pages = launch::acceptedUrls(
        QSettings().value("session/tabs").toStringList().join('\n').toUtf8());
  }
  browser.openWindow(pages, isPrivate);
  return app.exec();
}

}  // namespace

int main(int argc, char* argv[]) {
  noCoreDumps();
  QStringList raw;
  for (int i = 1; i < argc; i++) raw << QString::fromLocal8Bit(argv[i]);
  if (const QString bad = launch::unsafeRequest(raw); !bad.isEmpty()) {
    std::fprintf(stderr,
                 "forge-browser: refusing to start: %s is not a switch known to "
                 "keep the browser secure (developers: --allow-unsafe-flags).\n",
                 qPrintable(bad));
    return 2;
  }
  launch::useSystemWidevine();
  launch::setChromiumFlags();
  ForgeScheme::registerScheme();
  QApplication::setOrganizationName("forgeos");
  QApplication::setApplicationName("forge-browser");
  QApplication::setApplicationDisplayName("Forge Browser");
  QApplication::setDesktopFileName("org.forgeos.browser");
  // In its own scope: the engine has stopped writing once the application is
  // gone, and only then can a clear-on-exit leave nothing behind.
  int code = 0;
  QString storage, cache;
  // Outlives the clear-on-exit removal below.
  launch::ProfileLock lock;
  {
    QApplication app(argc, argv);
    code = browse(app, lock);
    if (Policy::instance()->get(Policy::ClearOnExit)) {
      storage = App::storageDir();
      cache = App::cacheDir();
    }
  }
  if (!storage.isEmpty() && lock.held()) {
    QDir(storage).removeRecursively();
    QDir(cache).removeRecursively();
  }
  return code;
}
