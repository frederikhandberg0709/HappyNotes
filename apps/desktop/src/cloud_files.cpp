#include "cloud_files.h"

#include <QFile>
#include <QJSEngine>
#include <QMetaObject>
#include <QQmlEngine>
#include <QThreadPool>
#include <QUrl>

#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
#include <sys/stat.h>
#ifndef SF_DATALESS
#define SF_DATALESS 0x40000000
#endif
#elif defined(Q_OS_WIN)
#include <windows.h>
#endif

namespace {

QString localPathFor(const QString &file)
{
    if (file.startsWith(QStringLiteral("file:"), Qt::CaseInsensitive))
        return QUrl(file).toLocalFile();
    if (file.contains(QStringLiteral("://")))
        return {};
    return file;
}

QThreadPool *downloadPool()
{
    // Each worker waits on the network, so a few run side by side without using the CPU.
    // The pool is never deleted: a worker can stay blocked on a provider that never
    // answers, and waiting for it at exit would keep the app from quitting.
    static QThreadPool *pool = [] {
        auto *created = new QThreadPool();
        created->setMaxThreadCount(4);
        return created;
    }();
    return pool;
}

// Reading a cloud-evicted file makes its provider download it. Returns once the file is
// local, or false when the provider gave up.
bool downloadFile(const QString &localPath)
{
    QFile file(localPath);
    if (!file.open(QIODevice::ReadOnly))
        return false;
    char byte = 0;
    if (file.read(&byte, 1) < 0)
        return false;
    // Providers that fetch files piece by piece only finish once everything was read.
    while (CloudFiles::isPlaceholderPath(localPath) && !file.atEnd()) {
        if (file.read(1 << 20).isEmpty())
            break;
    }
    return !CloudFiles::isPlaceholderPath(localPath);
}

} // namespace

void registerCloudFilesQmlType()
{
    qmlRegisterSingletonType<CloudFiles>("Notes.Editor", 1, 0, "CloudFiles",
        [](QQmlEngine *, QJSEngine *) -> QObject * {
            CloudFiles *files = CloudFiles::instance();
            QJSEngine::setObjectOwnership(files, QJSEngine::CppOwnership);
            return files;
        });
}

CloudFiles *CloudFiles::instance()
{
    // Shared by every window and media store; lives as long as the app.
    static CloudFiles *files = new CloudFiles();
    return files;
}

CloudFiles::CloudFiles(QObject *parent)
    : QObject(parent)
{
}

bool CloudFiles::isPlaceholderPath(const QString &localPath)
{
    if (localPath.isEmpty())
        return false;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
    struct stat info {};
    if (::stat(QFile::encodeName(localPath).constData(), &info) != 0)
        return false;
    return S_ISREG(info.st_mode) && (info.st_flags & SF_DATALESS) != 0;
#elif defined(Q_OS_WIN)
    const DWORD attributes = GetFileAttributesW(reinterpret_cast<LPCWSTR>(localPath.utf16()));
    if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_DIRECTORY))
        return false;
    constexpr DWORD recallOnOpen = 0x00040000;
    constexpr DWORD recallOnDataAccess = 0x00400000;
    return (attributes & (FILE_ATTRIBUTE_OFFLINE | recallOnOpen | recallOnDataAccess)) != 0;
#else
    return false;
#endif
}

bool CloudFiles::isPlaceholder(const QString &file) const
{
    return isPlaceholderPath(localPathFor(file));
}

bool CloudFiles::isDownloading(const QString &file) const
{
    const QString path = localPathFor(file);
    return !path.isEmpty() && pending_.contains(path);
}

bool CloudFiles::ensureLocal(const QString &file)
{
    const QString path = localPathFor(file);
    if (path.isEmpty())
        return true;

    const auto it = pending_.find(path);
    if (it != pending_.end()) {
        it->insert(file);
        return false;
    }
    if (!isPlaceholderPath(path))
        return true;

    pending_.insert(path, QSet<QString>{file});
    emit pendingCountChanged();
    downloadPool()->start([path] {
        const bool ok = downloadFile(path);
        QMetaObject::invokeMethod(
            CloudFiles::instance(),
            [path, ok] { CloudFiles::instance()->finishDownload(path, ok); },
            Qt::QueuedConnection);
    });
    return false;
}

void CloudFiles::finishDownload(const QString &localPath, bool ok)
{
    const QSet<QString> requests = pending_.take(localPath);
    emit pendingCountChanged();
    for (const QString &file : requests)
        emit fileDownloaded(file, ok);
}
