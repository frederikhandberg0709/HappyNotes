#pragma once

#include <QImage>
#include <QString>

bool extractMacOsVideoFrame(const QString &localPath,
                            int maxWidth,
                            int maxHeight,
                            QImage *outImage,
                            int *outNaturalWidth,
                            int *outNaturalHeight);
