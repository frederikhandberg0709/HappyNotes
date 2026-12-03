#include "app_lifecycle.h"

#include <QCoreApplication>
#include <QGuiApplication>
#include <QInputEvent>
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
    bool linkModifierHeld = linkModifierHeld_;
    switch (event->type()) {
    case QEvent::KeyPress:
    case QEvent::KeyRelease: {
        // Qt maps Command on macOS and Ctrl on other platforms to ControlModifier.
        const auto *keyEvent = static_cast<QKeyEvent *>(event);
        auto modifiers = keyEvent->modifiers();
        if (keyEvent->key() == Qt::Key_Control)
            modifiers.setFlag(Qt::ControlModifier, event->type() == QEvent::KeyPress);
        linkModifierHeld = modifiers == Qt::ControlModifier;
        break;
    }
    case QEvent::MouseMove:
    case QEvent::MouseButtonPress:
    case QEvent::MouseButtonRelease:
        linkModifierHeld = static_cast<QInputEvent *>(event)->modifiers() == Qt::ControlModifier;
        break;
    case QEvent::ApplicationStateChange:
        linkModifierHeld = QGuiApplication::applicationState() == Qt::ApplicationActive
            && QGuiApplication::queryKeyboardModifiers() == Qt::ControlModifier;
        break;
    default:
        break;
    }
    if (linkModifierHeld_ != linkModifierHeld) {
        linkModifierHeld_ = linkModifierHeld;
        emit linkModifierHeldChanged();
    }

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
