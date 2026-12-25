// Forge's title bars on KWin. The colours and corners come from
// ~/.config/forge/theme.json, the title height and overrides from forge.toml
// (forge-kwin writes them to forgedecorationrc in KWin's config folder). Both
// are watched (inotify), so a change repaints every window at once; nothing
// polls.

#include <KDecoration3/DecoratedWindow>
#include <KDecoration3/Decoration>
#include <KDecoration3/DecorationButton>
#include <KDecoration3/DecorationButtonGroup>
#include <KDecoration3/DecorationSettings>
#include <KDecoration3/DecorationShadow>
#include <KPluginFactory>

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFileSystemWatcher>
#include <QFontMetricsF>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <QPainterPath>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTimer>

namespace forge
{

struct Look {
    bool dark = true;
    QColor accent = QColor(0x7F, 0x8E, 0xF5);
    qreal radius = 14;
    int titleHeight = 34;
    bool shadows = true;
    bool operator==(const Look &) const = default;
};

static QColor mix(const QColor &a, const QColor &b, qreal t)
{
    return QColor::fromRgbF(a.redF() + (b.redF() - a.redF()) * t,
                            a.greenF() + (b.greenF() - a.greenF()) * t,
                            a.blueF() + (b.blueF() - a.blueF()) * t);
}

// One per KWin, shared by every window's decoration.
class Theme : public QObject
{
    Q_OBJECT
public:
    static Theme *instance()
    {
        static Theme *theme = new Theme(QCoreApplication::instance());
        return theme;
    }
    const Look &look() const { return m_look; }

Q_SIGNALS:
    void changed();

private:
    explicit Theme(QObject *parent)
        : QObject(parent)
    {
        m_rc = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) + QStringLiteral("/forgedecorationrc");
        m_reload.setSingleShot(true);
        m_reload.setInterval(20);
        connect(&m_reload, &QTimer::timeout, this, &Theme::load);
        connect(&m_watcher, &QFileSystemWatcher::fileChanged, this, [this] { m_reload.start(); });
        connect(&m_watcher, &QFileSystemWatcher::directoryChanged, this, [this] { m_reload.start(); });
        load();
    }

    // Files are replaced by renaming over them, which drops a file watch: the
    // folders catch that, and the files are re-added.
    void watch(const QString &file)
    {
        const QString dir = QFileInfo(file).absolutePath();
        if (QFileInfo::exists(dir) && !m_watcher.directories().contains(dir)) {
            m_watcher.addPath(dir);
        }
        if (QFileInfo::exists(file) && !m_watcher.files().contains(file)) {
            m_watcher.addPath(file);
        }
    }

    static QHash<QString, QString> readRc(const QString &path)
    {
        QHash<QString, QString> values;
        QFile f(path);
        if (!f.open(QIODevice::ReadOnly)) {
            return values;
        }
        const QStringList lines = QString::fromUtf8(f.readAll()).split(u'\n');
        for (const QString &line : lines) {
            const qsizetype eq = line.indexOf(u'=');
            if (eq > 0) {
                values.insert(line.left(eq).trimmed(), line.mid(eq + 1).trimmed());
            }
        }
        return values;
    }

    void load()
    {
        const auto rc = readRc(m_rc);
        QString themeFile = rc.value(QStringLiteral("ThemeFile"));
        if (themeFile.isEmpty()) {
            themeFile = QDir::homePath() + QStringLiteral("/.config/forge/theme.json");
        }
        watch(m_rc);
        watch(themeFile);

        Look look;
        look.titleHeight = std::clamp(rc.value(QStringLiteral("TitleHeight"), QStringLiteral("34")).toInt(), 20, 80);
        look.shadows = rc.value(QStringLiteral("Shadows")) != u"false";
        QString accent;
        if (rc.value(QStringLiteral("FollowTheme")) == u"false") {
            look.dark = rc.value(QStringLiteral("Dark")) != u"false";
            accent = rc.value(QStringLiteral("Accent"));
            look.radius = rc.value(QStringLiteral("CornerRadius"), QStringLiteral("14")).toDouble();
        } else {
            QFile f(themeFile);
            QJsonObject json;
            if (f.open(QIODevice::ReadOnly)) {
                const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
                if (!doc.isObject()) {
                    return; // half written: the next event brings the rest
                }
                json = doc.object();
            }
            look.dark = json.value(QLatin1String("dark")).toBool(true);
            accent = json.value(QLatin1String("accent")).toString();
            look.radius = json.value(QLatin1String("cornerRadius")).toDouble(14);
        }
        if (accent.startsWith(u'#')) {
            accent.remove(0, 1);
        }
        if (accent.size() == 6 && QColor::isValidColorName(u'#' + accent)) {
            look.accent = QColor::fromString(u'#' + accent);
        }
        look.radius = rc.value(QStringLiteral("RoundedCorners")) == u"false" ? 0 : std::clamp(look.radius, 0.0, 32.0);

        const bool differs = !(look == m_look);
        m_look = look;
        report();
        if (differs) {
            Q_EMIT changed();
        }
    }

