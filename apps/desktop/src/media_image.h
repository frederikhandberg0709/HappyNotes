#ifndef NOTES_QT_EDITOR_MEDIA_IMAGE_H
#define NOTES_QT_EDITOR_MEDIA_IMAGE_H

#include <QHash>
#include <QImage>
#include <QObject>
#include <QPointer>
#include <QQuickItem>
#include <QSet>
#include <QSize>
#include <QSizeF>
#include <QString>
#include <QTimer>
#include <QUrl>
#include <QVariantMap>
#include <atomic>
#include <deque>
#include <list>
#include <memory>
#include <optional>
#include <unordered_map>

class QMediaPlayer;
class QQuickWindow;
class QVideoFrame;
class QVideoSink;

void registerMediaQmlTypes();

struct MediaLayoutMetrics {
    qreal naturalWidth = 0.0;
    qreal naturalHeight = 0.0;
    qreal mediaWidth = 0.0;
    qreal mediaHeight = 0.0;
    qreal captionHeight = 0.0;
    qreal captionFontSize = 0.0;
    qreal totalHeight = 0.0;
};

MediaLayoutMetrics computeMediaLayout(qreal naturalWidth, qreal naturalHeight,
                                      qreal availableWidth, qreal requestedWidth,
                                      bool isWiki, bool hasCaption,
                                      bool clampBlockHeight = true);

QSizeF computeThumbnailPreviewSize(qreal naturalWidth, qreal naturalHeight);

class MediaImageStore : public QObject {
    Q_OBJECT

public:
    explicit MediaImageStore(QObject *parent = nullptr);
    ~MediaImageStore() override;

    Q_INVOKABLE void setNoteGeneration(int generation);

    Q_INVOKABLE QVariantMap requestMedia(const QString &fileUrl,
                                         const QString &freshnessKey,
                                         int noteGeneration,
                                         qreal availableWidth,
                                         qreal requestedWidth,
                                         bool isWiki,
                                         bool hasCaption,
                                         qreal devicePixelRatio,
                                         bool isVideo = false,
                                         bool clampBlockHeight = true);

    Q_INVOKABLE QVariantMap requestThumbnail(const QString &fileUrl,
                                             qreal devicePixelRatio = 1.0,
                                             bool isVideo = false);

    Q_INVOKABLE void cancelVideoThumbnails();

    Q_INVOKABLE QString previewImageUrl(const QString &cacheKey, const QSize &size,
                                        qreal devicePixelRatio, bool isVideo) const;

    QImage cachedImage(const QString &cacheKey) const;

    void onDecodeFinished(int noteGeneration,
                          const QString &freshnessKey,
                          const QString &requestedCacheKey,
                          const QString &finalCacheKey,
                          bool valid,
                          int naturalWidth,
                          int naturalHeight,
                          const QImage &image);

    void onThumbnailDecodeFinished(const QString &fileUrl,
                                   const QString &freshnessKey,
                                   const QString &requestedCacheKey,
                                   const QString &finalCacheKey,
                                   bool valid,
                                   int naturalWidth,
                                   int naturalHeight,
                                   const QImage &image);

    void onAsyncVideoDecoded(bool isThumbnail,
                             const QString &fileUrl,
                             const QString &freshnessKey,
                             int noteGeneration,
                             bool valid,
                             int naturalWidth,
                             int naturalHeight,
                             const QImage &image);

signals:
    void mediaUpdated(int noteGeneration, const QString &freshnessKey);
    void thumbnailUpdated(const QString &fileUrl);

private:
    struct MetaEntry {
        bool valid = false;
        int naturalWidth = 0;
        int naturalHeight = 0;
        bool isPlaceholder = false;
    };

    struct ImageEntry {
        QString key;
        QImage image;
        qsizetype bytes = 0;
    };

    struct VideoPosterJob {
        QString fileUrl;
        QUrl source;
        QString freshnessKey;
        int noteGeneration = 0;
        bool isThumbnail = false;
        qreal devicePixelRatio = 1.0;
    };

    void enqueueDecode(const QString &localPath,
                       const QString &freshnessKey,
                       const QString &cacheKey,
                       int noteGeneration,
                       int decodeWidth,
                       int decodeHeight,
                       qreal dpr,
                       bool metadataOnly,
                       qreal availableWidth,
                       qreal requestedWidth,
                       bool isWiki,
                       bool hasCaption,
                       bool clampBlockHeight);

    void enqueueThumbnailDecode(const QString &fileUrl,
                                const QString &localPath,
                                const QString &freshnessKey,
                                const QString &cacheKey,
                                int decodeWidth,
                                int decodeHeight,
                                qreal dpr);

