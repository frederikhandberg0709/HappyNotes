#include "app_lifecycle.h"

#include <QCoreApplication>
#include <QGuiApplication>
#include <QInputEvent>
#include <QMetaObject>
#include <QPointer>
#include <QtQml/qqml.h>

#ifndef Q_OS_WIN
#include <QSocketNotifier>
#include <csignal>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

namespace {

int signalFds[2] = {-1, -1};

void handleTerminationSignal(int sig)
{
    std::signal(sig, SIG_DFL);
    if (signalFds[0] >= 0) {
        const char byte = static_cast<char>(sig);
        const auto ignored = ::write(signalFds[0], &byte, 1);
        (void)ignored;
    }
}

void installTerminationSignalHandlers()
{
    auto *app = QCoreApplication::instance();
    if (!app || signalFds[0] >= 0)
        return;
    if (::socketpair(AF_UNIX, SOCK_STREAM, 0, signalFds) != 0)
        return;
    for (int fd : signalFds) {
        ::fcntl(fd, F_SETFD, FD_CLOEXEC);
        ::fcntl(fd, F_SETFL, O_NONBLOCK);
    }

    auto *notifier = new QSocketNotifier(signalFds[1], QSocketNotifier::Read, app);
    QObject::connect(notifier, &QSocketNotifier::activated, app, [notifier] {
        notifier->setEnabled(false);
        char byte = 0;
        while (::read(signalFds[1], &byte, 1) > 0) {
        }
        QCoreApplication::quit();
    });
    QObject::connect(app, &QCoreApplication::aboutToQuit, app, [notifier] {
        std::signal(SIGINT, SIG_DFL);
        std::signal(SIGTERM, SIG_DFL);
        notifier->setEnabled(false);
        for (int &fd : signalFds) {
            if (fd >= 0) {
                ::close(fd);
                fd = -1;
            }
        }
    });

    std::signal(SIGINT, handleTerminationSignal);
    std::signal(SIGTERM, handleTerminationSignal);
}

} // namespace
#endif

namespace {

QPointer<AppLifecycle> gAppLifecycle;

template <typename Signal>
void queueAppLifecycleSignal(Signal signal)
{
    if (!gAppLifecycle)
        return;
    QPointer<AppLifecycle> target = gAppLifecycle;
    QMetaObject::invokeMethod(target, [target, signal]() {
        if (target)
            (target.data()->*signal)();
    }, Qt::QueuedConnection);
}

} // namespace

void registerAppLifecycleQmlTypes()
{
#ifndef Q_OS_WIN
    installTerminationSignalHandlers();
#endif
#ifdef Q_OS_MACOS
    if (QGuiApplication::platformName() == QLatin1String("cocoa"))
        QGuiApplication::setQuitOnLastWindowClosed(false);
#endif
    qmlRegisterType<AppLifecycle>("Notes.Editor", 1, 0, "AppLifecycle");
}

void requestAppReopen()
{
    queueAppLifecycleSignal(&AppLifecycle::reopenRequested);
}

void requestAppNewWindow()
{
    queueAppLifecycleSignal(&AppLifecycle::newWindowRequested);
}

void requestAppShowAllSpaces()
{
    queueAppLifecycleSignal(&AppLifecycle::showAllSpacesRequested);
}

void requestAppOpenFile()
{
    queueAppLifecycleSignal(&AppLifecycle::openFileRequested);
}

void requestAppOpenFolder()
{
    queueAppLifecycleSignal(&AppLifecycle::openFolderRequested);
}

AppLifecycle::AppLifecycle(QObject *parent)
    : QObject(parent)
{
    gAppLifecycle = this;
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
    if (gAppLifecycle == this)
        gAppLifecycle.clear();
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
