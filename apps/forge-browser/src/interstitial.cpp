#include "interstitial.h"

#include <QEvent>
#include <QHBoxLayout>
#include <QIcon>
#include <QLabel>
#include <QPushButton>
#include <QVBoxLayout>

Interstitial::Interstitial(QWidget* view, const QString& title, const QString& text,
                           const QList<Action>& actions)
    : QFrame(view) {
  setObjectName("interstitial");
  setAutoFillBackground(true);

  auto* column = new QWidget;
  column->setMaximumWidth(560);
  auto* v = new QVBoxLayout(column);
  auto* icon = new QLabel;
  icon->setPixmap(QIcon::fromTheme("security-low").pixmap(48, 48));
  auto* heading = new QLabel(title);
  heading->setObjectName("interstitialTitle");
  QFont f = heading->font();
  f.setPointSizeF(f.pointSizeF() * 1.6);
  f.setBold(true);
  heading->setFont(f);
  auto* body = new QLabel(text);
  body->setObjectName("interstitialText");
  body->setTextFormat(Qt::PlainText);  // carries URLs
  body->setWordWrap(true);
  v->addStretch();
  v->addWidget(icon);
  v->addWidget(heading);
  v->addWidget(body);
  auto* row = new QHBoxLayout;
  for (const Action& action : actions) {
    auto* button = new QPushButton(action.text);
    connect(button, &QPushButton::clicked, this, action.run, Qt::QueuedConnection);
    row->addWidget(button);
  }
  row->addStretch();
  v->addLayout(row);
  v->addStretch();

  auto* center = new QHBoxLayout(this);
  center->addStretch();
  center->addWidget(column, 4);
  center->addStretch();

  view->installEventFilter(this);
  setGeometry(view->rect());
  show();
  raise();
}

bool Interstitial::eventFilter(QObject* watched, QEvent* event) {
  if (watched == parent() && event->type() == QEvent::Resize) {
    setGeometry(static_cast<QWidget*>(watched)->rect());
  }
  if (watched == parent() && event->type() == QEvent::ChildAdded) raise();
  return false;
}
