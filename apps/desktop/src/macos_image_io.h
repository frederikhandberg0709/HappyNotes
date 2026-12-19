#pragma once

// Built into the app as a static plugin, so Q_IMPORT_PLUGIN can register it.
#ifndef QT_STATICPLUGIN
#define QT_STATICPLUGIN
#endif

#include <QImageIOPlugin>

// Reads AVIF images through macOS ImageIO, as Qt has no AVIF image plugin of its own.
// Registered for every QImageReader, so canvas cards, notes and QML Image items all decode them.
class MacImageIOPlugin : public QImageIOPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID QImageIOHandlerFactoryInterface_iid FILE "macos_image_io.json")

public:
    Capabilities capabilities(QIODevice *device, const QByteArray &format) const override;
    QImageIOHandler *create(QIODevice *device, const QByteArray &format = QByteArray()) const override;
};
