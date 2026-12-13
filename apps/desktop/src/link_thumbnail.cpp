#include "link_thumbnail.h"
#include "notes-desktop/src/link_preview_bridge.cxx.h"

#include <QBuffer>
#include <QDir>
#include <QFileInfo>
#include <QImage>
#include <QImageReader>
#include <QNetworkReply>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>

#include <functional>
#include <memory>
#include <optional>

namespace {
constexpr QSize kThumbnailSize(720, 480);

QString toQString(const rust::String &s)
{
    return QString::fromUtf8(s.data(), qsizetype(s.size()));
}

bool isPreviewUrl(const QString &url)
{
    const QByteArray utf8 = url.toUtf8();
    return notes_link_preview::is_preview_url(rust::Str(utf8.constData(), size_t(utf8.size())));
}

bool isAllowedRedirect(const QUrl &fromUrl, const QUrl &toUrl)
{
    const QByteArray fromUtf8 = fromUrl.toString().toUtf8();
    const QByteArray toUtf8 = toUrl.toString().toUtf8();
    return notes_link_preview::is_allowed_preview_redirect(
        rust::Str(fromUtf8.constData(), size_t(fromUtf8.size())),
        rust::Str(toUtf8.constData(), size_t(toUtf8.size())));
}

using DownloadFinished = std::function<void(const QUrl &, const QByteArray &, bool)>;

void download(QNetworkAccessManager &network, const QUrl &url, bool allowHtml, DownloadFinished finished)
{
    const qsizetype htmlLimit = qsizetype(notes_link_preview::html_fetch_limit());
    const qsizetype imageLimit = qsizetype(notes_link_preview::image_fetch_limit());

    QNetworkRequest request(url.adjusted(QUrl::RemoveFragment));
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::UserVerifiedRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setMaximumRedirectsAllowed(5);
    request.setRawHeader("Accept", allowHtml ? "text/html, application/xhtml+xml, image/*" : "image/*");
    QNetworkReply *reply = network.get(request);
    reply->setReadBufferSize(64 * 1024);
    QTimer::singleShot(12000, reply, [reply] {
        if (reply->isRunning())
            reply->abort();
    });
    QObject::connect(reply, &QNetworkReply::redirected, reply, [reply](const QUrl &target) {
        const QUrl resolved = reply->url().resolved(target);
        if (isAllowedRedirect(reply->url(), resolved))
            reply->redirectAllowed();
        else
            reply->abort();
    });

    auto data = std::make_shared<QByteArray>();
    auto read = [reply, data, allowHtml, htmlLimit, imageLimit] {
        const auto mime = reply->header(QNetworkRequest::ContentTypeHeader).toByteArray().toLower();
        const bool html = allowHtml && (mime.startsWith("text/html") || mime.startsWith("application/xhtml+xml"));
        const qsizetype limit = html ? htmlLimit : imageLimit;
        if (reply->bytesAvailable() > 0)
            data->append(reply->read(limit + 1 - data->size()));
        return html;
    };
    QObject::connect(reply, &QNetworkReply::readyRead, reply, [reply, read, data, htmlLimit, imageLimit] {
        const bool html = read();
        if (data->size() > (html ? htmlLimit : imageLimit))
            reply->abort();
    });
    QObject::connect(reply, &QNetworkReply::finished, reply, [reply, read, data, finished, htmlLimit, imageLimit] {
        const bool html = read();
        // A large HTML response still has usable metadata in its bounded prefix.
        const bool truncatedHtml = html && data->size() > htmlLimit;
        if (truncatedHtml)
            data->truncate(htmlLimit);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const bool success = status >= 200 && status < 300
            && (reply->error() == QNetworkReply::NoError || truncatedHtml)
            && data->size() <= imageLimit;
        reply->deleteLater();
        finished(reply->url(), success ? *data : QByteArray{}, html);
    });
}

// App cache fallback for unsaved canvases that do not have a vault folder yet.
QString appCacheDirectory()
{
    const QString cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    return cache.isEmpty() ? QString{} : cache + "/link-previews";
}

QString vaultDirectory(const QUrl &folder)
{
    if (!folder.isLocalFile())
        return {};
    const QByteArray utf8 = QDir::cleanPath(folder.toLocalFile()).toUtf8();
    return toQString(notes_link_preview::vault_preview_dir(rust::Str(utf8.constData(), size_t(utf8.size()))));
}

QString entryKey(const QString &pageUrl)
{
    const QByteArray utf8 = pageUrl.toUtf8();
    return toQString(notes_link_preview::preview_cache_key(rust::Str(utf8.constData(), size_t(utf8.size()))));
}

notes_link_preview::CachedPreviewDto readEntry(const QString &directory, const QString &key)
{
    const QByteArray dirUtf8 = directory.toUtf8();
    const QByteArray keyUtf8 = key.toUtf8();
    return notes_link_preview::read_cached_preview(
        rust::Str(dirUtf8.constData(), size_t(dirUtf8.size())),
        rust::Str(keyUtf8.constData(), size_t(keyUtf8.size())));
}

bool writeEntry(const QString &directory, bool isVaultDir, const QString &key, const QString &title,
                const QString &website, const std::optional<QString> &image)
{
    const QByteArray dirUtf8 = directory.toUtf8();
    const QByteArray keyUtf8 = key.toUtf8();
    const QByteArray titleUtf8 = title.toUtf8();
    const QByteArray websiteUtf8 = website.toUtf8();
    const QByteArray imageUtf8 = image ? image->toUtf8() : QByteArray{};
    return notes_link_preview::write_cached_preview_metadata(
        rust::Str(dirUtf8.constData(), size_t(dirUtf8.size())),
        isVaultDir,
        rust::Str(keyUtf8.constData(), size_t(keyUtf8.size())),
        rust::Str(titleUtf8.constData(), size_t(titleUtf8.size())),
        rust::Str(websiteUtf8.constData(), size_t(websiteUtf8.size())),
        image.has_value(),
        rust::Str(imageUtf8.constData(), size_t(imageUtf8.size())));
}

bool opaque(const QImage &image)
{
    if (!image.hasAlphaChannel())
        return true;
    const QImage argb = image.convertToFormat(QImage::Format_ARGB32);
    for (int y = 0; y < argb.height(); ++y) {
        const auto *line = reinterpret_cast<const QRgb *>(argb.constScanLine(y));
        for (int x = 0; x < argb.width(); ++x) {
            if (qAlpha(line[x]) < 255)
                return false;
        }
    }
    return true;
}

// Returns the saved image's file name, an empty name when the bytes are not a
// usable image, or nothing when the image could not be written.
std::optional<QString> saveImage(const QString &directory, bool isVaultDir, const QString &key, const QByteArray &bytes)
{
    QBuffer buffer;
    buffer.setData(bytes);
    buffer.open(QIODevice::ReadOnly);
    QImageReader reader(&buffer);
    reader.setAutoTransform(true);
    const auto format = reader.format();
    if (format != "jpeg" && format != "png" && format != "webp" && format != "gif" && format != "avif")
        return QString{};
    const QSize size = reader.size();
    if (size.isEmpty() || qint64(size.width()) * size.height() > 24'000'000)
        return QString{};
    if (size.width() > kThumbnailSize.width() || size.height() > kThumbnailSize.height())
        reader.setScaledSize(size.scaled(kThumbnailSize, Qt::KeepAspectRatio));
    const QImage image = reader.read();
    if (image.isNull())
        return QString{};

    // JPEG keeps photos small. PNG is only needed to keep transparency.
    const bool jpeg = opaque(image);
    const char *ext = jpeg ? "jpg" : "png";
    QByteArray data;
    QBuffer output(&data);
    output.open(QIODevice::WriteOnly);
    const bool encoded = jpeg ? image.convertToFormat(QImage::Format_RGB32).save(&output, "JPEG", 85)
                              : image.save(&output, "PNG");
    if (!encoded)
        return std::nullopt;

    const QByteArray dirUtf8 = directory.toUtf8();
    const QByteArray keyUtf8 = key.toUtf8();
    const rust::String saved = notes_link_preview::write_cached_preview_image(
        rust::Str(dirUtf8.constData(), size_t(dirUtf8.size())),
        isVaultDir,
        rust::Str(keyUtf8.constData(), size_t(keyUtf8.size())),
        rust::Str(ext),
        rust::Slice<const uint8_t>(reinterpret_cast<const uint8_t *>(data.constData()), size_t(data.size())));
    if (saved.empty())
        return std::nullopt;
    return toQString(saved);
}

} // namespace

