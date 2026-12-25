// A Qt app that writes its palette (window and highlight) whenever it changes.
#include <QApplication>
#include <QEvent>
#include <QFile>
#include <QLabel>

class Probe : public QLabel
{
public:
    explicit Probe(const QString &out)
        : QLabel(QStringLiteral("Qt")), m_out(out)
    {
        setWindowTitle(QStringLiteral("Qt probe"));
        setAlignment(Qt::AlignCenter);
        setAutoFillBackground(true);
    }
    void report() const
    {
        QFile f(m_out);
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            const QPalette p = palette();
            f.write((p.color(QPalette::Highlight).name().toUpper() + u' ' + p.color(QPalette::Window).name().toUpper() + u'\n').toUtf8());
        }
    }

protected:
    void changeEvent(QEvent *e) override
    {
        QLabel::changeEvent(e);
        if (e->type() == QEvent::PaletteChange || e->type() == QEvent::ApplicationPaletteChange) {
            report();
        }
    }

private:
    QString m_out;
};

int main(int argc, char **argv)
{
    QApplication app(argc, argv);
    app.setDesktopFileName(QStringLiteral("forge-qt-probe"));
    Probe probe(argc > 1 ? QString::fromLocal8Bit(argv[1]) : QStringLiteral("/dev/stdout"));
    probe.resize(500, 300);
    probe.show();
    probe.report();
    return app.exec();
}
