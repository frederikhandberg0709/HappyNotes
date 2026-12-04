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

namespace {
constexpr qsizetype kHtmlLimit = 1024 * 1024;
constexpr qsizetype kImageLimit = 5 * 1024 * 1024;
constexpr int kCacheEntries = 128;
constexpr QSize kThumbnailSize(720, 480);

bool previewUrl(const QUrl &url)
{
    return url.isValid() && !url.host().isEmpty() && url.userInfo().isEmpty()
        && (url.scheme() == "https" || url.scheme() == "http");
}

QString previewPath(const QString &pageUrl, const QString &extension)
{
    const QString cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (cache.isEmpty())
        return {};
    const auto key = QCryptographicHash::hash(pageUrl.toUtf8(), QCryptographicHash::Sha256);
    return cache + "/link-thumbnails/" + QString::fromLatin1(key.toHex()) + extension;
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

void trimCache(QDir folder, const QString &pattern)
{
    const auto files = folder.entryList({pattern}, QDir::Files, QDir::Time);
    for (qsizetype i = kCacheEntries; i < files.size(); ++i)
        folder.remove(files[i]);
}

QJsonObject cachedDetails(const QString &pageUrl)
{
    const QString path = previewPath(pageUrl, QStringLiteral(".json"));
    QFile file(path);
    if (path.isEmpty() || !file.open(QIODevice::ReadOnly))
        return {};
    return QJsonDocument::fromJson(file.read(16 * 1024)).object();
}

void cacheDetails(const QString &pageUrl, const QString &title, const QString &website)
{
    const QString path = previewPath(pageUrl, QStringLiteral(".json"));
    if (path.isEmpty())
        return;
    const QDir folder = QFileInfo(path).dir();
    if (!QDir().mkpath(folder.absolutePath()))
        return;
    const QJsonObject details{{QStringLiteral("title"), title.left(512)},
                              {QStringLiteral("website"), website.left(256)}};
    const auto data = QJsonDocument(details).toJson(QJsonDocument::Compact);
    QSaveFile file(path);
    if (file.open(QIODevice::WriteOnly) && file.write(data) == data.size() && file.commit())
        trimCache(folder, QStringLiteral("*.json"));
}

QString thumbnailPath(const QString &pageUrl)
{
    return previewPath(pageUrl, QStringLiteral(".png"));
}

bool cacheThumbnail(const QString &path, const QByteArray &bytes)
{
    QBuffer buffer;
    buffer.setData(bytes);
    buffer.open(QIODevice::ReadOnly);
    QImageReader reader(&buffer);
    reader.setAutoTransform(true);
    const auto format = reader.format();
    if (format != "jpeg" && format != "png" && format != "webp" && format != "gif" && format != "avif")
        return false;
    const QSize size = reader.size();
    if (size.isEmpty() || qint64(size.width()) * size.height() > 24'000'000)
        return false;
    if (size.width() > kThumbnailSize.width() || size.height() > kThumbnailSize.height())
        reader.setScaledSize(size.scaled(kThumbnailSize, Qt::KeepAspectRatio));

    const QImage image = reader.read();
    if (image.isNull() || path.isEmpty())
        return false;
    const QDir folder = QFileInfo(path).dir();
    if (!QDir().mkpath(folder.absolutePath()))
        return false;
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || !image.save(&file, "PNG") || !file.commit())
        return false;

    trimCache(folder, QStringLiteral("*.png"));
    return true;
}
}

QVariantMap LinkThumbnailStore::thumbnail(const QString &pageUrl) const
{
    const QString path = thumbnailPath(pageUrl);
    const QUrl source = QFileInfo(path).isFile() ? QUrl::fromLocalFile(path) : QUrl{};
    const QUrl url(pageUrl);
    const QJsonObject details = cachedDetails(pageUrl);
    return {
        {QStringLiteral("source"), source},
        {QStringLiteral("title"), details.value("title").toString()},
        {QStringLiteral("website"), details.value("website").toString(url.host())},
        {QStringLiteral("supported"), previewUrl(url)},
        {QStringLiteral("hasDetails"), !details.isEmpty()},
        {QStringLiteral("loading"), pending_.contains(pageUrl)},
        {QStringLiteral("failed"), failed_.contains(pageUrl)},
    };
}

void LinkThumbnailStore::requestThumbnail(const QString &pageUrl)
{
    const QUrl url(pageUrl);
    if (!previewUrl(url) || pending_.contains(pageUrl))
        return;
    const bool hasImage = QFileInfo(thumbnailPath(pageUrl)).isFile();
    if (hasImage && !cachedDetails(pageUrl).value("title").toString().isEmpty())
        return;

    pending_.insert(pageUrl);
    failed_.remove(pageUrl);
    emit thumbnailChanged(pageUrl);
    download(network_, url, true, [this, pageUrl, hasImage](const QUrl &resolvedUrl, const QByteArray &data, bool html) {
        if (html && !data.isEmpty()) {
            const auto preview = pagePreview(data, resolvedUrl);
            cacheDetails(pageUrl, preview.title, preview.website);
            if (!hasImage && !preview.image.isEmpty()) {
                emit thumbnailChanged(pageUrl);
                download(network_, preview.image, false, [this, pageUrl](const QUrl &, const QByteArray &imageBytes, bool) {
                    finish(pageUrl, imageBytes);
                });
                return;
            }
        } else if (!data.isEmpty()) {
            cacheDetails(pageUrl, resolvedUrl.fileName(), resolvedUrl.host());
        } else {
            failed_.insert(pageUrl);
        }
        finish(pageUrl, html ? QByteArray{} : data);
    });
}

void LinkThumbnailStore::finish(const QString &pageUrl, const QByteArray &imageBytes)
{
    const QString path = thumbnailPath(pageUrl);
    if (!QFileInfo(path).isFile() && (imageBytes.isEmpty() || !cacheThumbnail(path, imageBytes)))
        failed_.insert(pageUrl);
    pending_.remove(pageUrl);
    emit thumbnailChanged(pageUrl);
}