void LinkThumbnailStore::setFolder(const QUrl &folder)
{
    if (folder_ == folder)
        return;
    folder_ = folder;
    emit folderChanged();
}

QString LinkThumbnailStore::storeDirectory() const
{
    const QString vault = vaultDirectory(folder_);
    return vault.isEmpty() ? appCacheDirectory() : vault;
}

QVariantMap LinkThumbnailStore::thumbnail(const QString &pageUrl) const
{
    const QUrl url(pageUrl);
    const QString directory = storeDirectory();
    const auto entry = readEntry(directory, entryKey(pageUrl));
    const QString request = directory + '\n' + pageUrl;
    const bool loading = pending_.contains(request);
    const bool failed = failed_.contains(request);
    const QString imagePath = toQString(entry.image_path);
    return {
        {QStringLiteral("source"), imagePath.isEmpty() ? QUrl{} : QUrl::fromLocalFile(imagePath)},
        {QStringLiteral("title"), toQString(entry.title)},
        {QStringLiteral("website"), entry.has_details ? toQString(entry.website) : url.host()},
        {QStringLiteral("supported"), isPreviewUrl(pageUrl)},
        {QStringLiteral("hasDetails"), entry.has_details},
        {QStringLiteral("complete"), entry.complete},
        {QStringLiteral("loading"), loading},
        {QStringLiteral("failed"), failed},
    };
}

