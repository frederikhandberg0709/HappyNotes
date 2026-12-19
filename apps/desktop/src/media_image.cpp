#include "media_image.h"
#include "cloud_files.h"
#include "link_thumbnail.h"
#ifdef Q_OS_MACOS
#include "macos_video_thumbnail.h"
#endif
#include "media_viewer_scroll.h"
#include "trackpad_horizontal_swipe.h"
#include "web_media_drop.h"

#include <QBuffer>
#include <QColor>
#include <QCoreApplication>
#include <QDateTime>
#include <QFileInfo>
#include <QImageReader>
#include <QMediaMetaData>
#include <QMediaPlayer>
#include <QMetaObject>
#include <QPainter>
#include <QPainterPath>
#include <QQuickWindow>
#include <QRunnable>
#include <QSGGeometry>
#include <QSGGeometryNode>
#include <QSGMaterial>
#include <QSGMaterialShader>
#include <QSGRendererInterface>
#include <QSGSimpleTextureNode>
#include <QSGTexture>
#include <QThread>
#include <QThreadPool>
#include <QTransform>
#include <QUrl>
#include <QVideoFrame>
#include <QVideoSink>
#include <QtPlugin>
#include <QtQml/qqml.h>
#include <algorithm>
#include <cmath>
#include <cstring>

#ifdef Q_OS_MACOS
// Lets every QImageReader decode AVIF through ImageIO (see macos_image_io.mm).
Q_IMPORT_PLUGIN(MacImageIOPlugin)
#endif

void registerMediaQmlTypes()
{
    registerCloudFilesQmlType();
    qmlRegisterType<LinkThumbnailStore>("Notes.Editor", 1, 0, "LinkThumbnailStore");
    qmlRegisterType<MediaImageStore>("Notes.Editor", 1, 0, "MediaImageStore");
    qmlRegisterType<RoundedMediaImage>("Notes.Editor", 1, 0, "RoundedMediaImage");
    qmlRegisterType<MediaViewerScroll>("Notes.Editor", 1, 0, "MediaViewerScroll");
    qmlRegisterType<TrackpadHorizontalSwipe>("Notes.Editor", 1, 0, "TrackpadHorizontalSwipe");
    qmlRegisterType<WebMediaDropArea>("Notes.Editor", 1, 0, "WebMediaDropArea");
}

namespace {
constexpr qreal kProviderMaxWidth = 800.0;
constexpr qreal kProviderMaxHeight = 400.0;
constexpr qreal kMinExplicitWidth = 50.0;
constexpr qreal kMaxBlockHeight = 400.0;
constexpr qreal kBaseCaptionHeight = 25.0;
constexpr qreal kBaseCaptionFontSize = 13.0;
constexpr int kMaxVideoPosterWidth = 1200;
constexpr int kMaxVideoPosterHeight = 800;
constexpr int kFallbackVideoWidth = 640;
constexpr int kFallbackVideoHeight = 360;
constexpr qreal kThumbMaxWidth = 250.0;
constexpr qreal kThumbMaxHeight = 250.0;
constexpr qreal kThumbMinWidth = 100.0;
constexpr qreal kThumbMinHeight = 100.0;
constexpr qreal kThumbDefaultWidth = 200.0;
constexpr qreal kThumbDefaultHeight = 250.0;

QString buildImageCacheKey(const QString &freshnessKey, int decodeW, int decodeH)
{
    return freshnessKey + QLatin1Char('@') + QString::number(decodeW)
           + QLatin1Char('x') + QString::number(decodeH);
}

QSize computeThumbnailDecodeSize(const QSizeF &previewSize, int naturalWidth, int naturalHeight, qreal dpr)
{
    const qreal effectiveDpr = std::clamp<qreal>(dpr, 1.0, 4.0);
    const int natW = std::max(1, naturalWidth);
    const int natH = std::max(1, naturalHeight);
    const int targetW = std::max(1, std::min(natW, static_cast<int>(std::ceil(previewSize.width() * effectiveDpr))));
    const int targetH = std::max(1, std::min(natH, static_cast<int>(std::ceil(previewSize.height() * effectiveDpr))));
    return QSize(targetW, targetH);
}

QVariantMap makeThumbnailResponse(const QString &status,
                                  const QString &cacheKey,
                                  const QSizeF &previewSize,
                                  int naturalWidth = 0,
                                  int naturalHeight = 0)
{
    QVariantMap map;
    map.insert(QStringLiteral("status"), status);
    map.insert(QStringLiteral("cacheKey"), cacheKey);
    map.insert(QStringLiteral("previewWidth"), previewSize.width());
    map.insert(QStringLiteral("previewHeight"), previewSize.height());
    map.insert(QStringLiteral("naturalWidth"), naturalWidth);
    map.insert(QStringLiteral("naturalHeight"), naturalHeight);
    return map;
}

QString buildVideoPosterKey(const QString &freshnessKey)
{
    return QStringLiteral("video:") + freshnessKey;
}

constexpr int kMaxDecodeDimension = 4096;

QSize computeDecodeSize(const MediaLayoutMetrics &layout, qreal dpr)
{
    const qreal effectiveDpr = std::max<qreal>(1.0, dpr);
    const int natW = std::max(1, static_cast<int>(std::lround(layout.naturalWidth)));
    const int natH = std::max(1, static_cast<int>(std::lround(layout.naturalHeight)));
    int targetW = std::max(1, std::min(natW, static_cast<int>(std::ceil(layout.mediaWidth * effectiveDpr))));
    int targetH = std::max(1, std::min(natH, static_cast<int>(std::ceil(layout.mediaHeight * effectiveDpr))));
    const int longest = std::max(targetW, targetH);
    if (longest > kMaxDecodeDimension) {
        const qreal downscale = static_cast<qreal>(kMaxDecodeDimension) / static_cast<qreal>(longest);
        targetW = std::max(1, static_cast<int>(std::lround(targetW * downscale)));
        targetH = std::max(1, static_cast<int>(std::lround(targetH * downscale)));
    }
    return QSize(targetW, targetH);
}

QVariantMap makeLayoutResponse(const QString &status,
                               const QString &cacheKey,
                               const MediaLayoutMetrics &layout)
{
    QVariantMap map;
    map.insert(QStringLiteral("status"), status);
    map.insert(QStringLiteral("cacheKey"), cacheKey);
    map.insert(QStringLiteral("naturalWidth"), layout.naturalWidth);
    map.insert(QStringLiteral("naturalHeight"), layout.naturalHeight);
    map.insert(QStringLiteral("mediaWidth"), layout.mediaWidth);
    map.insert(QStringLiteral("mediaHeight"), layout.mediaHeight);
    map.insert(QStringLiteral("captionHeight"), layout.captionHeight);
    map.insert(QStringLiteral("captionFontSize"), layout.captionFontSize);
    map.insert(QStringLiteral("totalHeight"), layout.totalHeight);
    return map;
}

QImage buildVideoPlaceholder(int width, int height)
{
    const int w = std::max(64, std::min(width, kMaxVideoPosterWidth));
    const int h = std::max(64, std::min(height, kMaxVideoPosterHeight));
    QImage placeholder(w, h, QImage::Format_ARGB32_Premultiplied);
    placeholder.fill(QColor(34, 36, 42));
    return placeholder;
}

QImage orientVideoFrameImage(const QVideoFrame &frame)
{
    QImage image = frame.toImage();
    if (image.isNull())
        return {};

    if (frame.mirrored()) {
#if QT_VERSION >= QT_VERSION_CHECK(6, 9, 0)
        image = image.flipped(Qt::Horizontal);
#else
        image = image.mirrored(true, false);
#endif
    }

#if QT_VERSION >= QT_VERSION_CHECK(6, 7, 0)
    const int angle = static_cast<int>(frame.rotation());
#else
    const int angle = static_cast<int>(frame.rotationAngle());
#endif
    if (angle != 0) {
        QTransform transform;
        transform.rotate(static_cast<qreal>(angle));
        image = image.transformed(transform, Qt::SmoothTransformation);
    }
    return image;
}

QThreadPool *sharedMediaDecodePool()
{
    static QThreadPool *pool = nullptr;
    if (!pool) {
        pool = new QThreadPool();
        const int workers = std::clamp(QThread::idealThreadCount() / 2, 2, 6);
        pool->setMaxThreadCount(workers);
        qAddPostRoutine([]() {
            if (pool) {
                pool->clear();
                pool->waitForDone();
                delete pool;
                pool = nullptr;
            }
        });
    }
    return pool;
}

class ImageDecodeTask : public QRunnable {
public:
    ImageDecodeTask(QPointer<MediaImageStore> store,
                    std::shared_ptr<std::atomic<bool>> alive,
                    QString localPath,
                    QString freshnessKey,
                    QString requestedCacheKey,
                    int noteGeneration,
                    int requestedDecodeW,
                    int requestedDecodeH,
                    qreal dpr,
                    qreal availableWidth,
                    qreal requestedWidth,
                    bool isWiki,
                    bool hasCaption,
                    bool clampBlockHeight)
        : store_(std::move(store))
        , alive_(std::move(alive))
        , localPath_(std::move(localPath))
        , freshnessKey_(std::move(freshnessKey))
        , requestedCacheKey_(std::move(requestedCacheKey))
        , noteGeneration_(noteGeneration)
        , requestedDecodeW_(requestedDecodeW)
        , requestedDecodeH_(requestedDecodeH)
        , dpr_(dpr)
        , availableWidth_(availableWidth)
        , requestedWidth_(requestedWidth)
        , isWiki_(isWiki)
        , hasCaption_(hasCaption)
        , clampBlockHeight_(clampBlockHeight)
    {
        setAutoDelete(true);
    }