    void ensureVideoExtractor();
    void enqueueVideoPoster(const QString &localPath,
                            const QString &freshnessKey,
                            int noteGeneration);
    void enqueueVideoThumbnail(const QString &fileUrl,
                               const QUrl &source,
                               const QString &freshnessKey,
                               qreal devicePixelRatio);
    void startNextVideoJob();
    void releaseVideoSource();
    void finishActiveVideoJob(const QImage &posterImage, int naturalWidth, int naturalHeight,
                              bool isPlaceholder = false);
    void failActiveVideoJob();
    void onVideoFrameChanged(const QVideoFrame &frame);
    void onVideoMetaDataChanged();
    void onVideoTimeout();

    // A decode waiting for its cloud-evicted file to download.
    struct CloudWaiter {
        enum Kind { Media, Thumbnail, VideoPoster, VideoThumbnail };
        Kind kind = Media;
        QString fileUrl;
        QString freshnessKey;
        QString cacheKey;
        int noteGeneration = 0;
    };

    // Returns true when `localPath` is downloading; the request is answered once it is local.
    bool waitForCloudFile(const QString &localPath, const CloudWaiter &waiter);
    void onCloudFileDownloaded(const QString &localPath, bool ok);

    void storeMetadata(const QString &freshnessKey, const MetaEntry &entry);
    void storeImage(const QString &freshnessKey, const QString &cacheKey, const QImage &image);
    void touchImage(const QString &cacheKey) const;
    void evictIfNeeded();

    static constexpr int kMaxMetaEntries = 512;
    static constexpr int kMaxImageEntries = 160;
    static constexpr int kMaxVideoQueue = 64;
    static constexpr int kVideoPosterTimeoutMs = 4000;
    static constexpr qsizetype kMaxCacheBytes = 192 * 1024 * 1024;

    int currentNoteGeneration_ = 0;
    std::shared_ptr<std::atomic<bool>> alive_ = std::make_shared<std::atomic<bool>>(true);
    QHash<QString, MetaEntry> metaCache_;
    QHash<QString, QString> latestImageKey_;
    QSet<QString> inFlight_;
    QHash<QString, QList<CloudWaiter>> cloudWaiters_;

    // Reusable silent QMediaPlayer + QVideoSink for bounded video poster extraction.
    QMediaPlayer *videoPlayer_ = nullptr;
    QVideoSink *videoSink_ = nullptr;
    QTimer *videoTimeoutTimer_ = nullptr;
    std::deque<VideoPosterJob> videoQueue_;
    QSet<QString> videoPendingKeys_;
    std::optional<VideoPosterJob> activeVideoJob_;
    bool activeVideoJobCancelled_ = false;
    QSize observedVideoMetaSize_;

    mutable std::list<ImageEntry> lruList_;
    mutable std::unordered_map<QString, std::list<ImageEntry>::iterator> lruIndex_;
    qsizetype cachedBytes_ = 0;
};

class RoundedMediaImage : public QQuickItem {
    Q_OBJECT

    Q_PROPERTY(QObject *store READ store WRITE setStore NOTIFY storeChanged)
    Q_PROPERTY(QString cacheKey READ cacheKey WRITE setCacheKey NOTIFY cacheKeyChanged)
    Q_PROPERTY(qreal cornerRadius READ cornerRadius WRITE setCornerRadius NOTIFY cornerRadiusChanged)
    Q_PROPERTY(int revision READ revision WRITE setRevision NOTIFY revisionChanged)
    Q_PROPERTY(bool preserveAspectFit READ preserveAspectFit WRITE setPreserveAspectFit NOTIFY preserveAspectFitChanged)
    Q_PROPERTY(bool preserveAspectCrop READ preserveAspectCrop WRITE setPreserveAspectCrop NOTIFY preserveAspectCropChanged)

public:
    explicit RoundedMediaImage(QQuickItem *parent = nullptr);

    QObject *store() const { return store_.data(); }
    void setStore(QObject *store);

    QString cacheKey() const { return cacheKey_; }
    void setCacheKey(const QString &key);

    qreal cornerRadius() const { return cornerRadius_; }
    void setCornerRadius(qreal radius);

    int revision() const { return revision_; }
    void setRevision(int rev);

    bool preserveAspectFit() const { return preserveAspectFit_; }
    void setPreserveAspectFit(bool fit);

    bool preserveAspectCrop() const { return preserveAspectCrop_; }
    void setPreserveAspectCrop(bool crop);

signals:
    void storeChanged();
    void cacheKeyChanged();
    void cornerRadiusChanged();
    void revisionChanged();
    void preserveAspectFitChanged();
    void preserveAspectCropChanged();

protected:
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
    QSGNode *updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *data) override;

private:
    QSGNode *updateSoftwarePaintNode(QSGNode *oldNode, QQuickWindow *window, const QRectF &bounds);

    QPointer<MediaImageStore> store_;
    QString cacheKey_;
    qreal cornerRadius_ = 10.0;
    int revision_ = 0;
    bool preserveAspectFit_ = false;
    bool preserveAspectCrop_ = false;
    bool imageDirty_ = true;
};

#endif // NOTES_QT_EDITOR_MEDIA_IMAGE_H
