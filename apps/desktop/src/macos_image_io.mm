#include "macos_image_io.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

#include <QIODevice>
#include <QImage>
#include <QSize>
#include <QVariant>

#include <algorithm>
#include <cstring>

namespace {

// AVIF is an ISO base media file: an `ftyp` box whose major or compatible brands name AVIF.
bool looksLikeAvif(QIODevice *device)
{
    if (!device)
        return false;
    const QByteArray head = device->peek(64);
    if (head.size() < 16 || head.mid(4, 4) != "ftyp")
        return false;
    const auto boxSize = static_cast<qsizetype>(
        (static_cast<quint32>(static_cast<quint8>(head[0])) << 24)
        | (static_cast<quint32>(static_cast<quint8>(head[1])) << 16)
        | (static_cast<quint32>(static_cast<quint8>(head[2])) << 8)
        | static_cast<quint32>(static_cast<quint8>(head[3])));
    const qsizetype end = std::min(head.size(), std::max<qsizetype>(16, boxSize));
    const auto isAvifBrand = [&](qsizetype at) {
        const QByteArray brand = head.mid(at, 4);
        return brand == "avif" || brand == "avis";
    };
    if (isAvifBrand(8))
        return true;
    // Compatible brands follow the major brand and its minor version.
    for (qsizetype at = 16; at + 4 <= end; at += 4) {
        if (isAvifBrand(at))
            return true;
    }
    return false;
}

QImage imageFromCGImage(CGImageRef cgImage)
{
    const size_t width = CGImageGetWidth(cgImage);
    const size_t height = CGImageGetHeight(cgImage);
    if (width == 0 || height == 0)
        return {};

    QImage result(static_cast<int>(width), static_cast<int>(height),
                  QImage::Format_ARGB32_Premultiplied);
    if (result.isNull())
        return {};
    result.fill(Qt::transparent);

    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    const CGBitmapInfo bitmapInfo =
        static_cast<CGBitmapInfo>(kCGBitmapByteOrder32Host)
        | static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst);
    CGContextRef ctx = CGBitmapContextCreate(result.bits(), width, height, 8,
                                             static_cast<size_t>(result.bytesPerLine()),
                                             colorSpace, bitmapInfo);
    CGColorSpaceRelease(colorSpace);
    if (!ctx)
        return {};
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), cgImage);
    CGContextRelease(ctx);
    return result;
}

class MacImageIOHandler : public QImageIOHandler {
public:
    ~MacImageIOHandler() override
    {
        if (source_)
            CFRelease(source_);
    }

    bool canRead() const override
    {
        if (!looksLikeAvif(device()))
            return false;
        setFormat("avif");
        return true;
    }

    bool read(QImage *image) override
    {
        if (!load())
            return false;

        @autoreleasepool {
        const QSize target = scaledSize_.isValid() && !scaledSize_.isEmpty() ? scaledSize_ : size_;
        // Decode straight to the requested size, upright, instead of decoding the full image first.
        NSDictionary *options = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:
                @(std::max(target.width(), target.height())),
        };
        CGImageRef cgImage = CGImageSourceCreateThumbnailAtIndex(
            source_, 0, (__bridge CFDictionaryRef)options);
        if (!cgImage)
            return false;
        QImage result = imageFromCGImage(cgImage);
        CGImageRelease(cgImage);
        if (result.isNull())
            return false;
        // ImageIO keeps the aspect ratio; Qt expects exactly the scaled size it asked for.
        if (result.size() != target)
            result = result.scaled(target, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
        *image = result;
        return true;
        }
    }

    bool supportsOption(ImageOption option) const override
    {
        return option == Size || option == ScaledSize;
    }

    QVariant option(ImageOption option) const override
    {
        if (option == Size)
            return const_cast<MacImageIOHandler *>(this)->load() ? QVariant(size_) : QVariant();
        if (option == ScaledSize)
            return scaledSize_;
        return {};
    }

    void setOption(ImageOption option, const QVariant &value) override
    {
        if (option == ScaledSize)
            scaledSize_ = value.toSize();
    }

private:
    // Reads the file and its upright pixel size once; the pixels are decoded in read().
    bool load()
    {
        if (loaded_)
            return source_ != nullptr;
        loaded_ = true;
        if (!device())
            return false;
        const QByteArray bytes = device()->readAll();
        if (bytes.isEmpty())
            return false;

        CFDataRef data = CFDataCreate(kCFAllocatorDefault,
                                      reinterpret_cast<const UInt8 *>(bytes.constData()),
                                      bytes.size());
        if (!data)
            return false;
        @autoreleasepool {
        source_ = CGImageSourceCreateWithData(data, nullptr);
        CFRelease(data);
        if (!source_ || CGImageSourceGetCount(source_) == 0) {
            if (source_)
                CFRelease(source_);
            source_ = nullptr;
            return false;
        }

        int width = 0;
        int height = 0;
        int orientation = 1;
        if (CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(source_, 0, nullptr)) {
            NSDictionary *dict = (__bridge NSDictionary *)props;
            width = [dict[(__bridge NSString *)kCGImagePropertyPixelWidth] intValue];
            height = [dict[(__bridge NSString *)kCGImagePropertyPixelHeight] intValue];
            if (NSNumber *value = dict[(__bridge NSString *)kCGImagePropertyOrientation])
                orientation = value.intValue;
            CFRelease(props);
        }
        if (width <= 0 || height <= 0) {
            CFRelease(source_);
            source_ = nullptr;
            return false;
        }
        // EXIF orientations 5 to 8 are rotated a quarter turn, so width and height swap.
        size_ = orientation >= 5 && orientation <= 8 ? QSize(height, width) : QSize(width, height);
        return true;
        }
    }

    CGImageSourceRef source_ = nullptr;
    QSize size_;
    QSize scaledSize_;
    bool loaded_ = false;
};

} // namespace

QImageIOPlugin::Capabilities MacImageIOPlugin::capabilities(QIODevice *device,
                                                            const QByteArray &format) const
{
    if (format == "avif")
        return CanRead;
    if (!format.isEmpty())
        return {};
    if (device && device->isOpen() && device->isReadable() && looksLikeAvif(device))
        return CanRead;
    return {};
}

QImageIOHandler *MacImageIOPlugin::create(QIODevice *device, const QByteArray &format) const
{
    auto *handler = new MacImageIOHandler;
    handler->setDevice(device);
    handler->setFormat(format.isEmpty() ? QByteArray("avif") : format);
    return handler;
}