    void run() override
    {
        if (!alive_ || !alive_->load(std::memory_order_acquire))
            return;

        QImageReader reader(localPath_);
        reader.setAutoTransform(true);

        bool valid = false;
        int natW = 0;
        int natH = 0;
        QImage image;
        QString finalCacheKey = requestedCacheKey_;

        if (reader.canRead()) {
            const auto transform = reader.transformation();
            const bool swapsAxes = (transform & QImageIOHandler::TransformationRotate90) != 0;
            QSize headerSize = reader.size();
            if (headerSize.isValid() && !headerSize.isEmpty()) {
                QSize orientedSize = headerSize;
                if (swapsAxes)
                    orientedSize.transpose();
                natW = orientedSize.width();
                natH = orientedSize.height();

                int targetW = requestedDecodeW_;
                int targetH = requestedDecodeH_;
                if (targetW <= 0 || targetH <= 0) {
                    const auto layout = computeMediaLayout(
                        natW, natH, availableWidth_, requestedWidth_,
                        isWiki_, hasCaption_, clampBlockHeight_);
                    const QSize decodeSize = computeDecodeSize(layout, dpr_);
                    targetW = decodeSize.width();
                    targetH = decodeSize.height();
                    finalCacheKey = buildImageCacheKey(freshnessKey_, targetW, targetH);
                }

                QSize scaledForReader(targetW, targetH);
                if (swapsAxes)
                    scaledForReader.transpose();
                reader.setScaledSize(scaledForReader);

                image = reader.read();
                if (!image.isNull()) {
                    if (image.width() > targetW + 2 || image.height() > targetH + 2) {
                        image = image.scaled(targetW, targetH, Qt::KeepAspectRatio,
                                             Qt::SmoothTransformation);
                    }
                    image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
                    valid = true;
                }
            } else {
                // Format plugin does not expose size before full decode.
                image = reader.read();
                if (!image.isNull()) {
                    natW = image.width();
                    natH = image.height();
                    const auto layout = computeMediaLayout(
                        natW, natH, availableWidth_, requestedWidth_,
                        isWiki_, hasCaption_, clampBlockHeight_);
                    const QSize decodeSize = computeDecodeSize(layout, dpr_);
                    finalCacheKey = buildImageCacheKey(
                        freshnessKey_, decodeSize.width(), decodeSize.height());
                    if (image.width() > decodeSize.width() || image.height() > decodeSize.height()) {
                        image = image.scaled(decodeSize, Qt::KeepAspectRatio,
                                             Qt::SmoothTransformation);
                    }
                    image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
                    valid = true;
                }
            }
        }

        if (!alive_->load(std::memory_order_acquire))
            return;

        QCoreApplication *app = QCoreApplication::instance();
        if (!app)
            return;

        QMetaObject::invokeMethod(
            app,
            [target = std::move(store_),
             alive = std::move(alive_),
             freshnessKey = freshnessKey_,
             requestedCacheKey = requestedCacheKey_,
             finalCacheKey,
             noteGeneration = noteGeneration_,
             valid,
             natW,
             natH,
             image]() mutable {
                if (!alive || !alive->load(std::memory_order_acquire) || !target)
                    return;
                target->onDecodeFinished(
                    noteGeneration,
                    freshnessKey,
                    requestedCacheKey,
                    finalCacheKey,
                    valid,
                    natW,
                    natH,
                    image);
            },
            Qt::QueuedConnection);
    }

private:
    QPointer<MediaImageStore> store_;
    std::shared_ptr<std::atomic<bool>> alive_;
    QString localPath_;
    QString freshnessKey_;
    QString requestedCacheKey_;
    int noteGeneration_;
    int requestedDecodeW_;
    int requestedDecodeH_;
    qreal dpr_;
    qreal availableWidth_;
    qreal requestedWidth_;
    bool isWiki_;
    bool hasCaption_;
    bool clampBlockHeight_;
};

#ifdef Q_OS_MACOS
class MacOsVideoThumbnailTask : public QRunnable {
public:
    MacOsVideoThumbnailTask(QPointer<MediaImageStore> store,
                            std::shared_ptr<std::atomic<bool>> alive,
                            bool isThumbnail,
                            QString fileUrl,
                            QString localPath,
                            QString freshnessKey,
                            int noteGeneration,
                            int maxWidth,
                            int maxHeight)
        : store_(std::move(store))
        , alive_(std::move(alive))
        , isThumbnail_(isThumbnail)
        , fileUrl_(std::move(fileUrl))
        , localPath_(std::move(localPath))
        , freshnessKey_(std::move(freshnessKey))
        , noteGeneration_(noteGeneration)
        , maxWidth_(maxWidth)
        , maxHeight_(maxHeight)
    {
        setAutoDelete(true);
    }

    void run() override
    {
        if (!alive_ || !alive_->load(std::memory_order_acquire))
            return;

        QImage image;
        int natW = 0;
        int natH = 0;
        const bool valid = extractMacOsVideoFrame(
            localPath_, maxWidth_, maxHeight_, &image, &natW, &natH);

        if (!alive_->load(std::memory_order_acquire))
            return;

        QCoreApplication *app = QCoreApplication::instance();
        if (!app)
            return;

        QMetaObject::invokeMethod(
            app,
            [target = std::move(store_),
             alive = std::move(alive_),
             isThumbnail = isThumbnail_,
             fileUrl = fileUrl_,
             freshnessKey = freshnessKey_,
             noteGeneration = noteGeneration_,
             valid,
             natW,
             natH,
             image]() mutable {
                if (!alive || !alive->load(std::memory_order_acquire) || !target)
                    return;
                target->onAsyncVideoDecoded(
                    isThumbnail,
                    fileUrl,
                    freshnessKey,
                    noteGeneration,
                    valid,
                    natW,
                    natH,
                    image);
            },
            Qt::QueuedConnection);
    }

private:
    QPointer<MediaImageStore> store_;
    std::shared_ptr<std::atomic<bool>> alive_;
    bool isThumbnail_;
    QString fileUrl_;
    QString localPath_;
    QString freshnessKey_;
    int noteGeneration_;
    int maxWidth_;
    int maxHeight_;
};
#endif

class ThumbnailDecodeTask : public QRunnable {
public:
    ThumbnailDecodeTask(QPointer<MediaImageStore> store,
                        std::shared_ptr<std::atomic<bool>> alive,
                        QString fileUrl,
                        QString localPath,
                        QString freshnessKey,
                        QString requestedCacheKey,
                        int requestedDecodeW,
                        int requestedDecodeH,
                        qreal dpr)
        : store_(std::move(store))
        , alive_(std::move(alive))
        , fileUrl_(std::move(fileUrl))
        , localPath_(std::move(localPath))
        , freshnessKey_(std::move(freshnessKey))
        , requestedCacheKey_(std::move(requestedCacheKey))
        , requestedDecodeW_(requestedDecodeW)
        , requestedDecodeH_(requestedDecodeH)
        , dpr_(dpr)
    {
        setAutoDelete(true);
    }

    void run() override
    {
        if (!alive_ || !alive_->load(std::memory_order_acquire))
            return;

        QImageReader reader(localPath_);
        reader.setAutoTransform(true);

        bool valid = false;
        int natW = 0;
        int natH = 0;
        QImage image;
        QString finalCacheKey = requestedCacheKey_;

        if (reader.canRead()) {
            const auto transform = reader.transformation();
            const bool swapsAxes = (transform & QImageIOHandler::TransformationRotate90) != 0;
            QSize headerSize = reader.size();
            if (headerSize.isValid() && !headerSize.isEmpty()) {
                QSize orientedSize = headerSize;
                if (swapsAxes)
                    orientedSize.transpose();
                natW = orientedSize.width();
                natH = orientedSize.height();

                int targetW = requestedDecodeW_;
                int targetH = requestedDecodeH_;
                if (targetW <= 0 || targetH <= 0) {
                    const QSizeF previewSize = computeThumbnailPreviewSize(natW, natH);
                    const QSize decodeSize = computeThumbnailDecodeSize(previewSize, natW, natH, dpr_);
                    targetW = decodeSize.width();
                    targetH = decodeSize.height();
                    finalCacheKey = buildImageCacheKey(freshnessKey_, targetW, targetH);
                }

                QSize scaledForReader(targetW, targetH);
                if (swapsAxes)
                    scaledForReader.transpose();
                reader.setScaledSize(scaledForReader);

                image = reader.read();
                if (!image.isNull()) {
                    if (image.width() > targetW + 2 || image.height() > targetH + 2) {
                        image = image.scaled(targetW, targetH, Qt::KeepAspectRatio,
                                             Qt::SmoothTransformation);
                    }
                    image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
                    valid = true;
                }
            } else {
                image = reader.read();
                if (!image.isNull()) {
                    natW = image.width();
                    natH = image.height();
                    const QSizeF previewSize = computeThumbnailPreviewSize(natW, natH);
                    const QSize decodeSize = computeThumbnailDecodeSize(previewSize, natW, natH, dpr_);
                    finalCacheKey = buildImageCacheKey(
                        freshnessKey_, decodeSize.width(), decodeSize.height());
                    if (image.width() > decodeSize.width() || image.height() > decodeSize.height()) {
                        image = image.scaled(decodeSize, Qt::KeepAspectRatio,
                                             Qt::SmoothTransformation);
                    }
                    image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
                    valid = true;
                }
            }
        }

        if (!alive_->load(std::memory_order_acquire))
            return;

        QCoreApplication *app = QCoreApplication::instance();
        if (!app)
            return;

        QMetaObject::invokeMethod(
            app,
            [target = std::move(store_),
             alive = std::move(alive_),
             fileUrl = fileUrl_,
             freshnessKey = freshnessKey_,
             requestedCacheKey = requestedCacheKey_,
             finalCacheKey,
             valid,
             natW,
             natH,
             image]() mutable {
                if (!alive || !alive->load(std::memory_order_acquire) || !target)
                    return;
                target->onThumbnailDecodeFinished(
                    fileUrl,
                    freshnessKey,
                    requestedCacheKey,
                    finalCacheKey,
                    valid,
                    natW,
                    natH,
                    image);
            },
            Qt::QueuedConnection);
    }

private:
    QPointer<MediaImageStore> store_;
    std::shared_ptr<std::atomic<bool>> alive_;
    QString fileUrl_;
    QString localPath_;
    QString freshnessKey_;
    QString requestedCacheKey_;
    int requestedDecodeW_;
    int requestedDecodeH_;
    qreal dpr_;
};
} // namespace

