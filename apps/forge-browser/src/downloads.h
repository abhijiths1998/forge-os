// Downloads: safe names, a question before anything that can run, no silent
// overwrites, and the source recorded on the file.
#pragma once

#include <QString>
#include <QUrl>

class QWebEngineDownloadRequest;
class QWidget;

namespace downloads {

// A bare file name: no path, control or direction-override characters, or
// leading dot.
QString sanitize(const QString& name);
// Could opening it run something?
bool risky(const QString& name);
// `name`, or "name (1).ext"..., not yet on disk in `dir`.
QString freeName(const QString& dir, const QString& name);
void markOrigin(const QString& path, const QUrl& url);

// Accept (into the Downloads folder) or cancel a page's download.
bool handle(QWebEngineDownloadRequest* download, bool offTheRecord, QWidget* parent);

}  // namespace downloads
