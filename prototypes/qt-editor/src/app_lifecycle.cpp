#include "app_lifecycle.h"

#include <QCoreApplication>
#include <QGuiApplication>
#include <QtQml/qqml.h>

void registerAppLifecycleQmlTypes()
{
    qmlRegisterType<AppLifecycle>("Notes.Editor", 1, 0, "AppLifecycle");
}

AppLifecycle::AppLifecycle(QObject *parent)
    : QObject(parent)
{
    quitRecoveryTimer_.setSingleShot(true);
    quitRecoveryTimer_.setInterval(1000);
    connect(&quitRecoveryTimer_, &QTimer::timeout,
            this, &AppLifecycle::onQuitAbortTimeout);

    if (auto *app = QCoreApplication::instance()) {
        app->installEventFilter(this);
        connect(app, &QCoreApplication::aboutToQuit, &quitRecoveryTimer_, &QTimer::stop);
    }
#ifndef QT_NO_SESSIONMANAGER
    if (auto *guiApp = qobject_cast<QGuiApplication *>(QCoreApplication::instance())) {
        connect(guiApp, &QGuiApplication::commitDataRequest,
                this, &AppLifecycle::onCommitDataRequest,
                Qt::DirectConnection);
    }
#endif
}

AppLifecycle::~AppLifecycle()
{
    if (auto *app = QCoreApplication::instance())
        app->removeEventFilter(this);
}

void AppLifecycle::completeQuit()
{
    quitRecoveryTimer_.stop();
    completingQuit_ = true;
    explicitQuit_ = true;
    QCoreApplication::quit();
}

#ifndef QT_NO_SESSIONMANAGER
void AppLifecycle::onCommitDataRequest(QSessionManager &manager)
{
    if (completingQuit_ || handlingQuit_)
        return;

    handlingQuit_ = true;
    quitAllowed_ = true;
    emit quitRequested();
    const bool allowed = quitAllowed_;
    handlingQuit_ = false;

    if (!allowed) {
        manager.cancel();
    } else {
        completingQuit_ = true;
        quitRecoveryTimer_.start();
    }
}
#endif

bool AppLifecycle::eventFilter(QObject *watched, QEvent *event)
{
    if (watched == QCoreApplication::instance()
        && (event->type() == QEvent::Close || event->type() == QEvent::Quit)) {
        if (completingQuit_ || handlingQuit_)
            return false;

        handlingQuit_ = true;
        quitAllowed_ = true;
        emit quitRequested();
        const bool allowed = quitAllowed_;
        handlingQuit_ = false;

        if (!allowed) {
            event->ignore();
            return true;
        }
        completingQuit_ = true;
        quitRecoveryTimer_.start();
    }
    return QObject::eventFilter(watched, event);
}

void AppLifecycle::onQuitAbortTimeout()
{
    if (!explicitQuit_ && completingQuit_) {
        completingQuit_ = false;
        emit quitAborted();
    }
}