MediaLayoutMetrics computeMediaLayout(qreal naturalWidth, qreal naturalHeight,
                                      qreal availableWidth, qreal requestedWidth,
                                      bool isWiki, bool hasCaption,
                                      bool clampBlockHeight)
{
    MediaLayoutMetrics out;
    if (naturalWidth <= 0.0 || naturalHeight <= 0.0 || availableWidth <= 0.0)
        return out;

    out.naturalWidth = naturalWidth;
    out.naturalHeight = naturalHeight;

    const qreal providerScale = std::min({
        qreal(1.0),
        kProviderMaxWidth / naturalWidth,
        kProviderMaxHeight / naturalHeight,
    });
    const qreal baseMediaW = naturalWidth * providerScale;
    const qreal baseMediaH = naturalHeight * providerScale;
    const qreal baseCaptionH = hasCaption ? kBaseCaptionHeight : 0.0;
    const qreal baseTotalH = baseMediaH + baseCaptionH;

    qreal desiredW = 0.0;
    if (isWiki && requestedWidth <= 0.0) {
        desiredW = std::min(baseMediaW, availableWidth);
    } else if (isWiki && requestedWidth > 0.0) {
        desiredW = std::min(std::max(requestedWidth, kMinExplicitWidth), availableWidth);
    } else {
        desiredW = std::min(std::max(baseMediaW, kMinExplicitWidth), availableWidth);
    }

    qreal scale = desiredW / baseMediaW;
    if (clampBlockHeight && baseTotalH * scale > kMaxBlockHeight)
        scale = kMaxBlockHeight / baseTotalH;

    out.mediaWidth = baseMediaW * scale;
    out.mediaHeight = baseMediaH * scale;
    out.captionHeight = baseCaptionH * scale;
    out.captionFontSize = hasCaption ? std::max<qreal>(1.0, kBaseCaptionFontSize * scale) : 0.0;
    out.totalHeight = out.mediaHeight + out.captionHeight;
    return out;
}

QSizeF computeThumbnailPreviewSize(qreal naturalWidth, qreal naturalHeight)
{
    if (naturalWidth <= 0.0 || naturalHeight <= 0.0)
        return QSizeF(kThumbDefaultWidth, kThumbDefaultHeight);

    qreal width = naturalWidth;
    qreal height = naturalHeight;

    const qreal widthRatio = kThumbMaxWidth / width;
    const qreal heightRatio = kThumbMaxHeight / height;
    if (widthRatio < 1.0 || heightRatio < 1.0) {
        const qreal scaleDown = std::min(widthRatio, heightRatio);
        width *= scaleDown;
        height *= scaleDown;
    }

    if (width < kThumbMinWidth && height < kThumbMinHeight) {
        const qreal widthScaleUp = kThumbMinWidth / width;
        const qreal heightScaleUp = kThumbMinHeight / height;
        const qreal scaleUp = std::max(widthScaleUp, heightScaleUp);
        width *= scaleUp;
        height *= scaleUp;

        const qreal safeScale = std::min(kThumbMaxWidth / width, kThumbMaxHeight / height);
        if (safeScale < 1.0) {
            width *= safeScale;
            height *= safeScale;
        }
    }

    return QSizeF(width, height);
}

MediaImageStore::MediaImageStore(QObject *parent)
    : QObject(parent)
{
    connect(CloudFiles::instance(), &CloudFiles::fileDownloaded,
            this, &MediaImageStore::onCloudFileDownloaded);
}

MediaImageStore::~MediaImageStore()
{
    if (alive_)
        alive_->store(false, std::memory_order_release);
    releaseVideoSource();
    videoQueue_.clear();
    videoPendingKeys_.clear();
    activeVideoJob_.reset();
}

void MediaImageStore::setNoteGeneration(int generation)
{
    if (currentNoteGeneration_ == generation)
        return;
    currentNoteGeneration_ = generation;
    inFlight_.clear();

    // Drop stale note video poster jobs from previous notes while keeping thumbnail jobs intact.
    auto it = videoQueue_.begin();
    while (it != videoQueue_.end()) {
        if (!it->isThumbnail) {
            videoPendingKeys_.remove(it->freshnessKey);
            it = videoQueue_.erase(it);
        } else {
            ++it;
        }
    }
    if (activeVideoJob_.has_value()
        && !activeVideoJob_->isThumbnail
        && activeVideoJob_->noteGeneration != generation) {
        activeVideoJob_.reset();
        releaseVideoSource();
        if (!videoQueue_.empty()) {
            QMetaObject::invokeMethod(
                this, &MediaImageStore::startNextVideoJob, Qt::QueuedConnection);
        }
    }
}

QVariantMap MediaImageStore::requestMedia(const QString &fileUrl,
                                          const QString &freshnessKey,
                                          int noteGeneration,
                                          qreal availableWidth,
                                          qreal requestedWidth,
                                          bool isWiki,
                                          bool hasCaption,
                                          qreal devicePixelRatio,
                                          bool isVideo,
                                          bool clampBlockHeight)
{
    if (freshnessKey.isEmpty() || availableWidth <= 0.0)
        return makeLayoutResponse(QStringLiteral("failed"), {}, {});

    const QUrl url(fileUrl);
    const QString localPath = url.isLocalFile() ? url.toLocalFile() : fileUrl;
    if (localPath.isEmpty())
        return makeLayoutResponse(QStringLiteral("failed"), {}, {});

    if (isVideo) {
        const QString posterKey = buildVideoPosterKey(freshnessKey);
        const auto metaIt = metaCache_.constFind(freshnessKey);
        if (metaIt != metaCache_.constEnd() && metaIt->valid
            && lruIndex_.find(posterKey) != lruIndex_.end()) {
            const MediaLayoutMetrics layout = computeMediaLayout(
                metaIt->naturalWidth, metaIt->naturalHeight,
                availableWidth, requestedWidth, isWiki, hasCaption, clampBlockHeight);
            touchImage(posterKey);
            auto response = makeLayoutResponse(QStringLiteral("ready"), posterKey, layout);
            response.insert(QStringLiteral("isPlaceholder"), metaIt->isPlaceholder);
            return response;
        }

        enqueueVideoPoster(localPath, freshnessKey, noteGeneration);
        return makeLayoutResponse(QStringLiteral("loading"), {}, {});
    }

    const auto metaIt = metaCache_.constFind(freshnessKey);
    if (metaIt != metaCache_.constEnd()) {
        if (!metaIt->valid)
            return makeLayoutResponse(QStringLiteral("failed"), {}, {});

        const MediaLayoutMetrics layout = computeMediaLayout(
            metaIt->naturalWidth, metaIt->naturalHeight,
            availableWidth, requestedWidth, isWiki, hasCaption, clampBlockHeight);
        const QSize decodeSize = computeDecodeSize(layout, devicePixelRatio);
        const QString cacheKey = buildImageCacheKey(
            freshnessKey, decodeSize.width(), decodeSize.height());

        if (lruIndex_.find(cacheKey) != lruIndex_.end()) {
            touchImage(cacheKey);
            return makeLayoutResponse(QStringLiteral("ready"), cacheKey, layout);
        }

        // Reuse an already-cached higher-or-equal resolution bitmap for this asset
        // instead of redundantly decoding a smaller copy (GPU mipmaps downsample cleanly).
        const QString fallbackKey = latestImageKey_.value(freshnessKey);
        const auto fallbackIt = !fallbackKey.isEmpty() ? lruIndex_.find(fallbackKey) : lruIndex_.end();
        if (fallbackIt != lruIndex_.end()) {
            const QSize cachedSize = fallbackIt->second->image.size();
            if (cachedSize.width() >= decodeSize.width()
                && cachedSize.height() >= decodeSize.height()) {
                touchImage(fallbackKey);
                return makeLayoutResponse(QStringLiteral("ready"), fallbackKey, layout);
            }
        }

        // Metadata is known; decode the exact scaled bitmap off the GUI thread.
        enqueueDecode(localPath, freshnessKey, cacheKey, noteGeneration,
                      decodeSize.width(), decodeSize.height(), devicePixelRatio,
                      false, availableWidth, requestedWidth, isWiki, hasCaption,
                      clampBlockHeight);

        // Reuse the previous decoded resolution for this asset while resizing so
        // the preview scales smoothly without flashing back to raw Markdown.
        if (fallbackIt != lruIndex_.end()) {
            touchImage(fallbackKey);
            return makeLayoutResponse(QStringLiteral("ready"), fallbackKey, layout);
        }
        return makeLayoutResponse(QStringLiteral("loading"), cacheKey, layout);
    }

    const QString probeKey = QStringLiteral("meta:") + freshnessKey;
    enqueueDecode(localPath, freshnessKey, probeKey, noteGeneration,
                  0, 0, devicePixelRatio, true,
                  availableWidth, requestedWidth, isWiki, hasCaption,
                  clampBlockHeight);
    return makeLayoutResponse(QStringLiteral("loading"), {}, {});
}

