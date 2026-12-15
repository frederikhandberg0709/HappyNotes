#ifndef NOTES_QT_EDITOR_CLOUD_FILES_H
#define NOTES_QT_EDITOR_CLOUD_FILES_H

#include <QHash>
#include <QObject>
#include <QSet>
#include <QString>

void registerCloudFilesQmlType();

// Downloads cloud-evicted files (iCloud Drive, Dropbox, OneDrive and other File
// Providers) off the UI thread.
//
// Reading a file whose contents live only in the cloud blocks the reading thread until
// the provider has downloaded it, which freezes the app when that thread is the UI
// thread. Code that reads files on the UI thread calls `ensureLocal` first: when it
// returns false, the file is downloading in the background and `fileDownloaded` fires
// with the same string once it can be read without waiting.
class CloudFiles : public QObject {
    Q_OBJECT
    // Number of files currently downloading.
    Q_PROPERTY(int pendingCount READ pendingCount NOTIFY pendingCountChanged)

public:
    static CloudFiles *instance();

    // True when `localPath` is a file whose contents are not downloaded. Only reads the
    // file's metadata, so it never downloads anything and is safe on any thread.
    static bool isPlaceholderPath(const QString &localPath);

    // `file` is a local path or a file URL.
    Q_INVOKABLE bool isPlaceholder(const QString &file) const;
    Q_INVOKABLE bool isDownloading(const QString &file) const;

    // Returns true when `file` can be read right away: it is downloaded, missing, or not
    // a local file. Otherwise starts downloading it, returns false, and emits
    // `fileDownloaded(file, ok)` when the download finishes.
    Q_INVOKABLE bool ensureLocal(const QString &file);

    int pendingCount() const { return static_cast<int>(pending_.size()); }

signals:
    // `file` is the exact string passed to `ensureLocal`. `ok` is false when the
    // provider could not download it, for example while offline.
    void fileDownloaded(const QString &file, bool ok);
    void pendingCountChanged();

private:
    explicit CloudFiles(QObject *parent = nullptr);
    void finishDownload(const QString &localPath, bool ok);

    // Local path -> every string the file was requested with.
    QHash<QString, QSet<QString>> pending_;
};

#endif // NOTES_QT_EDITOR_CLOUD_FILES_H