    // What the title bars show now, for forge-theme-sync --check.
    void report() const
    {
        const QString runtime = qEnvironmentVariable("XDG_RUNTIME_DIR");
        if (runtime.isEmpty()) {
            return;
        }
        QDir().mkpath(runtime + QStringLiteral("/forge"));
        QSaveFile f(runtime + QStringLiteral("/forge/decoration.json"));
        if (!f.open(QIODevice::WriteOnly)) {
            return;
        }
        f.write(QJsonDocument(QJsonObject{{QStringLiteral("dark"), m_look.dark},
                                          {QStringLiteral("accent"), m_look.accent.name().toUpper()},
                                          {QStringLiteral("cornerRadius"), m_look.radius},
                                          {QStringLiteral("titleHeight"), m_look.titleHeight}})
                    .toJson(QJsonDocument::Compact));
        f.commit();
    }

    QString m_rc;
    QFileSystemWatcher m_watcher;
    QTimer m_reload;
    Look m_look;
};

// Forge Glass's surfaces (forge-theme-sync's palette()), the active title bar
// tinted with the accent.
struct Colours {
    QColor bar, text, line, hover;
    Colours(const Look &look, bool active)
    {
        const QColor header(look.dark ? QColor(0x22, 0x25, 0x3A) : QColor(0xEC, 0xEE, 0xF8));
        const QColor window(look.dark ? QColor(0x1B, 0x1D, 0x2B) : QColor(0xF4, 0xF5, 0xFB));
        const QColor fg(look.dark ? QColor(0xF4, 0xF5, 0xFB) : QColor(0x1F, 0x22, 0x36));
        const QColor dim(look.dark ? QColor(0xA3, 0xA7, 0xC2) : QColor(0x5F, 0x63, 0x80));
        bar = active ? mix(header, look.accent, 0.20) : window;
        text = active ? fg : dim;
        line = active ? look.accent : (look.dark ? QColor(0x33, 0x36, 0x4D) : QColor(0xD9, 0xDC, 0xEB));
        hover = mix(bar, fg, 0.14);
    }
};

class Button : public KDecoration3::DecorationButton
{
    Q_OBJECT
public:
    Button(KDecoration3::DecorationButtonType type, KDecoration3::Decoration *decoration, QObject *parent)
        : DecorationButton(type, decoration, parent)
    {
    }