QVariantMap MediaImageStore::requestThumbnail(const QString &fileUrl,
                                              qreal devicePixelRatio,
                                              bool isVideo)
{
    const QSizeF defaultSize(kThumbDefaultWidth, kThumbDefaultHeight);
    if (fileUrl.isEmpty())
        return makeThumbnailResponse(QStringLiteral("failed"), {}, defaultSize);

    const QUrl url(fileUrl);
    const bool remoteVideo = isVideo && (url.scheme() == QLatin1String("http")
                                        || url.scheme() == QLatin1String("https"));
    const QString localPath = url.isLocalFile() ? url.toLocalFile() : fileUrl;
    QString freshnessKey = QStringLiteral("thumb:") + fileUrl;
    if (!remoteVideo) {
        const QFileInfo info(localPath);
        if (!info.exists() || !info.isFile())
            return makeThumbnailResponse(QStringLiteral("failed"), {}, defaultSize);

        const QString canonical = info.canonicalFilePath().isEmpty() ? localPath : info.canonicalFilePath();
        freshnessKey = QStringLiteral("thumb:") + canonical
                       + QLatin1Char('|') + QString::number(info.size())
                       + QLatin1Char('|') + QString::number(info.lastModified().toMSecsSinceEpoch());
    }

    if (isVideo) {
        const QUrl source = remoteVideo ? url : QUrl::fromLocalFile(localPath);
        const QString posterKey = buildVideoPosterKey(freshnessKey);
        const auto metaIt = metaCache_.constFind(freshnessKey);
        if (metaIt != metaCache_.constEnd()) {
            if (!metaIt->valid)
                return makeThumbnailResponse(QStringLiteral("failed"), {}, defaultSize);

            const QSizeF previewSize = computeThumbnailPreviewSize(
                metaIt->naturalWidth, metaIt->naturalHeight);
            if (lruIndex_.find(posterKey) != lruIndex_.end()) {
                touchImage(posterKey);
                return makeThumbnailResponse(
                    QStringLiteral("ready"), posterKey, previewSize,
                    metaIt->naturalWidth, metaIt->naturalHeight);
            }

            enqueueVideoThumbnail(fileUrl, source, freshnessKey, devicePixelRatio);
            return makeThumbnailResponse(
                QStringLiteral("loading"), {}, previewSize,
                metaIt->naturalWidth, metaIt->naturalHeight);
        }

        enqueueVideoThumbnail(fileUrl, source, freshnessKey, devicePixelRatio);
        return makeThumbnailResponse(QStringLiteral("loading"), {}, defaultSize);
    }

    const auto metaIt = metaCache_.constFind(freshnessKey);
    if (metaIt != metaCache_.constEnd()) {
        if (!metaIt->valid)
            return makeThumbnailResponse(QStringLiteral("failed"), {}, defaultSize);

        const QSizeF previewSize = computeThumbnailPreviewSize(metaIt->naturalWidth, metaIt->naturalHeight);
        const QSize decodeSize = computeThumbnailDecodeSize(
            previewSize, metaIt->naturalWidth, metaIt->naturalHeight, devicePixelRatio);
        const QString cacheKey = buildImageCacheKey(
            freshnessKey, decodeSize.width(), decodeSize.height());

        if (lruIndex_.find(cacheKey) != lruIndex_.end()) {
            touchImage(cacheKey);
            return makeThumbnailResponse(
                QStringLiteral("ready"), cacheKey, previewSize, metaIt->naturalWidth, metaIt->naturalHeight);
        }

        enqueueThumbnailDecode(
            fileUrl, localPath, freshnessKey, cacheKey,
            decodeSize.width(), decodeSize.height(), devicePixelRatio);
        return makeThumbnailResponse(
            QStringLiteral("loading"), cacheKey, previewSize, metaIt->naturalWidth, metaIt->naturalHeight);
    }

    const QString probeKey = QStringLiteral("thumbmeta:") + freshnessKey;
    enqueueThumbnailDecode(fileUrl, localPath, freshnessKey, probeKey, 0, 0, devicePixelRatio);
    return makeThumbnailResponse(QStringLiteral("loading"), {}, defaultSize);
}

void MediaImageStore::cancelVideoThumbnails()
{
    auto it = videoQueue_.begin();
    while (it != videoQueue_.end()) {
        if (it->isThumbnail) {
            videoPendingKeys_.remove(it->freshnessKey);
            it = videoQueue_.erase(it);
        } else {
            ++it;
        }
    }

    if (activeVideoJob_.has_value() && activeVideoJob_->isThumbnail) {
        if (videoPlayer_ && videoPlayer_->mediaStatus() == QMediaPlayer::LoadingMedia) {
            // Defer teardown until AVFoundation finishes its async load to avoid
            // use-after-free in AVFCore's loadValuesAsynchronously completion block.
            activeVideoJobCancelled_ = true;
            return;
        }
        activeVideoJob_.reset();
        activeVideoJobCancelled_ = false;
        releaseVideoSource();
        if (!videoQueue_.empty()) {
            QMetaObject::invokeMethod(
                this, &MediaImageStore::startNextVideoJob, Qt::QueuedConnection);
        }
    }
}

QImage MediaImageStore::cachedImage(const QString &cacheKey) const
{
    auto it = lruIndex_.find(cacheKey);
    if (it == lruIndex_.end())
        return {};
    touchImage(cacheKey);
    return it->second->image;
}

QString MediaImageStore::previewImageUrl(const QString &cacheKey, const QSize &size,
                                        qreal devicePixelRatio, bool isVideo) const
{
    const QSize bounds = (size * devicePixelRatio).boundedTo(QSize(500, 500));
    if (bounds.isEmpty())
        return {};

    QImage image = cachedImage(cacheKey);
    if (image.isNull() && !isVideo)
        return {};
    if (image.isNull())
        image = buildVideoPlaceholder(bounds.width(), bounds.height());
    if (image.width() > bounds.width() || image.height() > bounds.height())
        image = image.scaled(bounds, Qt::KeepAspectRatio, Qt::SmoothTransformation);

    QImage preview(image.size(), QImage::Format_ARGB32_Premultiplied);
    preview.fill(Qt::transparent);
    {
        QPainter painter(&preview);
        painter.setRenderHint(QPainter::Antialiasing);
        // Match the Markdown editor's 10-point radius in the encoded bitmap.
        const qreal radius = 10.0 * std::min(qreal(image.width()) / size.width(),
                                             qreal(image.height()) / size.height());
        QPainterPath clipPath;
        clipPath.addRoundedRect(QRectF(preview.rect()), radius, radius);
        painter.setClipPath(clipPath);
        painter.drawImage(preview.rect(), image);

        if (isVideo) {
            painter.setPen(Qt::NoPen);
            const QPointF center(preview.width() / 2.0, preview.height() / 2.0);
            const qreal badgeRadius = std::min(preview.width(), preview.height()) * 0.18;
            painter.setBrush(QColor(0, 0, 0, 150));
            painter.drawEllipse(center, badgeRadius, badgeRadius);
            painter.setBrush(Qt::white);
            painter.drawPolygon(QPolygonF()
                << center + QPointF(-0.25, -0.5) * badgeRadius
                << center + QPointF(0.55, 0) * badgeRadius
                << center + QPointF(-0.25, 0.5) * badgeRadius);
        }
    }

    QByteArray bytes;
    QBuffer buffer(&bytes);
    if (!buffer.open(QIODevice::WriteOnly) || !preview.save(&buffer, "PNG"))
        return {};
    return QStringLiteral("data:image/png;base64,") + QString::fromLatin1(bytes.toBase64());
}

void MediaImageStore::onDecodeFinished(int noteGeneration,
                                       const QString &freshnessKey,
                                       const QString &requestedCacheKey,
                                       const QString &finalCacheKey,
                                       bool valid,
                                       int naturalWidth,
                                       int naturalHeight,
                                       const QImage &image)
{
    inFlight_.remove(requestedCacheKey);
    inFlight_.remove(finalCacheKey);

    if (noteGeneration != currentNoteGeneration_)
        return;

    storeMetadata(freshnessKey, MetaEntry{valid, naturalWidth, naturalHeight});
    if (valid && !image.isNull() && !finalCacheKey.isEmpty())
        storeImage(freshnessKey, finalCacheKey, image);

    emit mediaUpdated(noteGeneration, freshnessKey);
}

