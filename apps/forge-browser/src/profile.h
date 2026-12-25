// How every profile (the saved one and the private one) is locked down.
#pragma once

#include <QString>

class App;
class QWebEngineProfile;

void configureProfile(QWebEngineProfile* profile, App* app);
// (Re)installs the fingerprinting and Global Privacy Control scripts.
void installPrivacyScripts(QWebEngineProfile* profile, const QString& secret);
