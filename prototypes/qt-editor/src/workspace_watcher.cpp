#include "workspace_watcher.h"

#include <QDir>
#include <QFileInfo>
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