void MediaImageStore::onThumbnailDecodeFinished(const QString &fileUrl,
                                                const QString &freshnessKey,
                                                const QString &requestedCacheKey,
                                                const QString &finalCacheKey,
                                                bool valid,
                                                int naturalWidth,
                                                int naturalHeight,
                                                const QImage &image)
{
    inFlight_.remove(requestedCacheKey);
    inFlight_.remove(finalCacheKey);

    storeMetadata(freshnessKey, MetaEntry{valid, naturalWidth, naturalHeight});
    if (valid && !image.isNull() && !finalCacheKey.isEmpty())
        storeImage(freshnessKey, finalCacheKey, image);

    emit thumbnailUpdated(fileUrl);
}

void MediaImageStore::onAsyncVideoDecoded(bool isThumbnail,
                                          const QString &fileUrl,
                                          const QString &freshnessKey,
                                          int noteGeneration,
                                          bool valid,
                                          int naturalWidth,
                                          int naturalHeight,
                                          const QImage &image)
{
    const QString posterKey = buildVideoPosterKey(freshnessKey);
    inFlight_.remove(posterKey);

    if (isThumbnail) {
        if (valid && !image.isNull() && naturalWidth > 0 && naturalHeight > 0) {
            storeMetadata(freshnessKey, MetaEntry{true, naturalWidth, naturalHeight});
            storeImage(freshnessKey, posterKey, image);
        } else {
            storeMetadata(freshnessKey, MetaEntry{false, 0, 0});
        }
        emit thumbnailUpdated(fileUrl);
        return;
    }

    if (noteGeneration != currentNoteGeneration_)
        return;

    if (valid && !image.isNull() && naturalWidth > 0 && naturalHeight > 0) {
        storeMetadata(freshnessKey, MetaEntry{true, naturalWidth, naturalHeight, false});
        storeImage(freshnessKey, posterKey, image);
    } else {
        const int w = naturalWidth > 0 ? naturalWidth : kFallbackVideoWidth;
        const int h = naturalHeight > 0 ? naturalHeight : kFallbackVideoHeight;
        storeMetadata(freshnessKey, MetaEntry{true, w, h, true});
        storeImage(freshnessKey, posterKey, buildVideoPlaceholder(w, h));
    }
    emit mediaUpdated(noteGeneration, freshnessKey);
}

void MediaImageStore::ensureVideoExtractor()
{
    if (videoPlayer_)
        return;

    videoSink_ = new QVideoSink(this);
    videoPlayer_ = new QMediaPlayer(this);
    // Keep poster extraction completely silent with audio detached.
    videoPlayer_->setAudioOutput(nullptr);
    videoPlayer_->setVideoSink(videoSink_);

    videoTimeoutTimer_ = new QTimer(this);
    videoTimeoutTimer_->setSingleShot(true);

    connect(videoSink_, &QVideoSink::videoFrameChanged,
            this, &MediaImageStore::onVideoFrameChanged);
    connect(videoPlayer_, &QMediaPlayer::metaDataChanged,
            this, &MediaImageStore::onVideoMetaDataChanged);
    connect(videoPlayer_, &QMediaPlayer::errorOccurred,
            this, [this](QMediaPlayer::Error error, const QString &) {
                if (error != QMediaPlayer::NoError && activeVideoJob_.has_value())
                    failActiveVideoJob();
            });
    connect(videoPlayer_, &QMediaPlayer::mediaStatusChanged,
            this, [this](QMediaPlayer::MediaStatus status) {
                if (!activeVideoJob_.has_value())
                    return;
                if (activeVideoJobCancelled_ && status != QMediaPlayer::LoadingMedia) {
                    activeVideoJob_.reset();
                    activeVideoJobCancelled_ = false;
                    releaseVideoSource();
                    QMetaObject::invokeMethod(
                        this, &MediaImageStore::startNextVideoJob, Qt::QueuedConnection);
                    return;
                }
                if (status == QMediaPlayer::LoadedMedia) {
                    if (videoPlayer_->playbackState() != QMediaPlayer::PlayingState)
                        videoPlayer_->play();
                } else if (status == QMediaPlayer::InvalidMedia
                           || status == QMediaPlayer::EndOfMedia) {
                    failActiveVideoJob();
                }
            });
    connect(videoTimeoutTimer_, &QTimer::timeout,
            this, &MediaImageStore::onVideoTimeout);
}

void MediaImageStore::enqueueVideoPoster(const QString &localPath,
                                         const QString &freshnessKey,
                                         int noteGeneration)
{
    if (waitForCloudFile(localPath, {CloudWaiter::VideoPoster, {}, freshnessKey, {}, noteGeneration}))
        return;
#ifdef Q_OS_MACOS
    const QString posterKey = buildVideoPosterKey(freshnessKey);
    if (inFlight_.contains(posterKey))
        return;
    inFlight_.insert(posterKey);
    auto *task = new MacOsVideoThumbnailTask(
        this,
        alive_,
        false,
        {},
        localPath,
        freshnessKey,
        noteGeneration,
        kMaxVideoPosterWidth,
        kMaxVideoPosterHeight);
    sharedMediaDecodePool()->start(task);
    return;
#endif

    if (videoPendingKeys_.contains(freshnessKey))
        return;
    if (activeVideoJob_.has_value() && activeVideoJob_->freshnessKey == freshnessKey)
        return;
    if (static_cast<int>(videoQueue_.size()) >= kMaxVideoQueue)
        return;

    videoPendingKeys_.insert(freshnessKey);
    videoQueue_.push_back(VideoPosterJob{
        {}, QUrl::fromLocalFile(localPath), freshnessKey, noteGeneration, false, 1.0});
    if (!activeVideoJob_.has_value())
        startNextVideoJob();
}

void MediaImageStore::enqueueVideoThumbnail(const QString &fileUrl,
                                            const QUrl &source,
                                            const QString &freshnessKey,
                                            qreal devicePixelRatio)
{
    if (source.isLocalFile()
        && waitForCloudFile(source.toLocalFile(),
                            {CloudWaiter::VideoThumbnail, fileUrl, freshnessKey, {}, 0})) {
        return;
    }
#ifdef Q_OS_MACOS
    if (source.isLocalFile()) {
        const QString posterKey = buildVideoPosterKey(freshnessKey);
        if (inFlight_.contains(posterKey))
            return;
        inFlight_.insert(posterKey);
        const qreal effectiveDpr = std::clamp<qreal>(devicePixelRatio, 2.0, 4.0);
        const int maxW = std::max(1, static_cast<int>(std::ceil(kThumbMaxWidth * effectiveDpr)));
        const int maxH = std::max(1, static_cast<int>(std::ceil(kThumbMaxHeight * effectiveDpr)));
        auto *task = new MacOsVideoThumbnailTask(
            this,
            alive_,
            true,
            fileUrl,
            source.toLocalFile(),
            freshnessKey,
            0,
            maxW,
            maxH);
        sharedMediaDecodePool()->start(task);
        return;
    }
#endif

    if (activeVideoJob_.has_value()
        && activeVideoJob_->isThumbnail
        && !activeVideoJobCancelled_
        && activeVideoJob_->freshnessKey == freshnessKey) {
        return;
    }
    if (videoPendingKeys_.contains(freshnessKey))
        return;

    if (static_cast<int>(videoQueue_.size()) >= kMaxVideoQueue)
        return;

    videoPendingKeys_.insert(freshnessKey);
    videoQueue_.push_back(
        VideoPosterJob{fileUrl, source, freshnessKey, 0, true, devicePixelRatio});
    if (!activeVideoJob_.has_value())
        startNextVideoJob();
}

void MediaImageStore::startNextVideoJob()
{
    if (activeVideoJob_.has_value())
        return;

    while (!videoQueue_.empty()) {
        VideoPosterJob next = std::move(videoQueue_.front());
        videoQueue_.pop_front();
        videoPendingKeys_.remove(next.freshnessKey);

        if (!next.isThumbnail && next.noteGeneration != currentNoteGeneration_)
            continue;

        const QString posterKey = buildVideoPosterKey(next.freshnessKey);
        if (lruIndex_.find(posterKey) != lruIndex_.end()) {
            if (next.isThumbnail)
                emit thumbnailUpdated(next.fileUrl);
            continue;
        }

        ensureVideoExtractor();
        activeVideoJob_ = std::move(next);
        activeVideoJobCancelled_ = false;
        observedVideoMetaSize_ = QSize();

        videoPlayer_->setAudioOutput(nullptr);
        videoPlayer_->setSource(activeVideoJob_->source);
        videoPlayer_->setPosition(0);
        videoPlayer_->play();
        videoTimeoutTimer_->start(kVideoPosterTimeoutMs);
        return;
    }
}

void MediaImageStore::releaseVideoSource()
{
    if (videoTimeoutTimer_)
        videoTimeoutTimer_->stop();
    if (videoPlayer_) {
        videoPlayer_->stop();
        videoPlayer_->setSource(QUrl());
    }
}

