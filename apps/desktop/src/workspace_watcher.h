#ifndef NOTES_QT_EDITOR_WORKSPACE_WATCHER_H
#define NOTES_QT_EDITOR_WORKSPACE_WATCHER_H

#include <QDateTime>
#include <QFileSystemWatcher>
#include <QObject>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <optional>
#include <tuple>

void registerWorkspaceQmlTypes();
QString watchedLocalPathFromUrl(const QString &urlOrPath);
QString trashLocalPath(const QString &localPath);
QString revealLocalPath(const QString &localPath);
QString copyFileUrlToClipboard(const QString &localPath);
bool setCanvasClipboard(const QString &cards, const QString &text, const QStringList &files);
QString canvasClipboard();
bool clipboardHasContent();

class WorkspaceWatcher : public QObject {
    Q_OBJECT

public:
    explicit WorkspaceWatcher(QObject *parent = nullptr);
    ~WorkspaceWatcher() override = default;

    Q_INVOKABLE void setWatchedUrls(const QStringList &urls);
    Q_INVOKABLE void clear();
    Q_INVOKABLE QStringList watchedPaths() const;

signals:
    void changed();

private:
    void onDirectoryChanged(const QString &path);

    QFileSystemWatcher watcher_;
    QTimer debounceTimer_;
    QSet<QString> desiredPaths_;
};

class DocumentWatcher : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString fileUrl READ fileUrl WRITE setFileUrl NOTIFY fileUrlChanged)
    // The file's size and modification time as last observed; empty while it is missing.
    Q_PROPERTY(QString revision READ revision NOTIFY revisionChanged)

public:
    explicit DocumentWatcher(QObject *parent = nullptr);
    QString fileUrl() const { return fileUrl_; }
    void setFileUrl(const QString &url);
    QString revision() const { return revision_; }
    // The revision as it is on disk right now, for comparing against `revision` later.
    Q_INVOKABLE QString currentRevision() const;

signals:
    void fileUrlChanged();
    void changed();
    void revisionChanged();

private:
    using FileStamp = std::tuple<qint64, QDateTime, QDateTime>;

    std::optional<FileStamp> fileStamp() const;
    void checkFileStamp();
    void refreshPaths();

    QFileSystemWatcher watcher_;
    QTimer debounceTimer_;
    QTimer availabilityTimer_;
    QString fileUrl_;
    QString path_;
    std::optional<FileStamp> observedStamp_;
    QString revision_;
};

#endif // NOTES_QT_EDITOR_WORKSPACE_WATCHER_H
