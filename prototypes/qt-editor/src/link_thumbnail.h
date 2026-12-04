#pragma once

#include <QNetworkAccessManager>
#include <QSet>
#include <QVariantMap>

class LinkThumbnailStore : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;

    Q_INVOKABLE QVariantMap thumbnail(const QString &pageUrl) const;
    Q_INVOKABLE void requestThumbnail(const QString &pageUrl);

signals:
    void thumbnailChanged(const QString &pageUrl);

private:
    void finish(const QString &pageUrl, const QByteArray &imageBytes);

    QSet<QString> pending_;
    QSet<QString> failed_;
    QNetworkAccessManager network_;
};
