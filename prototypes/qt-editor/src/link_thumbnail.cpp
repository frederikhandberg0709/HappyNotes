#include "link_thumbnail.h"

#include <QBuffer>
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QImageReader>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkReply>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTextDocumentFragment>
#include <QTimer>
#include <QUrl>

#include <array>
#include <functional>
#include <memory>
#include <optional>

namespace {
constexpr qsizetype kHtmlLimit = 1024 * 1024;
constexpr qsizetype kImageLimit = 5 * 1024 * 1024;
constexpr QSize kThumbnailSize(720, 480);

bool previewUrl(const QUrl &url)
{
    return url.isValid() && !url.host().isEmpty() && url.userInfo().isEmpty()
        && (url.scheme() == "https" || url.scheme() == "http");
}

QString decodeText(QString content)
{
    return QTextDocumentFragment::fromHtml(content.replace(u'<', QStringLiteral("&lt;"))).toPlainText().trimmed();
}

struct PagePreview {
    QString title;
    QString website;
    QUrl image;
};

PagePreview pagePreview(const QByteArray &html, const QUrl &pageUrl)
{
    static const QRegularExpression tags(
        R"(<!--[\s\S]*?(?:-->|$)|<(script|style)\b(?:[^"'<>]|"[^"]*"|'[^']*')*>[\s\S]*?(?:</\1\s*>|$)|<title\b[^>]*>(?<title>[\s\S]*?)</title\s*>|</?(?<tag>[\w:-]+)\b(?<attrs>(?:[^"'<>]|"[^"]*"|'[^']*')*)>)",
        QRegularExpression::CaseInsensitiveOption);
    static const QRegularExpression attributes(
        R"attr(([^\s=/"'<>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>]+)))?)attr");
    QHash<QString, QString> metadata;
    QString htmlTitle;
    const QString source = QString::fromUtf8(html);
    QUrl baseUrl = pageUrl;
    bool hasBase = false;
    auto matches = tags.globalMatch(source);
    while (matches.hasNext()) {
        const auto tag = matches.next();
        const QString name = tag.captured(u"tag").toLower();
        if (htmlTitle.isEmpty() && tag.hasCaptured(u"title"))
            htmlTitle = decodeText(tag.captured(u"title")).simplified();
        if (name == "body" || (name == "head" && tag.capturedView().startsWith(u"</")))
            break;
        if (name != "meta" && (name != "base" || hasBase))
            continue;

        QString key;
        QString content;
        auto attrs = attributes.globalMatch(tag.captured(u"attrs"));
        while (attrs.hasNext()) {
            const auto attr = attrs.next();
            const auto attrName = attr.captured(1).toLower();
            const int valueGroup = attr.lastCapturedIndex();
            if (valueGroup < 2)
                continue;
            if (attrName == "property" || (attrName == "name" && key.isEmpty()))
                key = attr.captured(valueGroup).trimmed().toLower();
            else if ((name == "meta" && attrName == "content") || (name == "base" && attrName == "href"))
                content = attr.captured(valueGroup).trimmed();
        }
        if (content.isEmpty())
            continue;
        const QString value = decodeText(content);
        if (value.isEmpty())
            continue;
        if (name == "base") {
            const QUrl resolved = pageUrl.resolved(QUrl(value));
            if (previewUrl(resolved)) {
                baseUrl = resolved;
                hasBase = true;
            }
        } else if (!key.isEmpty() && !metadata.contains(key)) {
            metadata.insert(key, value);
        }
    }

    PagePreview preview;
    preview.title = metadata.value("og:title", metadata.value("twitter:title", htmlTitle)).simplified();
    preview.website = metadata.value("og:site_name", metadata.value("application-name", pageUrl.host())).simplified();
    const std::array<QString, 4> imageKeys{
        QStringLiteral("og:image:secure_url"), QStringLiteral("og:image"),
        QStringLiteral("twitter:image"), QStringLiteral("twitter:image:src")
    };
    for (const auto &key : imageKeys) {
        const QString image = metadata.value(key);
        const QUrl resolved = baseUrl.resolved(QUrl(image));
        if (!image.isEmpty() && previewUrl(resolved)
            && (pageUrl.scheme() != "https" || resolved.scheme() == "https")) {
            preview.image = resolved;
            break;
        }
    }
    return preview;
}

using DownloadFinished = std::function<void(const QUrl &, const QByteArray &, bool)>;

void download(QNetworkAccessManager &network, const QUrl &url, bool allowHtml, DownloadFinished finished)
{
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
        if (previewUrl(resolved) && (reply->url().scheme() != "https" || resolved.scheme() == "https"))
            reply->redirectAllowed();
        else
            reply->abort();
    });

    auto data = std::make_shared<QByteArray>();
    auto read = [reply, data, allowHtml] {
        const auto mime = reply->header(QNetworkRequest::ContentTypeHeader).toByteArray().toLower();
        const bool html = allowHtml && (mime.startsWith("text/html") || mime.startsWith("application/xhtml+xml"));
        const qsizetype limit = html ? kHtmlLimit : kImageLimit;
        if (reply->bytesAvailable() > 0)
            data->append(reply->read(limit + 1 - data->size()));
        return html;
    };
    QObject::connect(reply, &QNetworkReply::readyRead, reply, [reply, read, data] {
        const bool html = read();
        if (data->size() > (html ? kHtmlLimit : kImageLimit))
            reply->abort();
    });
    QObject::connect(reply, &QNetworkReply::finished, reply, [reply, read, data, finished] {
        const bool html = read();
        // A large HTML response still has usable metadata in its bounded prefix.
        const bool truncatedHtml = html && data->size() > kHtmlLimit;
        if (truncatedHtml)
            data->truncate(kHtmlLimit);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const bool success = status >= 200 && status < 300
            && (reply->error() == QNetworkReply::NoError || truncatedHtml)
            && data->size() <= kImageLimit;
        reply->deleteLater();
        finished(reply->url(), success ? *data : QByteArray{}, html);
    });
}


// Cache entries from before previews were stored in the vault. Keys are the raw page URL.
QString legacyDirectory()
{
    const QString cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    return cache.isEmpty() ? QString{} : cache + "/link-thumbnails";
}

QString vaultDirectory(const QUrl &folder)
{
    if (!folder.isLocalFile())
        return {};
    return QDir::cleanPath(folder.toLocalFile()) + "/.happynotes/link-previews";
}

QString hashKey(const QByteArray &bytes)
{
    return QString::fromLatin1(QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex());
}

QString entryKey(const QString &directory, const QString &pageUrl)
{
    if (directory == legacyDirectory())
        return hashKey(pageUrl.toUtf8());
    // The fragment is never sent, so URLs that differ only by it share a preview.
    return hashKey(QUrl(pageUrl).adjusted(QUrl::RemoveFragment).toString(QUrl::FullyEncoded).toUtf8());
}

bool plainFile(const QString &path)
{
    const QFileInfo info(path);
    return info.isFile() && !info.isSymLink();
}

bool plainDirectory(const QString &path)
{
    const QFileInfo info(path);
    return info.isDir() && !info.isSymLink();
}

bool ensureDirectory(const QString &directory)
{
    if (directory.isEmpty())
        return false;
    if (directory == legacyDirectory())
        return QDir().mkpath(directory);
    // Create `.happynotes/link-previews` without following links out of the vault.
    const QString parent = QFileInfo(directory).path();
    for (const QString &path : {parent, directory}) {
        QDir().mkdir(path);
        if (!plainDirectory(path))
            return false;
    }
    return true;
}

bool writeFile(const QString &path, const QByteArray &data)
{
    if (QFileInfo(path).isSymLink())
        return false;
    QSaveFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(data) == data.size() && file.commit();
}

struct Entry {
    QJsonObject details;
    QString image;

    bool exists() const { return !details.isEmpty() || !image.isEmpty(); }
    bool hasDetails() const { return details.contains(QStringLiteral("title")); }
    // An empty "image" records that the page has no usable image.
    bool complete() const
    {
        return hasDetails() && (!image.isEmpty() || details.value(QStringLiteral("image")) == QString{});
    }
};

Entry readEntry(const QString &directory, const QString &key)
{
    Entry entry;
    if (directory.isEmpty())
        return entry;
    const QString base = directory + '/' + key;
    QFile file(base + ".json");
    if (plainFile(file.fileName()) && file.open(QIODevice::ReadOnly))
        entry.details = QJsonDocument::fromJson(file.read(16 * 1024)).object();
    const QJsonValue image = entry.details.value(QStringLiteral("image"));
    // Only accept this entry's own image name, never a path from the JSON.
    const QStringList names = image.isString() ? QStringList{image.toString()}
                                               : QStringList{key + ".jpg", key + ".png"};
    for (const QString &name : names) {
        if ((name == key + ".jpg" || name == key + ".png") && plainFile(directory + '/' + name)) {
            entry.image = directory + '/' + name;
            break;
        }
    }
    return entry;
}

bool writeEntry(const QString &directory, const QString &key, const QString &title,
                const QString &website, const std::optional<QString> &image)
{
    if (!ensureDirectory(directory))
        return false;
    QJsonObject details{{QStringLiteral("title"), title.left(512)},
                        {QStringLiteral("website"), website.left(256)}};
    if (image)
        details.insert(QStringLiteral("image"), *image);
    return writeFile(directory + '/' + key + ".json", QJsonDocument(details).toJson(QJsonDocument::Compact));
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
std::optional<QString> saveImage(const QString &directory, const QString &key, const QByteArray &bytes)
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
    if (!ensureDirectory(directory))
        return std::nullopt;

    // JPEG keeps photos small. PNG is only needed to keep transparency.
    const bool jpeg = opaque(image);
    const QString name = key + (jpeg ? ".jpg" : ".png");
    QByteArray data;
    QBuffer output(&data);
    output.open(QIODevice::WriteOnly);
    const bool encoded = jpeg ? image.convertToFormat(QImage::Format_RGB32).save(&output, "JPEG", 85)
                              : image.save(&output, "PNG");
    if (!encoded || !writeFile(directory + '/' + name, data))
        return std::nullopt;
    const QString other = directory + '/' + key + (jpeg ? ".png" : ".jpg");
    if (plainFile(other))
        QFile::remove(other);
    return name;
}

// Copies a preview from the old app cache into the vault without a network request.
void adoptLegacyEntry(const QString &directory, const QString &key, const QString &pageUrl)
{
    const QString legacy = legacyDirectory();
    if (legacy.isEmpty() || directory == legacy)
        return;
    const Entry old = readEntry(legacy, entryKey(legacy, pageUrl));
    if (!old.exists())
        return;
    std::optional<QString> image;
    if (!old.image.isEmpty()) {
        QFile file(old.image);
        if (file.open(QIODevice::ReadOnly))
            image = saveImage(directory, key, file.read(kImageLimit));
        if (!image || image->isEmpty())
            image.reset();
    }
    if (old.hasDetails()) {
        writeEntry(directory, key, old.details.value("title").toString(),
                   old.details.value("website").toString(), image);
    }
}
}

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
    return vault.isEmpty() ? legacyDirectory() : vault;
}

QVariantMap LinkThumbnailStore::thumbnail(const QString &pageUrl) const
{
    const QUrl url(pageUrl);
    const QString directory = storeDirectory();
    Entry entry = readEntry(directory, entryKey(directory, pageUrl));
    bool legacy = false;
    if (!entry.exists() && directory != legacyDirectory()) {
        entry = readEntry(legacyDirectory(), entryKey(legacyDirectory(), pageUrl));
        legacy = entry.exists();
    }
    const QString request = directory + '\n' + pageUrl;
    const bool loading = pending_.contains(request);
    const bool failed = failed_.contains(request);
    return {
        {QStringLiteral("source"), entry.image.isEmpty() ? QUrl{} : QUrl::fromLocalFile(entry.image)},
        {QStringLiteral("title"), entry.details.value("title").toString()},
        {QStringLiteral("website"), entry.details.value("website").toString(url.host())},
        {QStringLiteral("supported"), previewUrl(url)},
        {QStringLiteral("hasDetails"), entry.hasDetails()},
        {QStringLiteral("complete"), !legacy && entry.complete()},
        // A preview the user loaded before: move it into the vault or fill in its details.
        {QStringLiteral("needsUpdate"), previewUrl(url) && !loading && !failed
            && (legacy || (!entry.image.isEmpty() && !entry.hasDetails()))},
        {QStringLiteral("loading"), loading},
        {QStringLiteral("failed"), failed},
    };
}

void LinkThumbnailStore::requestThumbnail(const QString &pageUrl)
{
    const QUrl url(pageUrl);
    const QString directory = storeDirectory();
    const QString request = directory + '\n' + pageUrl;
    if (!previewUrl(url) || directory.isEmpty() || pending_.contains(request))
        return;
    const QString key = entryKey(directory, pageUrl);
    Entry entry = readEntry(directory, key);
    if (!entry.exists()) {
        adoptLegacyEntry(directory, key, pageUrl);
        entry = readEntry(directory, key);
    }
    failed_.remove(request);
    if (entry.complete()) {
        emit thumbnailChanged(pageUrl);
        return;
    }

    pending_.insert(request);
    emit thumbnailChanged(pageUrl);
    const QString imageName = entry.image.isEmpty() ? QString{} : QFileInfo(entry.image).fileName();
    download(network_, url, true,
             [this, pageUrl, request, directory, key, imageName](const QUrl &resolvedUrl, const QByteArray &data, bool html) {
        if (data.isEmpty()) {
            failed_.insert(request);
        } else if (html) {
            const auto preview = pagePreview(data, resolvedUrl);
            if (imageName.isEmpty() && !preview.image.isEmpty()) {
                download(network_, preview.image, false,
                         [this, pageUrl, request, directory, key, preview](const QUrl &, const QByteArray &bytes, bool) {
                    // A failed download or write is left unrecorded so the preview can be
                    // retried. An image that cannot be decoded is recorded as no image.
                    const auto image = bytes.isEmpty() ? std::nullopt : saveImage(directory, key, bytes);
                    if (!writeEntry(directory, key, preview.title, preview.website, image) || !image)
                        failed_.insert(request);
                    finish(pageUrl, request);
                });
                return;
            }
            if (!writeEntry(directory, key, preview.title, preview.website, imageName))
                failed_.insert(request);
        } else {
            const auto image = saveImage(directory, key, data);
            if (!image || image->isEmpty()
                || !writeEntry(directory, key, resolvedUrl.fileName(), resolvedUrl.host(), image))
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
