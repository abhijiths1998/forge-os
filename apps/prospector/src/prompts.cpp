#include "prompts.h"

#include <QDesktopServices>
#include <QMessageBox>
#include <QPushButton>

#include "urls.h"

namespace prompts {
namespace {

Permissions::Answer askPermission(QWidget* parent, const QString& origin,
                                  const QString& what, bool offerSession,
                                  bool offerAlways) {
  QMessageBox box(QMessageBox::Question, "Permission",
                  QString("%1 wants to %2.").arg(origin, what), QMessageBox::NoButton,
                  parent);
  box.setTextFormat(Qt::PlainText);
  auto* deny = box.addButton("Deny", QMessageBox::RejectRole);
  auto* once = box.addButton("Allow once", QMessageBox::AcceptRole);
  auto* session =
      offerSession ? box.addButton("This session", QMessageBox::AcceptRole) : nullptr;
  auto* always =
      offerAlways ? box.addButton("Always", QMessageBox::AcceptRole) : nullptr;
  box.setDefaultButton(deny);
  box.setEscapeButton(deny);
  box.exec();
  const auto* hit = box.clickedButton();
  if (hit == once) return Permissions::Answer::Once;
  if (session && hit == session) return Permissions::Answer::Session;
  if (always && hit == always) return Permissions::Answer::Always;
  return Permissions::Answer::Deny;
}

bool confirm(QWidget* parent, const QString& title, const QString& text,
             const QString& yes) {
  QMessageBox box(QMessageBox::Warning, title, text, QMessageBox::NoButton, parent);
  box.setTextFormat(Qt::PlainText);
  auto* ok = box.addButton(yes, QMessageBox::AcceptRole);
  auto* no = box.addButton("Cancel", QMessageBox::RejectRole);
  box.setDefaultButton(no);
  box.setEscapeButton(no);
  box.exec();
  return box.clickedButton() == ok;
}

QString chooseScreen(QWidget* parent, const QString& origin) {
  QMessageBox box(QMessageBox::Question, "Share your screen",
                  QString("%1 wants to see your screen.").arg(origin),
                  QMessageBox::NoButton, parent);
  box.setTextFormat(Qt::PlainText);
  auto* cancel = box.addButton("Cancel", QMessageBox::RejectRole);
  auto* screen = box.addButton("A screen", QMessageBox::AcceptRole);
  auto* window = box.addButton("A window", QMessageBox::AcceptRole);
  box.setDefaultButton(cancel);
  box.setEscapeButton(cancel);
  box.exec();
  if (box.clickedButton() == screen) return "screen";
  if (box.clickedButton() == window) return "window";
  return {};
}

}  // namespace

QString externalText(const QString& origin, const QUrl& url) {
  // Frames ask too, and only the page's name is known: say so.
  const QString who = origin.isEmpty()
                          ? QString("A page")
                          : QString("A page on %1, or something embedded in it,").arg(origin);
  return QString("%1 wants to open this link in another program:\n\n%2")
      .arg(who, urls::displayUrl(url).left(300));
}

Table& get() {
  static Table table = {
      askPermission,
      [](QWidget* parent, const QString& origin, const QUrl& url) {
        return confirm(parent, "Open another program?", externalText(origin, url),
                       "Open");
      },
      [](const QUrl& url) { QDesktopServices::openUrl(url); },
      [](QWidget* parent, const QString& name, const QUrl& from) {
        return confirm(parent, "Keep this file?",
                       QString("%1 from %2 could run code or hide files that do. "
                               "Download it only if you trust the site.")
                           .arg(urls::visible(name), urls::displayHost(from.host())),
                       "Download");
      },
      chooseScreen,
  };
  return table;
}

}  // namespace prompts
