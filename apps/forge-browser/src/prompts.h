// Every question a page can cause. Kept in one table so tests can answer them.
#pragma once

#include <QModelIndex>
#include <QString>
#include <QUrl>

#include <functional>

#include "permissions.h"

class QWidget;
class QWebEngineDesktopMediaRequest;

namespace prompts {

struct Table {
  std::function<Permissions::Answer(QWidget*, const QString& origin,
                                    const QString& what, bool offerSession,
                                    bool offerAlways)>
      permission;
  // A link to another program (mailto:, magnet:...).
  std::function<bool(QWidget*, const QString& origin, const QUrl& url)> external;
  std::function<void(const QUrl& url)> openExternal;
  // A download that could run code.
  std::function<bool(QWidget*, const QString& name, const QUrl& from)> download;
  // Pick a screen or window, or cancel.
  std::function<void(QWidget*, const QString& origin,
                     const QWebEngineDesktopMediaRequest& request)>
      screen;
};

Table& get();

// What the "open another program?" question says.
QString externalText(const QString& origin, const QUrl& url);

}  // namespace prompts
