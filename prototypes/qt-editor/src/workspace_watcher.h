#ifndef NOTES_QT_EDITOR_WORKSPACE_WATCHER_H
#define NOTES_QT_EDITOR_WORKSPACE_WATCHER_H

#include <QFileSystemWatcher>
#include <QObject>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QTimer>

void registerWorkspaceQmlTypes();
QString watchedLocalPathFromUrl(const QString &urlOrPath);
QString trashLocalPath(const QString &localPath);
QString revealLocalPath(const QString &localPath);
QString copyFileUrlToClipboard(const QString &localPath);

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

#endif // NOTES_QT_EDITOR_WORKSPACE_WATCHER_H
