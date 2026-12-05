#include "macos_video_thumbnail.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <cmath>

bool extractMacOsVideoFrame(const QString &localPath,
                            int maxWidth,
                            int maxHeight,
                            QImage *outImage,
                            int *outNaturalWidth,
                            int *outNaturalHeight)
{
    if (outImage)
        *outImage = QImage();
    if (outNaturalWidth)
        *outNaturalWidth = 0;
    if (outNaturalHeight)
        *outNaturalHeight = 0;
    if (localPath.isEmpty())
        return false;

    @autoreleasepool {
        NSString *pathStr = localPath.toNSString();
        if (!pathStr || pathStr.length == 0)
            return false;

        NSURL *fileUrl = [NSURL fileURLWithPath:pathStr];
        if (!fileUrl)
            return false;

        NSDictionary *options = @{
            AVURLAssetPreferPreciseDurationAndTimingKey: @NO
        };
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:fileUrl options:options];
        if (!asset)
            return false;

        int natW = 0;
        int natH = 0;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSArray<AVAssetTrack *> *videoTracks = [asset tracksWithMediaType:AVMediaTypeVideo];
#pragma clang diagnostic pop
        if (videoTracks.count > 0) {
            AVAssetTrack *track = videoTracks.firstObject;
            const CGSize natural = track.naturalSize;
            const CGAffineTransform transform = track.preferredTransform;
            const CGSize oriented = CGSizeApplyAffineTransform(natural, transform);
            natW = std::max(0, static_cast<int>(std::lround(std::fabs(oriented.width))));
            natH = std::max(0, static_cast<int>(std::lround(std::fabs(oriented.height))));
        }

        AVAssetImageGenerator *generator =
            [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
        if (!generator)
            return false;

        generator.appliesPreferredTrackTransform = YES;
        if (maxWidth > 0 && maxHeight > 0)
            generator.maximumSize = CGSizeMake(maxWidth, maxHeight);
        generator.requestedTimeToleranceBefore = kCMTimePositiveInfinity;
        generator.requestedTimeToleranceAfter = kCMTimePositiveInfinity;

        NSError *error = nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        CGImageRef cgImage = [generator copyCGImageAtTime:CMTimeMake(0, 1)
                                               actualTime:NULL
                                                    error:&error];
        if (!cgImage) {
            error = nil;
            cgImage = [generator copyCGImageAtTime:CMTimeMake(1, 10)
                                        actualTime:NULL
                                             error:&error];
        }
#pragma clang diagnostic pop
        if (!cgImage) {
            if (outNaturalWidth)
                *outNaturalWidth = natW;
            if (outNaturalHeight)
                *outNaturalHeight = natH;
            return false;
        }

        const size_t imgW = CGImageGetWidth(cgImage);
        const size_t imgH = CGImageGetHeight(cgImage);
        if (imgW == 0 || imgH == 0) {
            CGImageRelease(cgImage);
            return false;
        }

        if (natW <= 0 || natH <= 0) {
            natW = static_cast<int>(imgW);
            natH = static_cast<int>(imgH);
        }

        QImage result(static_cast<int>(imgW), static_cast<int>(imgH),
                      QImage::Format_ARGB32_Premultiplied);
        result.fill(Qt::transparent);

        CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
        const CGBitmapInfo bitmapInfo =
            static_cast<CGBitmapInfo>(kCGBitmapByteOrder32Host)
            | static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedFirst);
        CGContextRef ctx = CGBitmapContextCreate(
            result.bits(),
            imgW,
            imgH,
            8,
            static_cast<size_t>(result.bytesPerLine()),
            colorSpace,
            bitmapInfo);
        CGColorSpaceRelease(colorSpace);

        if (!ctx) {
            CGImageRelease(cgImage);
            return false;
        }

        CGContextDrawImage(
            ctx,
            CGRectMake(0, 0, static_cast<CGFloat>(imgW), static_cast<CGFloat>(imgH)),
            cgImage);
        CGContextRelease(ctx);
        CGImageRelease(cgImage);

        if (outNaturalWidth)
            *outNaturalWidth = natW;
        if (outNaturalHeight)
            *outNaturalHeight = natH;
        if (outImage)
            *outImage = std::move(result);
        return true;
    }
}
