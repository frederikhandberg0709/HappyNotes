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
    qmlRegisterType<DocumentWatcher>("Notes.Editor", 1, 0, "DocumentWatcher");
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

static const QString canvasCardsMimeType = QStringLiteral("application/x-happynotes-canvas-cards");

// Keeps the cards for other canvases, plus plain text and files for everything else.
bool setCanvasClipboard(const QString &cards, const QString &text, const QStringList &files)
{
    QClipboard *clipboard = QGuiApplication::clipboard();
    if (!clipboard)
        return false;

    auto *mimeData = new QMimeData;
    mimeData->setData(canvasCardsMimeType, cards.toUtf8());
    if (!text.isEmpty()) {
        mimeData->setText(text);
    }
    if (!files.isEmpty()) {
        QList<QUrl> urls;
        for (const QString &file : files)
            urls.append(QUrl(file));
        mimeData->setUrls(urls);
    }
    clipboard->setMimeData(mimeData);
    return true;
}

QString canvasClipboard()
{
    const QClipboard *clipboard = QGuiApplication::clipboard();
    const QMimeData *mimeData = clipboard ? clipboard->mimeData() : nullptr;
    return mimeData ? QString::fromUtf8(mimeData->data(canvasCardsMimeType)) : QString{};
}

bool clipboardHasContent()
{
    const QClipboard *clipboard = QGuiApplication::clipboard();
    const QMimeData *mimeData = clipboard ? clipboard->mimeData() : nullptr;
    return mimeData && (mimeData->hasFormat(canvasCardsMimeType) || mimeData->hasText()
        || mimeData->hasUrls() || mimeData->hasHtml() || mimeData->hasImage());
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

DocumentWatcher::DocumentWatcher(QObject *parent)
    : QObject(parent)
{
    debounceTimer_.setSingleShot(true);
    debounceTimer_.setInterval(120);
    availabilityTimer_.setInterval(1500);
    // Some backends miss notifications when files are replaced or parent directories disappear.
    connect(&availabilityTimer_, &QTimer::timeout, this, &DocumentWatcher::checkFileStamp);
    connect(&watcher_, &QFileSystemWatcher::fileChanged, this, [this] {
        debounceTimer_.start();
    });
    connect(&watcher_, &QFileSystemWatcher::directoryChanged, this, &DocumentWatcher::checkFileStamp);
    connect(&debounceTimer_, &QTimer::timeout, this, [this] {
        refreshPaths();
        emit changed();
    });
}

void DocumentWatcher::setFileUrl(const QString &url)
{
    if (fileUrl_ == url)
        return;

    debounceTimer_.stop();
    availabilityTimer_.stop();
    const auto paths = watcher_.files() + watcher_.directories();
    if (!paths.isEmpty())
        watcher_.removePaths(paths);

    fileUrl_ = url;
    path_ = watchedLocalPathFromUrl(url);
    observedStamp_.reset();
    if (!path_.isEmpty()) {
        refreshPaths();
        debounceTimer_.start();
        availabilityTimer_.start();
    } else if (!revision_.isEmpty()) {
        revision_.clear();
        emit revisionChanged();
    }
    emit fileUrlChanged();
}

QString DocumentWatcher::currentRevision() const
{
    // Size and modification time only: metadata changes such as iCloud eviction or tags
    // leave the contents, and so any capture of them, as they were.
    const auto stamp = fileStamp();
    if (!stamp)
        return {};
    return QString::number(std::get<0>(*stamp)) + QLatin1Char('|')
        + QString::number(std::get<1>(*stamp).toMSecsSinceEpoch());
}

std::optional<DocumentWatcher::FileStamp> DocumentWatcher::fileStamp() const
{
    const QFileInfo file(path_);
    if (!file.isFile())
        return std::nullopt;
    return FileStamp{file.size(), file.lastModified(), file.metadataChangeTime()};
}

void DocumentWatcher::checkFileStamp()
{
    if (debounceTimer_.isActive() || path_.isEmpty())
        return;
    const auto current = fileStamp();
    if (current != observedStamp_ || (current && watcher_.files().isEmpty()))
        debounceTimer_.start();
}

void DocumentWatcher::refreshPaths()
{
    if (path_.isEmpty())
        return;

    // Atomic replacements remove the file watch. Its directory lets us watch the new file.
    const auto current = fileStamp();
    if (current != observedStamp_ && watcher_.files().contains(path_))
        watcher_.removePath(path_);
    if (current && !watcher_.files().contains(path_))
        watcher_.addPath(path_);
    observedStamp_ = current;
    const QString revision = currentRevision();
    if (revision != revision_) {
        revision_ = revision;
        emit revisionChanged();
    }

    QDir directory(QFileInfo(path_).absolutePath());
    while (!directory.exists() && !directory.isRoot())
        directory.setPath(QDir::cleanPath(directory.absolutePath() + QStringLiteral("/..")));
    const auto watched = watcher_.directories();
    const auto path = directory.absolutePath();
    if (watched.contains(path))
        return;
    if (!watched.isEmpty())
        watcher_.removePaths(watched);
    if (directory.exists())
        watcher_.addPath(path);
}