    void paint(QPainter *p, const QRectF &) override
    {
        if (!isVisible()) {
            return;
        }
        using Type = KDecoration3::DecorationButtonType;
        const Look &look = Theme::instance()->look();
        const auto *window = decoration()->window();
        const Colours c(look, window->isActive());
        const QRectF r = geometry();
        const qreal d = std::min(r.width(), r.height());
        const QRectF circle(r.center().x() - d / 2, r.center().y() - d / 2, d, d);
        const bool close = type() == Type::Close;

        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        QColor glyph = c.text;
        // Close wears the accent on the focused window.
        if (close && window->isActive()) {
            p->setPen(Qt::NoPen);
            p->setBrush(isHovered() ? look.accent.lighter(115) : look.accent);
            p->drawEllipse(circle);
            const QColor a = look.accent;
            glyph = (0.299 * a.redF() + 0.587 * a.greenF() + 0.114 * a.blueF()) > 0.6 ? QColor(0x16, 0x18, 0x2E) : QColor(Qt::white);
        } else if (isHovered() || isPressed()) {
            p->setPen(Qt::NoPen);
            p->setBrush(c.hover);
            p->drawEllipse(circle);
        }
        p->setPen(QPen(glyph, 1.5, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        p->setBrush(Qt::NoBrush);
        const qreal s = d * 0.18;
        const QPointF m = circle.center();
        if (close) {
            p->drawLine(m + QPointF(-s, -s), m + QPointF(s, s));
            p->drawLine(m + QPointF(-s, s), m + QPointF(s, -s));
        } else if (type() == Type::Maximize) {
            if (window->isMaximized()) {
                p->drawRect(QRectF(m.x() - s, m.y() - s * 0.4, s * 1.4, s * 1.4));
                p->drawPolyline(QPolygonF{m + QPointF(-s * 0.4, -s * 0.4), m + QPointF(-s * 0.4, -s), m + QPointF(s, -s),
                                          m + QPointF(s, s * 0.4), m + QPointF(s * 0.4, s * 0.4)});
            } else {
                p->drawRoundedRect(QRectF(m.x() - s, m.y() - s, 2 * s, 2 * s), 1.5, 1.5);
            }
        } else if (type() == Type::Minimize) {
            p->drawLine(m + QPointF(-s, s * 0.6), m + QPointF(s, s * 0.6));
        }
        p->restore();
    }
};

static std::shared_ptr<KDecoration3::DecorationShadow> makeShadow(qreal radius)
{
    // Every window shares it; redrawn only when the radius changes.
    static std::shared_ptr<KDecoration3::DecorationShadow> shadow;
    static qreal drawnFor = -1;
    if (shadow && drawnFor == radius) {
        return shadow;
    }
    constexpr int spread = 24, offset = 6;
    const int body = 2 * (int(radius) + spread) + 1;
    const QSize size(body + 2 * spread, body + 2 * spread);
    QImage image(size, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter p(&image);
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(Qt::NoPen);
    const QRectF window(spread, spread - offset, body, body);
    for (int i = spread; i > 0; --i) {
        p.setBrush(QColor(0, 0, 0, 4));
        p.drawRoundedRect(window.adjusted(-i, -i, i, i).translated(0, offset), radius + i, radius + i);
    }
    // Nothing under the window itself.
    p.setCompositionMode(QPainter::CompositionMode_DestinationOut);
    p.setBrush(Qt::black);
    p.drawRoundedRect(window, radius, radius);
    p.end();
    shadow = std::make_shared<KDecoration3::DecorationShadow>();
    shadow->setPadding(QMarginsF(spread, spread - offset, spread, spread + offset));
    shadow->setInnerShadowRect(QRectF(size.width() / 2, size.height() / 2, 1, 1));
    shadow->setShadow(image);
    drawnFor = radius;
    return shadow;
}

class Decoration : public KDecoration3::Decoration
{
    Q_OBJECT
public:
    explicit Decoration(QObject *parent = nullptr, const QVariantList &args = {})
        : KDecoration3::Decoration(parent, args)
    {
    }

    bool init() override
    {
        using Type = KDecoration3::DecorationButtonType;
        const auto *w = window();
        m_buttons = new KDecoration3::DecorationButtonGroup(this);
        for (const Type type : {Type::Minimize, Type::Maximize, Type::Close}) {
            auto *b = new Button(type, this, m_buttons);
            m_buttons->addButton(b);
        }
        connect(w, &KDecoration3::DecoratedWindow::widthChanged, this, &Decoration::layout);
        connect(w, &KDecoration3::DecoratedWindow::maximizedChanged, this, &Decoration::layout);
        connect(w, &KDecoration3::DecoratedWindow::adjacentScreenEdgesChanged, this, &Decoration::layout);
        connect(w, &KDecoration3::DecoratedWindow::nextScaleChanged, this, &Decoration::layout);
        connect(w, &KDecoration3::DecoratedWindow::activeChanged, this, [this] { update(); });
        connect(w, &KDecoration3::DecoratedWindow::captionChanged, this, [this] { update(); });
        connect(Theme::instance(), &Theme::changed, this, &Decoration::layout);
        layout();
        return true;
    }

    void paint(QPainter *p, const QRectF &area) override
    {
        const Look &look = Theme::instance()->look();
        const auto *w = window();
        const Colours c(look, w->isActive());
        const QRectF bar(0, 0, size().width(), look.titleHeight);
        const qreal r = radius();

        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        QPainterPath path;
        path.addRoundedRect(bar.adjusted(0, 0, 0, r), r, r);
        p->setClipRect(bar, Qt::IntersectClip);
        p->fillPath(path, c.bar);
        p->fillRect(QRectF(0, bar.bottom() - 2, bar.width(), 2), c.line);

        QFont font = settings()->font();
        font.setWeight(QFont::DemiBold);
        p->setFont(font);
        p->setPen(c.text);
        const qreal margin = m_buttons->geometry().width() + 16;
        const QRectF text = bar.adjusted(margin, 0, -margin, -2);
        if (text.width() > 0) {
            p->drawText(text, Qt::AlignCenter, QFontMetricsF(font).elidedText(w->caption(), Qt::ElideMiddle, text.width()));
        }
        p->restore();
        m_buttons->paint(p, area);
    }

private:
    qreal radius() const
    {
        // A maximized or screen-edge-to-edge window keeps square corners.
        return window()->isMaximized() ? 0 : Theme::instance()->look().radius;
    }

    void layout()
    {
        const Look &look = Theme::instance()->look();
        const qreal r = radius();
        const qreal width = window()->width();
        setBorders(QMarginsF(0, look.titleHeight, 0, 0));
        setResizeOnlyBorders(window()->isMaximized() ? QMarginsF() : QMarginsF(6, 6, 6, 6));
        setTitleBar(QRectF(0, 0, width, look.titleHeight));
        setBorderRadius(KDecoration3::BorderRadius(r));
        setOpaque(r == 0);
        setShadow(look.shadows && !window()->isMaximized() ? makeShadow(r) : nullptr);

        const qreal d = std::min(look.titleHeight - 10.0, 24.0);
        const auto buttons = m_buttons->buttons();
        for (auto *b : buttons) {
            b->setGeometry(QRectF(QPointF(0, 0), QSizeF(d, d)));
        }
        m_buttons->setSpacing(6);
        m_buttons->setPos(QPointF(width - m_buttons->geometry().width() - 8, (look.titleHeight - d) / 2 - 1));
        update();
    }

    KDecoration3::DecorationButtonGroup *m_buttons = nullptr;
};

} // namespace forge

K_PLUGIN_FACTORY_WITH_JSON(ForgeDecorationFactory, "metadata.json", registerPlugin<forge::Decoration>();)

#include "forgedecoration.moc"