void MediaImageStore::finishActiveVideoJob(const QImage &posterImage,
                                           int naturalWidth,
                                           int naturalHeight,
                                           bool isPlaceholder)
{
    if (!activeVideoJob_.has_value())
        return;

    const VideoPosterJob job = *activeVideoJob_;
    const bool wasCancelled = activeVideoJobCancelled_;
    activeVideoJob_.reset();
    activeVideoJobCancelled_ = false;
    releaseVideoSource();

    if (wasCancelled) {
        QMetaObject::invokeMethod(this, &MediaImageStore::startNextVideoJob, Qt::QueuedConnection);
        return;
    }

    if (job.isThumbnail) {
        if (!posterImage.isNull() && naturalWidth > 0 && naturalHeight > 0) {
            const QString posterKey = buildVideoPosterKey(job.freshnessKey);
            storeMetadata(job.freshnessKey, MetaEntry{true, naturalWidth, naturalHeight});
            storeImage(job.freshnessKey, posterKey, posterImage);
        } else {
            storeMetadata(job.freshnessKey, MetaEntry{false, 0, 0});
        }
        emit thumbnailUpdated(job.fileUrl);
    } else if (job.noteGeneration == currentNoteGeneration_ && !posterImage.isNull()
               && naturalWidth > 0 && naturalHeight > 0) {
        const QString posterKey = buildVideoPosterKey(job.freshnessKey);
        storeMetadata(job.freshnessKey, MetaEntry{true, naturalWidth, naturalHeight, isPlaceholder});
        storeImage(job.freshnessKey, posterKey, posterImage);
        emit mediaUpdated(job.noteGeneration, job.freshnessKey);
    }

    QMetaObject::invokeMethod(this, &MediaImageStore::startNextVideoJob, Qt::QueuedConnection);
}

void MediaImageStore::failActiveVideoJob()
{
    if (!activeVideoJob_.has_value())
        return;

    if (activeVideoJob_->isThumbnail) {
        finishActiveVideoJob(QImage(), 0, 0);
        return;
    }

    // An existing video with no decodable poster still renders with an aspect-correct
    // (or 16:9 fallback) placeholder and remains openable in the focused viewer.
    const int w = (observedVideoMetaSize_.isValid() && observedVideoMetaSize_.width() > 0)
                      ? observedVideoMetaSize_.width()
                      : kFallbackVideoWidth;
    const int h = (observedVideoMetaSize_.isValid() && observedVideoMetaSize_.height() > 0)
                      ? observedVideoMetaSize_.height()
                      : kFallbackVideoHeight;
    finishActiveVideoJob(buildVideoPlaceholder(w, h), w, h, true);
}

void MediaImageStore::onVideoMetaDataChanged()
{
    if (!activeVideoJob_.has_value() || !videoPlayer_)
        return;

    const QMediaMetaData meta = videoPlayer_->metaData();
    QSize res = meta.value(QMediaMetaData::Resolution).toSize();
    if (res.isValid() && !res.isEmpty()) {
        const int orient = meta.value(QMediaMetaData::Orientation).toInt();
        if (orient == 90 || orient == 270)
            res.transpose();
        observedVideoMetaSize_ = res;
    }
}

void MediaImageStore::onVideoFrameChanged(const QVideoFrame &frame)
{
    if (!activeVideoJob_.has_value() || !frame.isValid())
        return;

    QImage oriented = orientVideoFrameImage(frame);
    if (oriented.isNull() || oriented.width() <= 0 || oriented.height() <= 0)
        return;

    const int naturalW = oriented.width();
    const int naturalH = oriented.height();

    if (activeVideoJob_->isThumbnail) {
        const QSizeF previewSize = computeThumbnailPreviewSize(naturalW, naturalH);
        const QSize decodeSize = computeThumbnailDecodeSize(
            previewSize, naturalW, naturalH,
            std::max<qreal>(2.0, activeVideoJob_->devicePixelRatio));
        if (oriented.width() > decodeSize.width() || oriented.height() > decodeSize.height()) {
            oriented = oriented.scaled(decodeSize, Qt::KeepAspectRatio,
                                       Qt::SmoothTransformation);
        }
    } else if (oriented.width() > kMaxVideoPosterWidth || oriented.height() > kMaxVideoPosterHeight) {
        oriented = oriented.scaled(kMaxVideoPosterWidth, kMaxVideoPosterHeight,
                                   Qt::KeepAspectRatio, Qt::SmoothTransformation);
    }
    oriented = oriented.convertToFormat(QImage::Format_ARGB32_Premultiplied);
    finishActiveVideoJob(oriented, naturalW, naturalH);
}

void MediaImageStore::onVideoTimeout()
{
    if (activeVideoJob_.has_value())
        failActiveVideoJob();
}

bool MediaImageStore::waitForCloudFile(const QString &localPath, const CloudWaiter &waiter)
{
    // Decoding an evicted file would hold a decode worker until the download finishes, so
    // other media would queue behind it. The download runs on its own threads instead.
    if (CloudFiles::instance()->ensureLocal(localPath))
        return false;
    QList<CloudWaiter> &waiters = cloudWaiters_[localPath];
    const bool known = std::any_of(waiters.cbegin(), waiters.cend(), [&](const CloudWaiter &other) {
        return other.kind == waiter.kind && other.fileUrl == waiter.fileUrl
            && other.freshnessKey == waiter.freshnessKey && other.cacheKey == waiter.cacheKey
            && other.noteGeneration == waiter.noteGeneration;
    });
    if (!known)
        waiters.append(waiter);
    return true;
}

void MediaImageStore::onCloudFileDownloaded(const QString &localPath, bool ok)
{
    const QList<CloudWaiter> waiters = cloudWaiters_.take(localPath);
    for (const CloudWaiter &waiter : waiters) {
        switch (waiter.kind) {
        case CloudWaiter::Media:
            if (!ok) {
                onDecodeFinished(waiter.noteGeneration, waiter.freshnessKey, waiter.cacheKey,
                                 waiter.cacheKey, false, 0, 0, {});
            } else if (waiter.noteGeneration == currentNoteGeneration_) {
                // The view asks again and the decode now finds the file local.
                emit mediaUpdated(waiter.noteGeneration, waiter.freshnessKey);
            }
            break;
        case CloudWaiter::Thumbnail:
            if (ok)
                emit thumbnailUpdated(waiter.fileUrl);
            else
                onThumbnailDecodeFinished(waiter.fileUrl, waiter.freshnessKey, waiter.cacheKey,
                                          waiter.cacheKey, false, 0, 0, {});
            break;
        case CloudWaiter::VideoPoster:
        case CloudWaiter::VideoThumbnail: {
            const bool thumbnail = waiter.kind == CloudWaiter::VideoThumbnail;
            if (!ok)
                onAsyncVideoDecoded(thumbnail, waiter.fileUrl, waiter.freshnessKey,
                                    waiter.noteGeneration, false, 0, 0, {});
            else if (thumbnail)
                emit thumbnailUpdated(waiter.fileUrl);
            else if (waiter.noteGeneration == currentNoteGeneration_)
                emit mediaUpdated(waiter.noteGeneration, waiter.freshnessKey);
            break;
        }
        }
    }
}

void MediaImageStore::enqueueDecode(const QString &localPath,
                                    const QString &freshnessKey,
                                    const QString &cacheKey,
                                    int noteGeneration,
                                    int decodeWidth,
                                    int decodeHeight,
                                    qreal dpr,
                                    bool /*metadataOnly*/,
                                    qreal availableWidth,
                                    qreal requestedWidth,
                                    bool isWiki,
                                    bool hasCaption,
                                    bool clampBlockHeight)
{
    if (inFlight_.contains(cacheKey))
        return;
    if (waitForCloudFile(localPath, {CloudWaiter::Media, {}, freshnessKey, cacheKey, noteGeneration}))
        return;
    inFlight_.insert(cacheKey);

    auto *task = new ImageDecodeTask(
        this,
        alive_,
        localPath,
        freshnessKey,
        cacheKey,
        noteGeneration,
        decodeWidth,
        decodeHeight,
        dpr,
        availableWidth,
        requestedWidth,
        isWiki,
        hasCaption,
        clampBlockHeight);
    sharedMediaDecodePool()->start(task);
}

void MediaImageStore::enqueueThumbnailDecode(const QString &fileUrl,
                                             const QString &localPath,
                                             const QString &freshnessKey,
                                             const QString &cacheKey,
                                             int decodeWidth,
                                             int decodeHeight,
                                             qreal dpr)
{
    if (inFlight_.contains(cacheKey))
        return;
    if (waitForCloudFile(localPath, {CloudWaiter::Thumbnail, fileUrl, freshnessKey, cacheKey, 0}))
        return;
    inFlight_.insert(cacheKey);

    auto *task = new ThumbnailDecodeTask(
        this,
        alive_,
        fileUrl,
        localPath,
        freshnessKey,
        cacheKey,
        decodeWidth,
        decodeHeight,
        dpr);
    sharedMediaDecodePool()->start(task);
}

void MediaImageStore::storeMetadata(const QString &freshnessKey, const MetaEntry &entry)
{
    if (metaCache_.size() >= kMaxMetaEntries && !metaCache_.contains(freshnessKey))
        metaCache_.clear();
    metaCache_.insert(freshnessKey, entry);
}

