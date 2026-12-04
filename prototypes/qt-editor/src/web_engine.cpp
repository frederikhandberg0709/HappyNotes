#include "web_engine.h"

#include <QCoreApplication>
#include <QJSEngine>
#include <QPointer>
#include <QtQml/qqml.h>
#include <QtWebEngineQuick/qquickwebengineprofile.h>
#include <QtWebEngineQuick/qtwebenginequickglobal.h>

void initializeWebEngine()
{
    QtWebEngineQuick::initialize();
}

void registerWebEngineQmlTypes()
{
    qmlRegisterSingletonType<QQuickWebEngineProfile>(
        "Notes.Editor", 1, 0, "CanvasWebProfile",
        [](QQmlEngine *, QJSEngine *) -> QObject * {
            static QPointer<QQuickWebEngineProfile> profile;
            if (!profile) {
                profile = new QQuickWebEngineProfile(
                    QStringLiteral("HappyNotesCanvasWeb"),
                    QCoreApplication::instance());
                profile->setOffTheRecord(false);
                profile->setHttpCacheType(QQuickWebEngineProfile::DiskHttpCache);
                profile->setPersistentCookiesPolicy(
                    QQuickWebEngineProfile::AllowPersistentCookies);
                QJSEngine::setObjectOwnership(profile, QJSEngine::CppOwnership);
            }
            return profile;
        });
}
