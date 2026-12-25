#include "privacypage.h"

#include <QCheckBox>
#include <QComboBox>
#include <QDialogButtonBox>
#include <QHeaderView>
#include <QLabel>
#include <QLineEdit>
#include <QMessageBox>
#include <QPushButton>
#include <QTreeWidget>
#include <QVBoxLayout>

#include "adblock.h"
#include "app.h"
#include "browserwindow.h"
#include "permissions.h"
#include "policy.h"
#include "safety.h"

PrivacyPage::PrivacyPage(App* app, QWidget* parent) : QDialog(parent) {
  auto* window = qobject_cast<BrowserWindow*>(parent);
  private_ = window && window->isPrivate();
  setWindowTitle("Privacy & security");
  resize(560, 620);
  auto* layout = new QVBoxLayout(this);
  Policy* policy = Policy::instance();

  const std::pair<Policy::Setting, const char*> boxes[] = {
      {Policy::HttpsOnly, "Upgrade to HTTPS, and warn when a site has none"},
      {Policy::BlockThirdPartyCookies, "Block third-party cookies"},
      {Policy::Fingerprint, "Make fingerprinting harder (can break some sites)"},
      {Policy::StripTracking, "Remove tracking parameters from links"},
      {Policy::SendGpc, "Ask sites not to sell or share my data (GPC)"},
      {Policy::BlockMalicious, "Block known malware and phishing sites"},
      {Policy::ClearOnExit, "Clear history, cookies and cache on exit"},
  };
  for (const auto& [setting, label] : boxes) {
    auto* box = new QCheckBox(label);
    box->setObjectName(QString("setting%1").arg(setting));
    box->setChecked(policy->get(setting));
    connect(box, &QCheckBox::toggled, this,
            [policy, setting = setting](bool on) { policy->set(setting, on); });
    layout->addWidget(box);
  }
  auto* lists = new QLabel(
      QString("Malicious-site list: %1 hosts, updated %2. Downloaded lists, not "
              "Google Safe Browsing.")
          .arg(app->safety()->size())
          .arg(app->safety()->lastUpdated().isEmpty() ? "never"
                                                      : app->safety()->lastUpdated()));
  lists->setWordWrap(true);
  layout->addWidget(lists);

  layout->addWidget(new QLabel("Secure DNS (encrypted lookups)"));
  auto* mode = new QComboBox;
  mode->addItem("System resolver (default)", "system");
  mode->addItem("This DNS-over-HTTPS server, system resolver if it fails", "fallback");
  mode->addItem("Only this DNS-over-HTTPS server", "custom");
  mode->setCurrentIndex(mode->findData(policy->dnsMode()));
  auto* templ = new QLineEdit(policy->dnsTemplate());
  templ->setPlaceholderText("https://dns.example/dns-query{?dns}");
  templ->setEnabled(policy->dnsMode() != "system");
  layout->addWidget(mode);
  layout->addWidget(templ);
  auto apply = [this, policy, mode, templ] {
    const QString m = mode->currentData().toString();
    templ->setEnabled(m != "system");
    if (m != "system" && templ->text().isEmpty()) return;
    if (!policy->setDns(m, templ->text().trimmed())) {
      QMessageBox::warning(this, "Secure DNS", "That is not a valid https:// server.");
    }
  };
  connect(mode, &QComboBox::currentIndexChanged, this, apply);
  connect(templ, &QLineEdit::editingFinished, this, apply);

  layout->addWidget(new QLabel("Permissions you have given sites"));
  grants_ = new QTreeWidget;
  grants_->setObjectName("grants");
  grants_->setHeaderLabels({"Site", "May", "For"});
  grants_->setRootIsDecorated(false);
  grants_->header()->setSectionResizeMode(0, QHeaderView::Stretch);
  layout->addWidget(grants_, 1);
  auto* revoke = new QPushButton("Revoke selected");
  revoke->setObjectName("revoke");
  connect(revoke, &QPushButton::clicked, this, [this] {
    if (auto* item = grants_->currentItem()) {
      Permissions::instance()->revoke(item->text(0), item->data(0, Qt::UserRole).toInt(),
                                      private_);
      fillPermissions();
    }
  });
  layout->addWidget(revoke, 0, Qt::AlignLeft);
  fillPermissions();

  auto* buttons = new QDialogButtonBox(QDialogButtonBox::Close);
  auto* clear = buttons->addButton("Clear browsing data now", QDialogButtonBox::ResetRole);
  connect(clear, &QPushButton::clicked, this, [this, app] {
    if (QMessageBox::question(this, "Clear data",
                              "Clear browsing history, cookies and cache?") ==
        QMessageBox::Yes) {
      app->clearData();
    }
  });
  connect(buttons, &QDialogButtonBox::rejected, this, &QDialog::close);
  layout->addWidget(buttons);
}

void PrivacyPage::fillPermissions() {
  grants_->clear();
  for (const auto& g : Permissions::instance()->grants(private_)) {
    auto* item = new QTreeWidgetItem(
        grants_, {g.origin, Permissions::describe(g.type),
                  g.always ? "always" : "this session"});
    item->setData(0, Qt::UserRole, g.type);
  }
}
