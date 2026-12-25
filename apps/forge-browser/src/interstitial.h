// The warning that covers a tab (certificate errors, HTTPS failures,
// malicious sites). A native widget, so no page can reach or imitate its
// buttons, and it follows the desktop's colours.
#pragma once

#include <QFrame>
#include <QList>

#include <functional>

class Interstitial : public QFrame {
  Q_OBJECT
 public:
  struct Action {
    QString text;
    std::function<void()> run;
  };

  // Covers `view` until hidden or deleted.
  Interstitial(QWidget* view, const QString& title, const QString& text,
               const QList<Action>& actions);

 protected:
  bool eventFilter(QObject* watched, QEvent* event) override;
};
