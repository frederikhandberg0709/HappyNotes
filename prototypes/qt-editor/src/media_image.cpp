#include "media_image.h"

#include <QImageReader>
#include <QMetaObject>
#include <QPainter>
#include <QPainterPath>
#include <QRunnable>
#include <QUrl>
#include <QtQml/qqml.h>
#include <algorithm>
#include <cmath>

void registerMediaQmlTypes()
{
    qmlRegisterType<MediaImageStore>("Notes.Editor", 1, 0, "MediaImageStore");
    qmlRegisterType<RoundedMediaImage>("Notes.Editor", 1, 0, "RoundedMediaImage");
}

namespace {
constexpr qreal kProviderMaxWidth = 800.0;
constexpr qreal kProviderMaxHeight = 400.0;
constexpr qreal kMinExplicitWidth = 50.0;
constexpr qreal kMaxBlockHeight = 400.0;
constexpr qreal kBaseCaptionHeight = 25.0;
constexpr qreal kBaseCaptionFontSize = 13.0;

QString buildImageCacheKey(const QString &freshnessKey, int decodeW, int decodeH)
{
    return freshnessKey + QLatin1Char('@') + QString::number(decodeW)
           + QLatin1Char('x') + QString::number(decodeH);
}

QSize computeDecodeSize(const MediaLayoutMetrics &layout, qreal dpr)
{
    const qreal effectiveDpr = std::max<qreal>(1.0, dpr);
    const int natW = std::max(1, static_cast<int>(std::lround(layout.naturalWidth)));
    const int natH = std::max(1, static_cast<int>(std::lround(layout.naturalHeight)));
    const int targetW = std::max(1, std::min(natW, static_cast<int>(std::ceil(layout.mediaWidth * effectiveDpr))));
    const int targetH = std::max(1, std::min(natH, static_cast<int>(std::ceil(layout.mediaHeight * effectiveDpr))));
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

class ImageDecodeTask : public QRunnable {
public:
    ImageDecodeTask(QPointer<MediaImageStore> store,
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
                    bool hasCaption)
        : store_(std::move(store))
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
    {
        setAutoDelete(true);
    }

    void run() override
    {
        if (!store_)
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
                        natW, natH, availableWidth_, requestedWidth_, isWiki_, hasCaption_);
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
                        natW, natH, availableWidth_, requestedWidth_, isWiki_, hasCaption_);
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

        auto target = store_;
        if (!target)
            return;

        QMetaObject::invokeMethod(
            target,
            [target,
             freshnessKey = freshnessKey_,
             requestedCacheKey = requestedCacheKey_,
             finalCacheKey,
             noteGeneration = noteGeneration_,
             valid,
             natW,
             natH,
             image]() mutable {
                if (!target)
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
};
} // namespace

MediaLayoutMetrics computeMediaLayout(qreal naturalWidth, qreal naturalHeight,
                                      qreal availableWidth, qreal requestedWidth,
                                      bool isWiki, bool hasCaption)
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
    if (baseTotalH * scale > kMaxBlockHeight)
        scale = kMaxBlockHeight / baseTotalH;

    out.mediaWidth = baseMediaW * scale;
    out.mediaHeight = baseMediaH * scale;
    out.captionHeight = baseCaptionH * scale;
    out.captionFontSize = hasCaption ? std::max<qreal>(1.0, kBaseCaptionFontSize * scale) : 0.0;
    out.totalHeight = out.mediaHeight + out.captionHeight;
    return out;
}

MediaImageStore::MediaImageStore(QObject *parent)
    : QObject(parent)
{
    pool_.setMaxThreadCount(2);
}

MediaImageStore::~MediaImageStore()
{
    pool_.clear();
    pool_.waitForDone();
}

void MediaImageStore::setNoteGeneration(int generation)
{
    if (currentNoteGeneration_ == generation)
        return;
    currentNoteGeneration_ = generation;
    inFlight_.clear();
}

QVariantMap MediaImageStore::requestMedia(const QString &fileUrl,
                                          const QString &freshnessKey,
                                          int noteGeneration,
                                          qreal availableWidth,
                                          qreal requestedWidth,
                                          bool isWiki,
                                          bool hasCaption,
                                          qreal devicePixelRatio)
{
    if (freshnessKey.isEmpty() || availableWidth <= 0.0)
        return makeLayoutResponse(QStringLiteral("failed"), {}, {});

    const QUrl url(fileUrl);
    const QString localPath = url.isLocalFile() ? url.toLocalFile() : fileUrl;
    if (localPath.isEmpty())
        return makeLayoutResponse(QStringLiteral("failed"), {}, {});

    const auto metaIt = metaCache_.constFind(freshnessKey);
    if (metaIt != metaCache_.constEnd()) {
        if (!metaIt->valid)
            return makeLayoutResponse(QStringLiteral("failed"), {}, {});

        const MediaLayoutMetrics layout = computeMediaLayout(
            metaIt->naturalWidth, metaIt->naturalHeight,
            availableWidth, requestedWidth, isWiki, hasCaption);
        const QSize decodeSize = computeDecodeSize(layout, devicePixelRatio);
        const QString cacheKey = buildImageCacheKey(
            freshnessKey, decodeSize.width(), decodeSize.height());

        if (lruIndex_.find(cacheKey) != lruIndex_.end()) {
            touchImage(cacheKey);
            return makeLayoutResponse(QStringLiteral("ready"), cacheKey, layout);
        }

        // Metadata is known; decode the exact scaled bitmap off the GUI thread.
        enqueueDecode(localPath, freshnessKey, cacheKey, noteGeneration,
                      decodeSize.width(), decodeSize.height(), devicePixelRatio,
                      false, availableWidth, requestedWidth, isWiki, hasCaption);

        // Reuse the previous decoded resolution for this asset while resizing so
        // the preview scales smoothly without flashing back to raw Markdown.
        const QString fallbackKey = latestImageKey_.value(freshnessKey);
        if (!fallbackKey.isEmpty() && lruIndex_.find(fallbackKey) != lruIndex_.end()) {
            touchImage(fallbackKey);
            return makeLayoutResponse(QStringLiteral("ready"), fallbackKey, layout);
        }
        return makeLayoutResponse(QStringLiteral("loading"), cacheKey, layout);
    }

    const QString probeKey = QStringLiteral("meta:") + freshnessKey;
    enqueueDecode(localPath, freshnessKey, probeKey, noteGeneration,
                  0, 0, devicePixelRatio, true,
                  availableWidth, requestedWidth, isWiki, hasCaption);
    return makeLayoutResponse(QStringLiteral("loading"), {}, {});
}

QImage MediaImageStore::cachedImage(const QString &cacheKey) const
{
    auto it = lruIndex_.find(cacheKey);
    if (it == lruIndex_.end())
        return {};
    touchImage(cacheKey);
    return it->second->image;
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
                                    bool hasCaption)
{
    if (inFlight_.contains(cacheKey))
        return;
    inFlight_.insert(cacheKey);

    auto *task = new ImageDecodeTask(
        this,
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
        hasCaption);
    pool_.start(task);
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

RoundedMediaImage::RoundedMediaImage(QQuickItem *parent)
    : QQuickPaintedItem(parent)
{
    setAntialiasing(true);
    setRenderTarget(QQuickPaintedItem::FramebufferObject);
}

void RoundedMediaImage::setStore(QObject *store)
{
    auto *typed = qobject_cast<MediaImageStore *>(store);
    if (store_.data() == typed)
        return;
    store_ = typed;
    emit storeChanged();
    update();
}

void RoundedMediaImage::setCacheKey(const QString &key)
{
    if (cacheKey_ == key)
        return;
    cacheKey_ = key;
    emit cacheKeyChanged();
    update();
}

void RoundedMediaImage::setCornerRadius(qreal radius)
{
    if (qFuzzyCompare(cornerRadius_, radius))
        return;
    cornerRadius_ = std::max<qreal>(0.0, radius);
    emit cornerRadiusChanged();
    update();
}

void RoundedMediaImage::setRevision(int rev)
{
    if (revision_ == rev)
        return;
    revision_ = rev;
    emit revisionChanged();
    update();
}

void RoundedMediaImage::paint(QPainter *painter)
{
    if (!store_ || cacheKey_.isEmpty())
        return;
    const QImage image = store_->cachedImage(cacheKey_);
    if (image.isNull())
        return;

    const QRectF bounds = boundingRect();
    if (bounds.isEmpty())
        return;

    painter->save();
    painter->setRenderHint(QPainter::Antialiasing, true);
    painter->setRenderHint(QPainter::SmoothPixmapTransform, true);

    QPainterPath clipPath;
    clipPath.addRoundedRect(bounds, cornerRadius_, cornerRadius_);
    painter->setClipPath(clipPath);
    painter->drawImage(bounds, image);
    painter->restore();
}