void MediaImageStore::storeImage(const QString &freshnessKey,
                                 const QString &cacheKey,
                                 const QImage &image)
{
    if (image.isNull() || cacheKey.isEmpty())
        return;

    auto existing = lruIndex_.find(cacheKey);
    if (existing != lruIndex_.end()) {
        cachedBytes_ -= existing->second->bytes;
        lruList_.erase(existing->second);
        lruIndex_.erase(existing);
    }

    const qsizetype bytes = image.sizeInBytes();
    lruList_.push_front(ImageEntry{cacheKey, image, bytes});
    lruIndex_[cacheKey] = lruList_.begin();
    latestImageKey_.insert(freshnessKey, cacheKey);
    cachedBytes_ += bytes;
    evictIfNeeded();
}

void MediaImageStore::touchImage(const QString &cacheKey) const
{
    auto it = lruIndex_.find(cacheKey);
    if (it == lruIndex_.end() || it->second == lruList_.begin())
        return;
    lruList_.splice(lruList_.begin(), lruList_, it->second);
}

void MediaImageStore::evictIfNeeded()
{
    while ((cachedBytes_ > kMaxCacheBytes || static_cast<int>(lruList_.size()) > kMaxImageEntries)
           && lruList_.size() > 1) {
        const auto &back = lruList_.back();
        cachedBytes_ -= back.bytes;
        lruIndex_.erase(back.key);
        lruList_.pop_back();
    }
}

namespace {

QRectF computeRoundedMediaTargetRect(const QRectF &bounds,
                                     const QSize &imageSize,
                                     bool preserveAspectFit)
{
    QRectF targetRect = bounds;
    if (preserveAspectFit && imageSize.width() > 0 && imageSize.height() > 0
        && bounds.width() > 0.0 && bounds.height() > 0.0) {
        const qreal imgAspect = static_cast<qreal>(imageSize.width())
                                / static_cast<qreal>(imageSize.height());
        const qreal boxAspect = bounds.width() / bounds.height();
        if (imgAspect > boxAspect) {
            const qreal h = bounds.width() / imgAspect;
            targetRect = QRectF(bounds.x(), bounds.y() + (bounds.height() - h) * 0.5,
                                bounds.width(), h);
        } else {
            const qreal w = bounds.height() * imgAspect;
            targetRect = QRectF(bounds.x() + (bounds.width() - w) * 0.5, bounds.y(),
                                w, bounds.height());
        }
    }
    return targetRect;
}

// The part of the image to draw, in texture coordinates. Cropping cuts off whatever does
// not match the target's aspect ratio.
QRectF computeRoundedMediaSourceRect(const QSizeF &target, const QSize &image, bool crop)
{
    if (!crop || target.isEmpty() || image.isEmpty())
        return QRectF(0.0, 0.0, 1.0, 1.0);
    const QSizeF visible = target.scaled(QSizeF(image), Qt::KeepAspectRatio);
    const qreal w = visible.width() / image.width();
    const qreal h = visible.height() / image.height();
    return QRectF((1.0 - w) * 0.5, (1.0 - h) * 0.5, w, h);
}

class RoundedMediaMaterial;

class RoundedMediaShader final : public QSGMaterialShader {
public:
    RoundedMediaShader()
    {
        setShaderFileName(
            VertexStage,
            QStringLiteral(":/qt/qml/Notes/Editor/shaders/rounded_media_image.vert.qsb"));
        setShaderFileName(
            FragmentStage,
            QStringLiteral(":/qt/qml/Notes/Editor/shaders/rounded_media_image.frag.qsb"));
    }

    bool updateUniformData(RenderState &state,
                           QSGMaterial *newMaterial,
                           QSGMaterial *oldMaterial) override;

    void updateSampledImage(RenderState &state,
                            int binding,
                            QSGTexture **texture,
                            QSGMaterial *newMaterial,
                            QSGMaterial *oldMaterial) override;
};

class RoundedMediaMaterial final : public QSGMaterial {
public:
    RoundedMediaMaterial()
    {
        setFlag(QSGMaterial::Blending, true);
    }

    QSGMaterialType *type() const override
    {
        static QSGMaterialType materialType;
        return &materialType;
    }

    QSGMaterialShader *createShader(QSGRendererInterface::RenderMode) const override
    {
        return new RoundedMediaShader();
    }

    int compare(const QSGMaterial *other) const override
    {
        const auto *rhs = static_cast<const RoundedMediaMaterial *>(other);
        const qint64 lhsKey = texture_ ? texture_->comparisonKey() : 0;
        const qint64 rhsKey = rhs->texture_ ? rhs->texture_->comparisonKey() : 0;
        if (lhsKey != rhsKey)
            return lhsKey < rhsKey ? -1 : 1;
        if (cornerRadius_ != rhs->cornerRadius_)
            return cornerRadius_ < rhs->cornerRadius_ ? -1 : 1;
        if (rectSize_.width() != rhs->rectSize_.width())
            return rectSize_.width() < rhs->rectSize_.width() ? -1 : 1;
        if (rectSize_.height() != rhs->rectSize_.height())
            return rectSize_.height() < rhs->rectSize_.height() ? -1 : 1;
        return 0;
    }

    QSGTexture *texture() const { return texture_; }
    void setTexture(QSGTexture *texture) { texture_ = texture; }

    float cornerRadius() const { return cornerRadius_; }
    void setCornerRadius(float radius) { cornerRadius_ = radius; }

    QSizeF rectSize() const { return rectSize_; }
    void setRectSize(const QSizeF &size) { rectSize_ = size; }

    QRectF sourceRect() const { return sourceRect_; }
    void setSourceRect(const QRectF &rect) { sourceRect_ = rect; }

private:
    QSGTexture *texture_ = nullptr;
    float cornerRadius_ = 0.0f;
    QSizeF rectSize_;
    QRectF sourceRect_{0.0, 0.0, 1.0, 1.0};
};

bool RoundedMediaShader::updateUniformData(RenderState &state,
                                           QSGMaterial *newMaterial,
                                           QSGMaterial *oldMaterial)
{
    bool changed = false;
    QByteArray *buf = state.uniformData();
    Q_ASSERT(buf->size() >= 96);

    if (state.isMatrixDirty()) {
        const QMatrix4x4 m = state.combinedMatrix();
        std::memcpy(buf->data(), m.constData(), 64);
        changed = true;
    }

    if (state.isOpacityDirty()) {
        const float opacity = state.opacity();
        std::memcpy(buf->data() + 64, &opacity, 4);
        changed = true;
    }

    const auto *mat = static_cast<const RoundedMediaMaterial *>(newMaterial);
    const QRectF source = mat->sourceRect();
    const float params[7] = {
        mat->cornerRadius(),
        static_cast<float>(mat->rectSize().width()),
        static_cast<float>(mat->rectSize().height()),
        static_cast<float>(source.x()),
        static_cast<float>(source.y()),
        static_cast<float>(source.width()),
        static_cast<float>(source.height()),
    };
    static_assert(sizeof(params) == 28);
    if (!oldMaterial || std::memcmp(buf->constData() + 68, params, sizeof(params)) != 0) {
        std::memcpy(buf->data() + 68, params, sizeof(params));
        changed = true;
    }

    return changed;
}

void RoundedMediaShader::updateSampledImage(RenderState &state,
                                            int binding,
                                            QSGTexture **texture,
                                            QSGMaterial *newMaterial,
                                            QSGMaterial *oldMaterial)
{
    Q_UNUSED(oldMaterial);
    if (binding == 1) {
        const auto *mat = static_cast<const RoundedMediaMaterial *>(newMaterial);
        QSGTexture *tex = mat->texture();
        if (tex)
            tex->commitTextureOperations(state.rhi(), state.resourceUpdateBatch());
        *texture = tex;
    }
}

class RoundedMediaGpuNode final : public QSGGeometryNode {
public:
    RoundedMediaGpuNode()
        : geometry_(QSGGeometry::defaultAttributes_TexturedPoint2D(), 4)
    {
        geometry_.setDrawingMode(QSGGeometry::DrawTriangleStrip);
        setGeometry(&geometry_);
        setMaterial(&material_);
    }

    ~RoundedMediaGpuNode() override
    {
        material_.setTexture(nullptr);
        texture_.reset();
    }

    bool hasTexture() const { return texture_ != nullptr; }
    qint64 uploadedImageCacheKey() const { return uploadedImageCacheKey_; }
    QSize uploadedImageSize() const { return uploadedImageSize_; }

    void setTexture(QSGTexture *tex, qint64 imageCacheKey, const QSize &imageSize)
    {
        material_.setTexture(tex);
        texture_.reset(tex);
        uploadedImageCacheKey_ = imageCacheKey;
        uploadedImageSize_ = imageSize;
        markDirty(QSGNode::DirtyMaterial);
    }

