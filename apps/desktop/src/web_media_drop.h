#pragma once

#include <QByteArray>
#include <QHash>
#include <QNetworkAccessManager>
#include <QPointF>
#include <QQuickItem>
#include <QString>
#include <QStringList>
#include <QUrl>
#include <QVariantMap>

class QDragEnterEvent;
class QDragLeaveEvent;
class QDragMoveEvent;
class QDropEvent;
class QMimeData;
class QNetworkReply;
class QTemporaryFile;
class QTimer;

// Native Qt Quick drop target and async streaming downloader for web images and videos.
// Accepts external drops carrying web media (HTML <img>/<video>, uri-list media URLs,
// data: URIs, direct image/video MIME payloads, or local media files) while ignoring
// plain text and non-media drags so underlying controls keep their normal behavior.
class WebMediaDropArea : public QQuickItem {
    Q_OBJECT

    Q_PROPERTY(bool active READ active WRITE setActive NOTIFY activeChanged)
    Q_PROPERTY(bool dragActive READ dragActive NOTIFY dragActiveChanged)
    Q_PROPERTY(QPointF dragPosition READ dragPosition NOTIFY dragPositionChanged)

public:
    explicit WebMediaDropArea(QQuickItem *parent = nullptr);
    ~WebMediaDropArea() override;

    bool active() const { return active_; }
    void setActive(bool active);

    bool dragActive() const { return dragActive_; }
    QPointF dragPosition() const { return dragPosition_; }

    Q_INVOKABLE void startDownload(const QString &jobId,
                                   const QString &url,
                                   const QString &referer,
                                   bool isVideo);
    Q_INVOKABLE void cancelJob(const QString &jobId);
    Q_INVOKABLE void cancelAll();

    Q_INVOKABLE QString writeDirectPayloadToTempFile(const QString &payloadId);
    Q_INVOKABLE void releaseDirectPayload(const QString &payloadId);
    Q_INVOKABLE QVariantMap readClipboard();

signals:
    void activeChanged();
    void dragActiveChanged();
    void dragPositionChanged();
    void mediaDropped(qreal x,
                      qreal y,
                      const QString &html,
                      const QStringList &urls,
                      const QString &text,
                      const QString &directPayloadId,
                      const QString &directMimeType);
    void downloadProgress(const QString &jobId, qint64 bytesReceived, qint64 bytesTotal);
    void downloadFinished(const QString &jobId,
                          const QString &tempPath,
                          const QString &finalUrl,
                          const QString &contentDisposition,
                          const QString &contentType);
    void downloadFailed(const QString &jobId, const QString &errorMessage, int httpStatus);

protected:
    void dragEnterEvent(QDragEnterEvent *event) override;
    void dragMoveEvent(QDragMoveEvent *event) override;
    void dragLeaveEvent(QDragLeaveEvent *event) override;
    void dropEvent(QDropEvent *event) override;

private:
    struct DirectPayload {
        QByteArray bytes;
        QString mimeType;
    };

    struct ActiveDownload {
        QNetworkReply *reply = nullptr;
        QTemporaryFile *tempFile = nullptr;
        QTimer *timeoutTimer = nullptr;
        QUrl originalUrl;
        QString referer;
        bool isVideo = false;
        bool retriedWithReferer = false;
        qint64 bytesWritten = 0;
        qint64 maxBytes = 0;
        bool abortedForSize = false;
        bool abortedForTimeout = false;
        bool cancelled = false;
    };

    void beginRequest(const QString &jobId,
                      const QUrl &url,
                      const QString &referer,
                      bool isVideo,
                      bool sendReferer,
                      bool alreadyRetried);
    void resolveXMediaAndDownload(const QString &jobId,
                                  const QString &statusId,
                                  bool wantVideo,
                                  int oneBasedIndex,
                                  const QString &originalUrl);
    void resolveInstagramMediaAndDownload(const QString &jobId,
                                          const QUrl &embedUrl,
                                          const QString &originalUrl);
    void cleanupDownload(const QString &jobId, bool removeTempFile);
    void setDragState(bool dragging, const QPointF &pos);

    bool active_ = true;
    bool dragActive_ = false;
    QPointF dragPosition_;
    int nextPayloadId_ = 1;
    QHash<QString, DirectPayload> directPayloads_;
    QHash<QString, ActiveDownload> downloads_;
    QHash<QString, QNetworkReply *> resolveReplies_;
    QNetworkAccessManager network_;
};
