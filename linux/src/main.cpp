// gadwall — your coding agents' conversations, in a window of their own.

#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QIcon>
#include <QKeySequence>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>
#include <QUrl>
#include <cstdio>

#include "backend.h"
#include "dresser.h"
#include "offline.h"
#include "theme.h"
#include "translator.h"

#define VERSION "0.1.0"

// `gadwall --watch` needs no display: it prints how many agents are in each
// state as one line of JSON, now and whenever that changes. The bar's widget
// reads it, and it ends when nobody does.
static int watch(int argc, char *argv[]) {
    QCoreApplication app(argc, argv);
    Backend backend;
    backend.watchCounts();
    QByteArray last;
    const auto say = [&] {
        QJsonObject counts = QJsonObject::fromVariantMap(backend.counts());
        counts["on"] = backend.ready();
        const QByteArray line = QJsonDocument(counts).toJson(QJsonDocument::Compact) + '\n';
        if (line == last)
            return;
        last = line;
        if (std::fwrite(line.constData(), 1, line.size(), stdout) != size_t(line.size()) || std::fflush(stdout) != 0)
            app.exit(1);
    };
    QObject::connect(&backend, &Backend::countsChanged, &app, say);
    QObject::connect(&backend, &Backend::linkChanged, &app, say);
    say();
    return app.exec();
}

int main(int argc, char *argv[]) {
    if (argc == 2 && qstrcmp(argv[1], "--watch") == 0)
        return watch(argc, argv);

    // These answer anywhere, over SSH too, so they come before the window.
    if (argc == 2 && (qstrcmp(argv[1], "--version") == 0 || qstrcmp(argv[1], "-v") == 0)) {
        std::puts("gadwall " VERSION);
        return 0;
    }
    if (argc == 2 && (qstrcmp(argv[1], "--help") == 0 || qstrcmp(argv[1], "-h") == 0)) {
        std::puts("gadwall: your coding agents and their conversations, in a window\n\n"
                  "  gadwall            open the window\n"
                  "  gadwall --watch    print how many agents are in each state, as JSON, on every change\n"
                  "  gadwall --version  print the version");
        return 0;
    }
    // Without a display Qt aborts, which looks like a crash.
    const auto unset = [](const char *name) { return qEnvironmentVariableIsEmpty(name); };
    if (unset("WAYLAND_DISPLAY") && unset("DISPLAY") && unset("QT_QPA_PLATFORM")) {
        std::fputs("gadwall: there's no display to open a window on\n", stderr);
        return 1;
    }

    QGuiApplication app(argc, argv);
    app.setApplicationName("gadwall");
    app.setApplicationVersion(VERSION);

    // Matches the window to gadwall.desktop, so the compositor (Wayland app_id)
    // and the launcher pick up the installed icon. The compiled-in copy covers
    // a run from build/, and needs qt6-svg's icon engine.
    app.setDesktopFileName("gadwall");
    app.setWindowIcon(QIcon::fromTheme("gadwall", QIcon(":/gadwall.svg")));

    QQuickStyle::setStyle("Material");

    // Installed before anything is translated, and every qsTr() binding is
    // re-evaluated when the Omarchy language changes.
    Translator translator;
    app.installTranslator(&translator);

    Theme theme;
    Backend backend;
    Dresser dresser;

    OfflineFactory offline;
    QQmlApplicationEngine engine;
    engine.setNetworkAccessManagerFactory(&offline);
    QObject::connect(&translator, &Translator::changed, &engine, &QQmlEngine::retranslate);
    engine.rootContext()->setContextProperty("translator", &translator);
    engine.rootContext()->setContextProperty("theme", &theme);
    engine.rootContext()->setContextProperty("backend", &backend);
    engine.rootContext()->setContextProperty("dresser", &dresser);
    engine.load(QUrl("qrc:/Main.qml"));
    if (engine.rootObjects().isEmpty())
        return 1;

    // `omarchy agent look app` runs the app offscreen with these set, to see
    // the window without a display: size it to OMARCHY_LOOK_SIZE when given,
    // press the keys in OMARCHY_LOOK_KEYS through the window's Shortcuts,
    // save it once it has settled, and quit.
    if (const QString shot = qEnvironmentVariable("OMARCHY_LOOK_SCREENSHOT"); !shot.isEmpty()) {
        const QStringList size = qEnvironmentVariable("OMARCHY_LOOK_SIZE").split('x');
        if (auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst()); window && size.size() == 2)
            window->resize(size[0].toInt(), size[1].toInt());
        const QStringList keys = qEnvironmentVariable("OMARCHY_LOOK_KEYS").split(' ', Qt::SkipEmptyParts);
        for (int i = 0; i < keys.size(); ++i) {
            QTimer::singleShot(800 + i * 300, &app, [&engine, key = QKeySequence(keys[i])] {
                for (QObject *shortcut : engine.rootObjects().constFirst()->findChildren<QObject *>()) {
                    if (qstrcmp(shortcut->metaObject()->className(), "QQuickShortcut") == 0
                        && shortcut->property("enabled").toBool()
                        && QKeySequence(shortcut->property("sequence").toString()) == key) {
                        QMetaObject::invokeMethod(shortcut, "activated");
                        break;
                    }
                }
            });
        }
        const int delay = qEnvironmentVariableIsSet("OMARCHY_LOOK_DELAY_MS") ? qEnvironmentVariableIntValue("OMARCHY_LOOK_DELAY_MS") : 1500;
        QTimer::singleShot(800 + keys.size() * 300 + delay, &app, [&engine, shot] {
            if (auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().constFirst()))
                window->grabWindow().save(shot);
            QCoreApplication::quit();
        });
    }

    return app.exec();
}