    void updateGeometryAndMaterial(const QRectF &targetRect, const QRectF &sourceRect, qreal cornerRadius)
    {
        if (targetRect != lastTargetRect_) {
            QSGGeometry::updateTexturedRectGeometry(
                &geometry_, targetRect, QRectF(0.0, 0.0, 1.0, 1.0));
            markDirty(QSGNode::DirtyGeometry);
        }

        const float radius = static_cast<float>(std::max<qreal>(0.0, cornerRadius));
        if (targetRect.size() != lastTargetRect_.size() || radius != lastCornerRadius_
            || sourceRect != material_.sourceRect()) {
            material_.setRectSize(targetRect.size());
            material_.setSourceRect(sourceRect);
            material_.setCornerRadius(radius);
            lastCornerRadius_ = radius;
            markDirty(QSGNode::DirtyMaterial);
        }

        lastTargetRect_ = targetRect;
    }

private:
    QSGGeometry geometry_;
    RoundedMediaMaterial material_;
    std::unique_ptr<QSGTexture> texture_;
    qint64 uploadedImageCacheKey_ = 0;
    QSize uploadedImageSize_;
    QRectF lastTargetRect_;
    float lastCornerRadius_ = -1.0f;
};

class RoundedMediaSoftwareNode final : public QSGSimpleTextureNode {
public:
    RoundedMediaSoftwareNode()
    {
        setOwnsTexture(true);
        setFiltering(QSGTexture::Linear);
    }

    qint64 sourceImageCacheKey = 0;
    QSize sourceImageSize;
    QSize renderedPixelSize;
    qreal renderedCornerRadius = -1.0;
};

} // namespace

RoundedMediaImage::RoundedMediaImage(QQuickItem *parent)
    : QQuickItem(parent)
{
    setFlag(ItemHasContents, true);
}

void RoundedMediaImage::setStore(QObject *store)
{
    auto *typed = qobject_cast<MediaImageStore *>(store);
    if (store_.data() == typed)
        return;
    if (store_)
        disconnect(store_, &QObject::destroyed, this, nullptr);
    store_ = typed;
    if (store_) {
        connect(store_, &QObject::destroyed, this, [this]() {
            imageDirty_ = true;
            update();
        });
    }
    imageDirty_ = true;
    emit storeChanged();
    update();
}

void RoundedMediaImage::setCacheKey(const QString &key)
{
    if (cacheKey_ == key)
        return;
    cacheKey_ = key;
    imageDirty_ = true;
    emit cacheKeyChanged();
    update();
}

void RoundedMediaImage::setCornerRadius(qreal radius)
{
    const qreal clamped = std::max<qreal>(0.0, radius);
    if (qFuzzyCompare(cornerRadius_ + 1.0, clamped + 1.0))
        return;
    cornerRadius_ = clamped;
    emit cornerRadiusChanged();
    update();
}

void RoundedMediaImage::setRevision(int rev)
{
    if (revision_ == rev)
        return;
    revision_ = rev;
    imageDirty_ = true;
    emit revisionChanged();
    update();
}

void RoundedMediaImage::setPreserveAspectFit(bool fit)
{
    if (preserveAspectFit_ == fit)
        return;
    preserveAspectFit_ = fit;
    emit preserveAspectFitChanged();
    update();
}

void RoundedMediaImage::setPreserveAspectCrop(bool crop)
{
    if (preserveAspectCrop_ == crop)
        return;
    preserveAspectCrop_ = crop;
    emit preserveAspectCropChanged();
    update();
}

void RoundedMediaImage::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry)
{
    QQuickItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size())
        update();
}

QSGNode *RoundedMediaImage::updateSoftwarePaintNode(QSGNode *oldNode,
                                                    QQuickWindow *win,
                                                    const QRectF &bounds)
{
    auto *node = static_cast<RoundedMediaSoftwareNode *>(oldNode);
    const QImage image = store_->cachedImage(cacheKey_);
    if (image.isNull()) {
        delete node;
        return nullptr;
    }

    if (!node)
        node = new RoundedMediaSoftwareNode();

    const QRectF targetRect = computeRoundedMediaTargetRect(
        bounds, image.size(), preserveAspectFit_);
    if (targetRect.isEmpty()) {
        delete node;
        return nullptr;
    }

    const QRectF sourceRect = computeRoundedMediaSourceRect(
        targetRect.size(), image.size(), preserveAspectCrop_);
    const qreal clampedRadius = std::max<qreal>(0.0, cornerRadius_);
    if (clampedRadius <= 0.0) {
        if (!node->texture() || node->sourceImageCacheKey != image.cacheKey()
            || node->renderedCornerRadius > 0.0) {
            QSGTexture *tex = win->createTextureFromImage(
                image, QQuickWindow::TextureHasAlphaChannel);
            if (!tex) {
                delete node;
                return nullptr;
            }
            node->setTexture(tex);
            node->sourceImageCacheKey = image.cacheKey();
            node->sourceImageSize = image.size();
            node->renderedPixelSize = image.size();
            node->renderedCornerRadius = 0.0;
        }
        node->setSourceRect(QRectF(sourceRect.x() * image.width(), sourceRect.y() * image.height(),
                                   sourceRect.width() * image.width(),
                                   sourceRect.height() * image.height()));
        node->setRect(targetRect);
        return node;
    }

    const qreal dpr = std::max<qreal>(1.0, win->effectiveDevicePixelRatio());
    constexpr int kMaxSoftwareDim = 1024;
    int pw = std::max(1, static_cast<int>(std::ceil(targetRect.width() * dpr)));
    int ph = std::max(1, static_cast<int>(std::ceil(targetRect.height() * dpr)));
    if (pw > kMaxSoftwareDim || ph > kMaxSoftwareDim) {
        const qreal scale = static_cast<qreal>(kMaxSoftwareDim) / static_cast<qreal>(std::max(pw, ph));
        pw = std::max(1, static_cast<int>(std::lround(pw * scale)));
        ph = std::max(1, static_cast<int>(std::lround(ph * scale)));
    }
    const QSize pixelSize(pw, ph);

    if (!node->texture() || node->sourceImageCacheKey != image.cacheKey()
        || node->renderedPixelSize != pixelSize
        || !qFuzzyCompare(node->renderedCornerRadius + 1.0, clampedRadius + 1.0)) {
        QImage rounded(pixelSize, QImage::Format_ARGB32_Premultiplied);
        rounded.fill(Qt::transparent);
        QPainter painter(&rounded);
        painter.setRenderHint(QPainter::Antialiasing, true);
        painter.setRenderHint(QPainter::SmoothPixmapTransform, true);
        const qreal rx = clampedRadius * (static_cast<qreal>(pw) / targetRect.width());
        const qreal ry = clampedRadius * (static_cast<qreal>(ph) / targetRect.height());
        QPainterPath clipPath;
        clipPath.addRoundedRect(QRectF(0.0, 0.0, pw, ph), rx, ry);
        painter.setClipPath(clipPath);
        painter.drawImage(QRectF(0.0, 0.0, pw, ph), image,
                          QRectF(sourceRect.x() * image.width(), sourceRect.y() * image.height(),
                                 sourceRect.width() * image.width(),
                                 sourceRect.height() * image.height()));
        painter.end();

        QSGTexture *tex = win->createTextureFromImage(
            rounded, QQuickWindow::TextureHasAlphaChannel);
        if (!tex) {
            delete node;
            return nullptr;
        }
        node->setTexture(tex);
        node->sourceImageCacheKey = image.cacheKey();
        node->sourceImageSize = image.size();
        node->renderedPixelSize = pixelSize;
        node->renderedCornerRadius = clampedRadius;
        node->setSourceRect(QRectF(QPointF(0.0, 0.0), QSizeF(pixelSize)));
    }

    node->setRect(targetRect);
    return node;
}

QSGNode *RoundedMediaImage::updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *)
{
    QQuickWindow *win = window();
    if (!win || !store_ || cacheKey_.isEmpty()) {
        delete oldNode;
        return nullptr;
    }

    const QRectF bounds = boundingRect();
    if (bounds.isEmpty()) {
        delete oldNode;
        return nullptr;
    }

    const auto *ri = win->rendererInterface();
    if (ri && ri->graphicsApi() == QSGRendererInterface::Software) {
        imageDirty_ = false;
        return updateSoftwarePaintNode(oldNode, win, bounds);
    }

    auto *node = static_cast<RoundedMediaGpuNode *>(oldNode);
    const bool needsImageCheck = !node || !node->hasTexture() || imageDirty_;
    imageDirty_ = false;

    if (needsImageCheck) {
        const QImage image = store_->cachedImage(cacheKey_);
        if (image.isNull()) {
            delete node;
            return nullptr;
        }
        if (!node)
            node = new RoundedMediaGpuNode();
        if (!node->hasTexture() || node->uploadedImageCacheKey() != image.cacheKey()) {
            const QQuickWindow::CreateTextureOptions options =
                QQuickWindow::CreateTextureOptions(QQuickWindow::TextureHasAlphaChannel)
                | QQuickWindow::TextureHasMipmaps;
            QSGTexture *tex = win->createTextureFromImage(image, options);
            if (!tex) {
                delete node;
                return nullptr;
            }
            tex->setFiltering(QSGTexture::Linear);
            tex->setMipmapFiltering(QSGTexture::Linear);
            tex->setHorizontalWrapMode(QSGTexture::ClampToEdge);
            tex->setVerticalWrapMode(QSGTexture::ClampToEdge);
            node->setTexture(tex, image.cacheKey(), image.size());
        }
    }

    const QRectF targetRect = computeRoundedMediaTargetRect(
        bounds, node->uploadedImageSize(), preserveAspectFit_);
    if (targetRect.isEmpty()) {
        delete node;
        return nullptr;
    }

    node->updateGeometryAndMaterial(
        targetRect,
        computeRoundedMediaSourceRect(
            targetRect.size(), node->uploadedImageSize(), preserveAspectCrop_),
        cornerRadius_);
    return node;
}
