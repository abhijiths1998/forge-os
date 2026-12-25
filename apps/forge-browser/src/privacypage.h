// Privacy & security settings, including the permissions granted to sites.
#pragma once

#include <QDialog>

class App;
class QTreeWidget;

class PrivacyPage : public QDialog {
  Q_OBJECT
 public:
  PrivacyPage(App* app, QWidget* parent);

 private:
  void fillPermissions();

  bool private_ = false;  // a private window's grants
  QTreeWidget* grants_;
};
