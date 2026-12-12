#pragma once

#include <QNetworkAccessManager>
#include <QSet>
#include <QUrl>
#include <QVariantMap>

// Link card previews (page title, site name and thumbnail) are stored in the
// vault at `<folder>/.happynotes/link-previews/`, so they sync with the vault
// and survive cache clears. Without a folder (an unsaved canvas) they fall back
// to the app cache, and are moved into the vault the next time they are needed.
class LinkThumbnailStore : public QObject {
    Q_OBJECT
    Q_PROPERTY(QUrl folder READ folder WRITE setFolder NOTIFY folderChanged)

public:
    using QObject::QObject;

    QUrl folder() const { return folder_; }
    void setFolder(const QUrl &folder);

    Q_INVOKABLE QVariantMap thumbnail(const QString &pageUrl) const;
    Q_INVOKABLE void requestThumbnail(const QString &pageUrl);

signals:
    void folderChanged();
    void thumbnailChanged(const QString &pageUrl);

private:
    QString storeDirectory() const;
    void finish(const QString &pageUrl, const QString &request);

    QUrl folder_;
    // Keyed by store directory and page URL, so a folder change keeps requests apart.
    QSet<QString> pending_;
    QSet<QString> failed_;
    QNetworkAccessManager network_;
};