void LinkThumbnailStore::requestThumbnail(const QString &pageUrl)
{
    const QUrl url(pageUrl);
    const QString vault = vaultDirectory(folder_);
    const bool isVaultDir = !vault.isEmpty();
    const QString directory = isVaultDir ? vault : appCacheDirectory();
    const QString request = directory + '\n' + pageUrl;
    if (!isPreviewUrl(pageUrl) || directory.isEmpty() || pending_.contains(request))
        return;
    const QString key = entryKey(pageUrl);
    const auto entry = readEntry(directory, key);
    failed_.remove(request);
    if (entry.complete) {
        emit thumbnailChanged(pageUrl);
        return;
    }

    pending_.insert(request);
    emit thumbnailChanged(pageUrl);
    const QString existingImage = toQString(entry.image_path);
    const QString imageName = existingImage.isEmpty() ? QString{} : QFileInfo(existingImage).fileName();
    download(network_, url, true,
             [this, pageUrl, request, directory, isVaultDir, key, imageName](const QUrl &resolvedUrl, const QByteArray &data, bool html) {
        if (data.isEmpty()) {
            failed_.insert(request);
        } else if (html) {
            const QByteArray urlUtf8 = resolvedUrl.toString().toUtf8();
            const auto preview = notes_link_preview::extract_page_preview(
                rust::Slice<const uint8_t>(reinterpret_cast<const uint8_t *>(data.constData()), size_t(data.size())),
                rust::Str(urlUtf8.constData(), size_t(urlUtf8.size())));
            const QString title = toQString(preview.title);
            const QString website = toQString(preview.website);
            const QString imageUrlStr = toQString(preview.image_url);
            if (imageName.isEmpty() && !imageUrlStr.isEmpty()) {
                download(network_, QUrl(imageUrlStr), false,
                         [this, pageUrl, request, directory, isVaultDir, key, title, website](const QUrl &, const QByteArray &bytes, bool) {
                    // A failed download or write is left unrecorded so the preview can be
                    // retried. An image that cannot be decoded is recorded as no image.
                    const auto image = bytes.isEmpty() ? std::nullopt : saveImage(directory, isVaultDir, key, bytes);
                    if (!writeEntry(directory, isVaultDir, key, title, website, image) || !image)
                        failed_.insert(request);
                    finish(pageUrl, request);
                });
                return;
            }
            if (!writeEntry(directory, isVaultDir, key, title, website, imageName))
                failed_.insert(request);
        } else {
            const auto image = saveImage(directory, isVaultDir, key, data);
            if (!image || image->isEmpty()
                || !writeEntry(directory, isVaultDir, key, resolvedUrl.fileName(), resolvedUrl.host(), image))
                failed_.insert(request);
        }
        finish(pageUrl, request);
    });
}

void LinkThumbnailStore::finish(const QString &pageUrl, const QString &request)
{
    pending_.remove(request);
    emit thumbnailChanged(pageUrl);
}
