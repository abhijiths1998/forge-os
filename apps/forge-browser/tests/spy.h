// Stands in for the desktop's handler of a URL scheme.
#pragma once

#include <QObject>
#include <QUrl>

class Spy : public QObject {
  Q_OBJECT
 public:
  int count = 0;
 public slots:
  void open(const QUrl&) { count++; }
};
