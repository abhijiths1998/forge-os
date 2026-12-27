// URL rules shared by the address bar, the interceptor and the IPC socket.
#pragma once

#include <QString>
#include <QUrl>

namespace urls {

// eTLD+1 by the public suffix list (libpsl); the host itself for IPs and
// single labels.
QString registrableDomain(const QString& host);

// Hosts HTTPS-only leaves alone: localhost, private/link-local addresses and
// names that only exist on a LAN (they rarely have certificates).
bool isLocalHost(const QString& host);

// `url` without click-tracking query parameters (utm_*, fbclid, gclid...).
QUrl stripTracking(const QUrl& url);

// `text` with what can't be seen (bidi overrides, zero-width and other
// controls, odd spaces) percent-encoded, so it can't reorder or hide what's
// around it.
QString visible(const QString& text);
// `text` from the web as a tooltip that shows it as written: Qt would read
// markup in a plain one.
QString tooltip(const QString& text);

// The host as the address bar shows it: Unicode only if it can't be mistaken
// for another name, else punycode (xn--...).
QString displayHost(const QString& host);
QString displayUrl(const QUrl& url);

// May another program (command line, the IPC socket) open this?
bool allowedExternally(const QUrl& url);

}  // namespace urls
