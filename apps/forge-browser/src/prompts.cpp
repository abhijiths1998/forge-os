#include "prompts.h"

#include <QAbstractListModel>
#include <QDesktopServices>
#include <QDialog>
#include <QDialogButtonBox>
#include <QLabel>
#include <QListWidget>
#include <QMessageBox>
#include <QPushButton>
#include <QVBoxLayout>
#include <QWebEngineDesktopMediaRequest>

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

void chooseScreen(QWidget* parent, const QString& origin,
                  const QWebEngineDesktopMediaRequest& request) {
  QDialog dialog(parent);
  dialog.setWindowTitle("Share your screen");
  auto* layout = new QVBoxLayout(&dialog);
  auto* label = new QLabel(QString("%1 wants to see your screen.").arg(origin));
  label->setTextFormat(Qt::PlainText);
  layout->addWidget(label);
  auto* list = new QListWidget;
  layout->addWidget(list);
  QList<std::pair<bool, QModelIndex>> entries;
  for (const bool window : {false, true}) {
    const QAbstractListModel* model =
        window ? request.windowsModel() : request.screensModel();
    for (int i = 0; model && i < model->rowCount(); i++) {
      const QModelIndex index = model->index(i);
      list->addItem((window ? "Window: " : "Screen: ") + index.data().toString());
      entries.append({window, index});
    }
  }
  auto* buttons = new QDialogButtonBox(QDialogButtonBox::Cancel);
  auto* share = buttons->addButton("Share", QDialogButtonBox::AcceptRole);
  share->setEnabled(false);
  layout->addWidget(buttons);
  QObject::connect(list, &QListWidget::currentRowChanged, share,
                   [share](int row) { share->setEnabled(row >= 0); });
  QObject::connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
  QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
  if (dialog.exec() == QDialog::Accepted && list->currentRow() >= 0) {
    const auto& [window, index] = entries[list->currentRow()];
    window ? request.selectWindow(index) : request.selectScreen(index);
  } else {
    request.cancel();
  }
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
