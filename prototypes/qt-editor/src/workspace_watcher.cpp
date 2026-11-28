#include "workspace_watcher.h"

#include <QClipboard>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QMimeData>
#if QT_CONFIG(process)
#include <QProcess>
#endif
#include <QUrl>
#include <QtQml/qqml.h>

void registerWorkspaceQmlTypes()
{
    qmlRegisterType<WorkspaceWatcher>("Notes.Editor", 1, 0, "WorkspaceWatcher");
}

QString watchedLocalPathFromUrl(const QString &urlOrPath)
{
    if (urlOrPath.isEmpty())
        return {};

    QUrl url = QUrl::fromEncoded(urlOrPath.toUtf8(), QUrl::StrictMode);
    if (!url.isValid() || !url.isLocalFile())
        url = QUrl(urlOrPath);

    const QString localPath = url.isLocalFile() ? url.toLocalFile() : urlOrPath;
    if (localPath.isEmpty())
        return {};
    return QDir::cleanPath(localPath);
}

QString trashLocalPath(const QString &localPath)
{
    if (localPath.isEmpty())
        return QStringLiteral("Invalid file or folder path.");

    QFileInfo info(localPath);
    if (!info.exists() && !info.isSymLink())
        return QStringLiteral("The item no longer exists.");

    QFile file(localPath);
    if (file.moveToTrash())
        return {};

    const QString error = file.errorString();
    return error.isEmpty() ? QStringLiteral("Could not move item to Trash.") : error;
}

QString revealLocalPath(const QString &localPath)
{
    if (localPath.isEmpty())
        return QStringLiteral("Invalid file or folder path.");

    QFileInfo info(localPath);
    if (!info.exists() && !info.isSymLink())
        return QStringLiteral("The item no longer exists.");

    const QString absPath = info.absoluteFilePath();

#if defined(Q_OS_MACOS) && QT_CONFIG(process)
    if (QProcess::startDetached(QStringLiteral("open"), {QStringLiteral("-R"), absPath}))
        return {};
    return QStringLiteral("Could not reveal item in Finder.");
#elif defined(Q_OS_WIN) && QT_CONFIG(process)
    const QString nativePath = QDir::toNativeSeparators(absPath);
    if (QProcess::startDetached(QStringLiteral("explorer.exe"),
                                {QStringLiteral("/select,") + nativePath})) {
        return {};
    }
    return QStringLiteral("Could not show item in File Explorer.");
#else
#if QT_CONFIG(process)
    const QString fileUri = QUrl::fromLocalFile(absPath).toString();
    if (QProcess::startDetached(
            QStringLiteral("dbus-send"),
            {QStringLiteral("--session"),
             QStringLiteral("--dest=org.freedesktop.FileManager1"),
             QStringLiteral("--type=method_call"),
             QStringLiteral("/org/freedesktop/FileManager1"),
             QStringLiteral("org.freedesktop.FileManager1.ShowItems"),
             QStringLiteral("array:string:") + fileUri,
             QStringLiteral("string:")})) {
        return {};
    }
#endif
    const QString fallbackDir = info.isDir() ? absPath : info.absolutePath();
    if (QDesktopServices::openUrl(QUrl::fromLocalFile(fallbackDir)))
        return {};
    return QStringLiteral("Could not show item in File Manager.");
#endif
}

QString copyFileUrlToClipboard(const QString &localPath)
{
    if (localPath.isEmpty())
        return QStringLiteral("Invalid file path.");

    QClipboard *clipboard = QGuiApplication::clipboard();
    if (!clipboard)
        return QStringLiteral("System clipboard is unavailable.");

    auto *mimeData = new QMimeData;
    mimeData->setUrls({QUrl::fromLocalFile(localPath)});
    clipboard->setMimeData(mimeData);
    return {};
}

WorkspaceWatcher::WorkspaceWatcher(QObject *parent)
    : QObject(parent)
{
    debounceTimer_.setSingleShot(true);
    debounceTimer_.setInterval(120);

    connect(&watcher_, &QFileSystemWatcher::directoryChanged,
            this, &WorkspaceWatcher::onDirectoryChanged);
    connect(&debounceTimer_, &QTimer::timeout,
            this, &WorkspaceWatcher::changed);
}

void WorkspaceWatcher::setWatchedUrls(const QStringList &urls)
{
    QSet<QString> nextPaths;
    nextPaths.reserve(urls.size());
    for (const QString &urlStr : urls) {
        const QString cleanPath = watchedLocalPathFromUrl(urlStr);
        if (cleanPath.isEmpty())
            continue;
        if (QFileInfo(cleanPath).isDir())
            nextPaths.insert(cleanPath);
    }

    desiredPaths_ = nextPaths;

    const QStringList currentDirs = watcher_.directories();
    const QSet<QString> currentSet(currentDirs.cbegin(), currentDirs.cend());

    QStringList toRemove;
    for (const QString &path : currentSet) {
        if (!desiredPaths_.contains(path))
            toRemove.append(path);
    }
    if (!toRemove.isEmpty())
        watcher_.removePaths(toRemove);

    QStringList toAdd;
    for (const QString &path : desiredPaths_) {
        if (!currentSet.contains(path))
            toAdd.append(path);
    }
    if (!toAdd.isEmpty())
        watcher_.addPaths(toAdd);
}

void WorkspaceWatcher::clear()
{
    debounceTimer_.stop();
    desiredPaths_.clear();
    const QStringList currentDirs = watcher_.directories();
    if (!currentDirs.isEmpty())
        watcher_.removePaths(currentDirs);
}

QStringList WorkspaceWatcher::watchedPaths() const
{
    return watcher_.directories();
}

void WorkspaceWatcher::onDirectoryChanged(const QString &path)
{
    Q_UNUSED(path);
    debounceTimer_.start();
}
