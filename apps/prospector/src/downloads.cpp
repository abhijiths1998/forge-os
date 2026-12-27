#include "downloads.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QSet>
#include <QStandardPaths>
#include <QStringList>
#include <QWebEngineDownloadRequest>

#include <sys/xattr.h>

#include "prompts.h"
#include "urls.h"

namespace downloads {
namespace {

// Names taken by downloads still being written.
QSet<QString>& reserved() {
  static QSet<QString> paths;
  return paths;
}

}  // namespace

QString sanitize(const QString& name) {
  QString base = name;
  base.replace('\\', '/');
  base = base.section('/', -1);
  QString out;
  // By code point: the invisible "tag" characters lie beyond one UTF-16 unit.
  for (const char32_t cp : base.toStdU32String()) {
    const QString c = QString::fromUcs4(&cp, 1);
    const QString shown = urls::visible(c);
    if (shown != c) {
      // Odd spaces become spaces; what can't be seen is dropped.
      if (QChar::category(cp) == QChar::Separator_Space) out += ' ';
      continue;
    }
    out += QString("<>:\"|?*").contains(c) ? QString("_") : c;
  }
  // A run of spaces would push the real extension out of sight.
  static const QRegularExpression spaces(" {2,}");
  out = out.replace(spaces, " ").trimmed();
  while (out.startsWith('.') || out.startsWith(' ')) out.remove(0, 1);
  while (out.endsWith('.') || out.endsWith(' ')) out.chop(1);
  static const QRegularExpression spacedDot(" +\\.(?=[^. ]*$)");
  out.replace(spacedDot, ".");
  // File systems cap a name at 255 bytes; keep the extension.
  const QString ext = out.contains('.') ? "." + out.section('.', -1).left(20) : QString();
  while (out.toUtf8().size() > 200) {
    const qsizetype at = out.size() - ext.size() - 1;
    const bool pair = at > 0 && out[at].isLowSurrogate();
    out.remove(pair ? at - 1 : at, pair ? 2 : 1);
  }
  return out.isEmpty() ? QString("download") : out;
}

bool risky(const QString& name) {
  static const QStringList types = {
      "exe", "msi", "bat", "cmd", "com", "scr", "ps1", "vbs", "js", "jar", "jse",
      "wsf", "hta", "reg", "lnk", "dll", "sh", "bash", "zsh", "fish", "run",
      "bin", "appimage", "deb", "rpm", "apk", "dmg", "pkg", "flatpak",
      "flatpakref", "flatpakrepo", "snap", "desktop",
      // And the rest of what Chromium calls dangerous on Linux.
      "pyc", "pyo", "pyd", "pyw", "pyz", "pyzw", "jnlp", "class", "csh", "ksh", "tcsh",
      "command", "out", "xpi", "crx", "msix", "msixbundle", "appx", "appxbundle", "efi",
      "cpio", "ar", "lzma", "lz4", "lzh", "tbz", "tbz2", "tzst", "service", "py", "pl", "rb", "php",
      "elf", "so", "ko", "iso", "img", "zip", "rar", "7z", "tar", "gz", "tgz",
      "xz", "txz", "bz2", "zst", "cab", "docm", "dotm", "xlsm", "pptm"};
  return types.contains(name.section('.', -1).toLower()) || !name.contains('.');
}

QString freeName(const QString& dir, const QString& name) {
  const qsizetype dot = name.lastIndexOf('.');
  const QString stem = dot > 0 ? name.left(dot) : name;
  const QString ext = dot > 0 ? name.mid(dot) : QString();
  QString candidate = name;
  for (int i = 1;; i++) {
    const QString path = dir + "/" + candidate;
    // isSymLink too: a dangling link would be written through.
    if (!QFileInfo::exists(path) && !QFileInfo(path).isSymLink() &&
        !reserved().contains(path)) {
      return candidate;
    }
    candidate = QString("%1 (%2)%3").arg(stem).arg(i).arg(ext);
  }
}

void markOrigin(const QString& path, const QUrl& url) {
  if (url.scheme() != "http" && url.scheme() != "https") return;
  const QByteArray value = url.adjusted(QUrl::RemoveUserInfo).toEncoded();
  setxattr(QFile::encodeName(path).constData(), "user.xdg.origin.url",
           value.constData(), value.size(), 0);
}

bool handle(QWebEngineDownloadRequest* download, bool offTheRecord,
            QWidget* parent) {
  if (download->isSavePageDownload()) {
    download->accept();
    return true;
  }
  const QString dir =
      QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
  QDir().mkpath(dir);
  const QString name = sanitize(download->suggestedFileName());
  const QUrl url = download->url();
  if (risky(name) && !prompts::get().download(parent, name, url)) {
    download->cancel();
    return false;
  }
  const QString free = freeName(dir, name);
  const QString path = dir + "/" + free;
  reserved().insert(path);
  download->setDownloadDirectory(dir);
  download->setDownloadFileName(free);
  QObject::connect(download, &QWebEngineDownloadRequest::isFinishedChanged, download,
                   [download, path, url, offTheRecord] {
                     reserved().remove(path);
                     if (!offTheRecord &&
                         download->state() == QWebEngineDownloadRequest::DownloadCompleted) {
                       markOrigin(path, url);
                     }
                   });
  download->accept();
  return true;
}

}  // namespace downloads
