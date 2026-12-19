#include "web_media_drop.h"

#include "notes-desktop/src/web_media_bridge.cxx.h"

#include <QBuffer>
#include <QClipboard>
#include <QDir>
#include <QDragEnterEvent>
#include <QDragLeaveEvent>
#include <QDragMoveEvent>
#include <QDropEvent>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMimeData>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QRegularExpression>
#include <QTemporaryFile>
#include <QTimer>
#include <QUrlQuery>

#include <algorithm>
#include <array>
#include <cmath>

namespace {
constexpr qint64 kMaxImageBytes = 50LL * 1024 * 1024;
constexpr qint64 kMaxVideoBytes = 250LL * 1024 * 1024;
constexpr int kInactivityTimeoutMs = 30000;
constexpr int kMaxRedirects = 8;
constexpr int kMaxBufferedDirectPayloads = 16;

constexpr std::array<const char *, 10> kSupportedDirectMimeTypes = {
    "image/png",
    "image/jpeg",
    "image/jpg",
    "image/webp",
    "image/gif",
    "image/svg+xml",
    "image/avif",
    "video/mp4",
    "video/webm",
    "video/quicktime",
};

bool isSupportedMediaExtension(const QString &ext)
{
    const QString lower = ext.toLower();
    return lower == QLatin1String("png")
        || lower == QLatin1String("jpg")
        || lower == QLatin1String("jpeg")
        || lower == QLatin1String("webp")
        || lower == QLatin1String("gif")
        || lower == QLatin1String("svg")
        || lower == QLatin1String("avif")
        || lower == QLatin1String("mp4")
        || lower == QLatin1String("webm")
        || lower == QLatin1String("mov");
}

bool isSupportedDataUri(const QString &value)
{
    const QString trimmed = value.trimmed();
    if (!trimmed.startsWith(QLatin1String("data:"), Qt::CaseInsensitive))
        return false;
    const qsizetype comma = trimmed.indexOf(QLatin1Char(','));
    if (comma < 0)
        return false;
    const QString header = trimmed.mid(5, comma - 5);
    const QString mime = header.section(QLatin1Char(';'), 0, 0).trimmed().toLower();
    for (const char *supported : kSupportedDirectMimeTypes) {
        if (mime == QLatin1String(supported))
            return true;
    }
    return false;
}

bool isAllowedHttpUrl(const QUrl &url)
{
    return url.isValid() && !url.host().isEmpty() && url.userInfo().isEmpty()
        && (url.scheme() == QLatin1String("http") || url.scheme() == QLatin1String("https"));
}

struct XMediaLink {
    QString statusId;
    bool isVideo = false;
    int oneBasedIndex = 1;
};

bool parseXMediaUrl(const QUrl &url, XMediaLink &out)
{
    if (!isAllowedHttpUrl(url))
        return false;
    const QString host = url.host().toLower();
    if (host != QLatin1String("x.com") && host != QLatin1String("www.x.com")
        && host != QLatin1String("mobile.x.com") && host != QLatin1String("twitter.com")
        && host != QLatin1String("www.twitter.com") && host != QLatin1String("mobile.twitter.com")) {
        return false;
    }
    static const QRegularExpression re(
        QStringLiteral(R"(^/(?:[^/]+)/(?:status|statuses)/(\d+)/(video|photo)/(\d+)(?:/.*)?$)"),
        QRegularExpression::CaseInsensitiveOption);
    const auto match = re.match(url.path());
    if (!match.hasMatch())
        return false;
    out.statusId = match.captured(1);
    out.isVideo = match.captured(2).compare(QLatin1String("video"), Qt::CaseInsensitive) == 0;
    out.oneBasedIndex = std::max(1, match.captured(3).toInt());
    return true;
}

QString xSyndicationToken(const QString &statusId)
{
    bool ok = false;
    const double idVal = statusId.toDouble(&ok);
    if (!ok || idVal <= 0.0)
        return QStringLiteral("4");
    const double scaled = (idVal / 1e15) * 3.14159265358979323846;
    // Base-36 encoding of integer + fractional digits, matching widgets.js's token generator.
    static constexpr char kDigits[] = "0123456789abcdefghijklmnopqrstuvwxyz";
    const qint64 whole = static_cast<qint64>(std::floor(scaled));
    double frac = scaled - static_cast<double>(whole);
    QString out;
    if (whole > 0) {
        qint64 n = whole;
        while (n > 0) {
            out.prepend(QLatin1Char(kDigits[n % 36]));
            n /= 36;
        }
    }
    for (int i = 0; i < 10 && frac > 1e-12; ++i) {
        frac *= 36.0;
        const int digit = std::clamp(static_cast<int>(std::floor(frac)), 0, 35);
        out.append(QLatin1Char(kDigits[digit]));
        frac -= digit;
    }
    out.remove(QLatin1Char('0'));
    return out.isEmpty() ? QStringLiteral("4") : out;
}

bool urlLooksLikeMedia(const QUrl &url)
{
    if (!url.isValid())
        return false;
    if (url.scheme().compare(QLatin1String("data"), Qt::CaseInsensitive) == 0)
        return isSupportedDataUri(url.toString());

    XMediaLink xLink;
    if (parseXMediaUrl(url, xLink))
        return true;

    if (isAllowedHttpUrl(url)) {
        const QByteArray utf8 = url.toString().toUtf8();
        if (notes_web_media::is_instagram_media_link(rust::Str(utf8.constData(), size_t(utf8.size()))))
            return true;
    }

    const QString path = url.path();
    const QString ext = QFileInfo(path).suffix();
    if (isSupportedMediaExtension(ext)) {
        if (url.isLocalFile())
            return QFileInfo(url.toLocalFile()).isFile();
        return isAllowedHttpUrl(url);
    }

    if (!isAllowedHttpUrl(url))
        return false;

    const QUrlQuery query(url);
    const auto items = query.queryItems(QUrl::FullyDecoded);
    for (const auto &pair : items) {
        const QString key = pair.first.toLower();
        if (key == QLatin1String("format") || key == QLatin1String("fm")
            || key == QLatin1String("ext") || key == QLatin1String("f")
            || key == QLatin1String("output")) {
            const QString val = pair.second.toLower();
            if (isSupportedMediaExtension(val) || val == QLatin1String("auto"))
                return true;
        }
    }
    return false;
}

bool htmlContainsMediaTag(const QString &html)
{
    static const QRegularExpression mediaTagRe(
        QStringLiteral(R"(<(?:img|video)\b)"),
        QRegularExpression::CaseInsensitiveOption);
    return mediaTagRe.match(html).hasMatch();
}

bool hasSupportedDirectFormat(const QMimeData *mime)
{
    if (!mime)
        return false;
    if (mime->hasImage())
        return true;
    const QStringList formats = mime->formats();
    for (const QString &fmt : formats) {
        const QString essence = fmt.section(QLatin1Char(';'), 0, 0).trimmed().toLower();
        for (const char *supported : kSupportedDirectMimeTypes) {
            if (essence == QLatin1String(supported))
                return true;
        }
    }
    return false;
}

bool canAcceptMimeData(const QMimeData *mime)
{
    if (!mime)
        return false;

    if (hasSupportedDirectFormat(mime))
        return true;

    if (mime->hasHtml() && htmlContainsMediaTag(mime->html()))
        return true;

    if (mime->hasUrls()) {
        for (const QUrl &url : mime->urls()) {
            if (urlLooksLikeMedia(url))
                return true;
        }
    }

    if (mime->hasText()) {
        const QString text = mime->text().trimmed();
        if (!text.isEmpty() && text.size() < 4096) {
            const QStringList lines = text.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
            bool any = false;
            bool allMedia = true;
            for (const QString &rawLine : lines) {
                const QString line = rawLine.trimmed();
                if (line.isEmpty() || line.startsWith(QLatin1Char('#')))
                    continue;
                any = true;
                const QString candidate = line.startsWith(QLatin1String("//"))
                    ? (QStringLiteral("https:") + line)
                    : line;
                if (!(isSupportedDataUri(candidate) || urlLooksLikeMedia(QUrl(candidate)))) {
                    allMedia = false;
                    break;
                }
            }
            if (any && allMedia)
                return true;
        }
    }

    return false;
}

bool extractDirectPayload(const QMimeData *mime, QByteArray &outBytes, QString &outMime)
{
    if (!mime)
        return false;

    // 1. Prefer raw supported image/video MIME bytes directly (keeps GIF/WebP/SVG/AVIF/MP4 intact).
    const QStringList formats = mime->formats();
    for (const char *supported : kSupportedDirectMimeTypes) {
        for (const QString &fmt : formats) {
            const QString essence = fmt.section(QLatin1Char(';'), 0, 0).trimmed().toLower();
            if (essence == QLatin1String(supported)) {
                const QByteArray bytes = mime->data(fmt);
                if (!bytes.isEmpty() && bytes.size() <= kMaxVideoBytes) {
                    outBytes = bytes;
                    outMime = essence == QLatin1String("image/jpg")
                        ? QStringLiteral("image/jpeg")
                        : essence;
                    return true;
                }
            }
        }
    }

    // 2. Fallback to Qt's decoded QImage (e.g. macOS Safari TIFF / Windows DIB) encoded as PNG.
    if (mime->hasImage()) {
        const QImage image = qvariant_cast<QImage>(mime->imageData());
        if (!image.isNull() && image.width() > 0 && image.height() > 0) {
            QByteArray encoded;
            QBuffer buffer(&encoded);
            buffer.open(QIODevice::WriteOnly);
            if (image.save(&buffer, "PNG") && !encoded.isEmpty()) {
                outBytes = std::move(encoded);
                outMime = QStringLiteral("image/png");
                return true;
            }
        }
    }

    return false;
}

QString friendlyNetworkError(QNetworkReply *reply, int httpStatus, bool abortedForSize, bool abortedForTimeout)
{
    if (abortedForSize)
        return QStringLiteral("Media file is too large to download.");
    if (abortedForTimeout)
        return QStringLiteral("Download timed out while waiting for the remote server.");
    if (httpStatus == 401 || httpStatus == 403) {
        return QStringLiteral("The remote server blocked downloading this media (HTTP %1).").arg(httpStatus);
    }
    if (httpStatus == 404 || httpStatus == 410) {
        return QStringLiteral("The media file could not be found on the remote server (HTTP %1).").arg(httpStatus);
    }
    if (httpStatus >= 400) {
        return QStringLiteral("Remote server returned an error (HTTP %1).").arg(httpStatus);
    }
    if (reply) {
        const QString err = reply->errorString().trimmed();
        if (!err.isEmpty())
            return err;
    }
    return QStringLiteral("Could not download media from the remote server.");
}
} // namespace

WebMediaDropArea::WebMediaDropArea(QQuickItem *parent)
    : QQuickItem(parent)
{
    setFlag(QQuickItem::ItemAcceptsDrops, true);
}

WebMediaDropArea::~WebMediaDropArea()
{
    cancelAll();
    directPayloads_.clear();
}

void WebMediaDropArea::setActive(bool active)
{
    if (active_ == active)
        return;
    active_ = active;
    if (!active_)
        setDragState(false, dragPosition_);
    emit activeChanged();
}

void WebMediaDropArea::setDragState(bool dragging, const QPointF &pos)
{
    const bool activeChangedFlag = (dragActive_ != dragging);
    const bool posChangedFlag = (dragPosition_ != pos);
    dragActive_ = dragging;
    dragPosition_ = pos;
    if (activeChangedFlag)
        emit dragActiveChanged();
    if (posChangedFlag)
        emit dragPositionChanged();
}

void WebMediaDropArea::dragEnterEvent(QDragEnterEvent *event)
{
    if (!active_ || !isEnabled() || !isVisible() || !canAcceptMimeData(event->mimeData())) {
        event->ignore();
        return;
    }
    event->setDropAction(Qt::CopyAction);
    event->accept();
    setDragState(true, event->position());
}

void WebMediaDropArea::dragMoveEvent(QDragMoveEvent *event)
{
    if (!active_ || !isEnabled() || !isVisible() || !canAcceptMimeData(event->mimeData())) {
        setDragState(false, dragPosition_);
        event->ignore();
        return;
    }
    event->setDropAction(Qt::CopyAction);
    event->accept();
    setDragState(true, event->position());
}

void WebMediaDropArea::dragLeaveEvent(QDragLeaveEvent *event)
{
    Q_UNUSED(event);
    setDragState(false, dragPosition_);
}

void WebMediaDropArea::dropEvent(QDropEvent *event)
{
    const QPointF dropPos = event->position();
    setDragState(false, dropPos);

    const QMimeData *mime = event->mimeData();
    if (!active_ || !isEnabled() || !isVisible() || !canAcceptMimeData(mime)) {
        event->ignore();
        return;
    }

    const QString html = mime->hasHtml() ? mime->html() : QString{};
    QStringList urls;
    if (mime->hasUrls()) {
        for (const QUrl &u : mime->urls()) {
            const QString s = u.toString();
            if (!s.isEmpty())
                urls.append(s);
        }
    }
    const QString text = mime->hasText() ? mime->text() : QString{};

    QString directPayloadId;
    QString directMimeType;
    QByteArray directBytes;
    if (extractDirectPayload(mime, directBytes, directMimeType)) {
        if (directPayloads_.size() >= kMaxBufferedDirectPayloads)
            directPayloads_.erase(directPayloads_.begin());
        directPayloadId = QStringLiteral("direct-%1").arg(nextPayloadId_++);
        directPayloads_.insert(directPayloadId, DirectPayload{std::move(directBytes), directMimeType});
    }

    event->setDropAction(Qt::CopyAction);
    event->accept();

    emit mediaDropped(dropPos.x(), dropPos.y(), html, urls, text, directPayloadId, directMimeType);
}

QString WebMediaDropArea::writeDirectPayloadToTempFile(const QString &payloadId)
{
    auto it = directPayloads_.find(payloadId);
    if (it == directPayloads_.end())
        return {};

    QTemporaryFile temp(QDir::tempPath() + QStringLiteral("/happynotes-webmedia-XXXXXX.tmp"));
    temp.setAutoRemove(false);
    if (!temp.open())
        return {};
    const qint64 written = temp.write(it->bytes);
    if (written != it->bytes.size() || !temp.flush()) {
        const QString path = temp.fileName();
        temp.close();
        QFile::remove(path);
        return {};
    }
    const QString path = temp.fileName();
    temp.close();
    return path;
}

void WebMediaDropArea::releaseDirectPayload(const QString &payloadId)
{
    if (!payloadId.isEmpty())
        directPayloads_.remove(payloadId);
}

QVariantMap WebMediaDropArea::readClipboard()
{
    QVariantMap out;
    const QClipboard *clipboard = QGuiApplication::clipboard();
    const QMimeData *mime = clipboard ? clipboard->mimeData() : nullptr;
    if (!mime)
        return out;

    const QString html = mime->hasHtml() ? mime->html() : QString{};
    QStringList urls;
    if (mime->hasUrls()) {
        for (const QUrl &u : mime->urls()) {
            const QString s = u.toString();
            if (!s.isEmpty())
                urls.append(s);
        }
    }
    const QString text = mime->hasText() ? mime->text() : QString{};

    QString directPayloadId;
    QString directMimeType;
    QByteArray directBytes;
    if (extractDirectPayload(mime, directBytes, directMimeType)) {
        if (directPayloads_.size() >= kMaxBufferedDirectPayloads)
            directPayloads_.erase(directPayloads_.begin());
        directPayloadId = QStringLiteral("direct-%1").arg(nextPayloadId_++);
        directPayloads_.insert(directPayloadId, DirectPayload{std::move(directBytes), directMimeType});
    }

    out.insert(QStringLiteral("html"), html);
    out.insert(QStringLiteral("urls"), urls);
    out.insert(QStringLiteral("text"), text);
    out.insert(QStringLiteral("directPayloadId"), directPayloadId);
    out.insert(QStringLiteral("directMimeType"), directMimeType);
    return out;
}

void WebMediaDropArea::startDownload(const QString &jobId,
                                     const QString &urlStr,
                                     const QString &referer,
                                     bool isVideo)
{
    if (jobId.isEmpty())
        return;

    const QUrl url(urlStr.trimmed());
    if (!isAllowedHttpUrl(url)) {
        emit downloadFailed(jobId, QStringLiteral("Only HTTP and HTTPS media URLs can be downloaded."), 0);
        return;
    }

    cancelJob(jobId);

    XMediaLink xLink;
    if (parseXMediaUrl(url, xLink)) {
        resolveXMediaAndDownload(jobId, xLink.statusId, xLink.isVideo, xLink.oneBasedIndex, urlStr.trimmed());
        return;
    }

    const QByteArray urlUtf8 = urlStr.trimmed().toUtf8();
    const rust::String embedUrl =
        notes_web_media::instagram_embed_url(rust::Str(urlUtf8.constData(), size_t(urlUtf8.size())));
    if (!embedUrl.empty()) {
        resolveInstagramMediaAndDownload(
            jobId, QUrl(QString::fromUtf8(embedUrl.data(), qsizetype(embedUrl.size()))), urlStr.trimmed());
        return;
    }

    // Try without a foreign Referer first (many CDNs accept clean requests); on 403 retry with Referer.
    beginRequest(jobId, url, referer.trimmed(), isVideo, false, false);
}

void WebMediaDropArea::resolveXMediaAndDownload(const QString &jobId,
                                                const QString &statusId,
                                                bool wantVideo,
                                                int oneBasedIndex,
                                                const QString &originalUrl)
{
    QUrl apiUrl(QStringLiteral("https://cdn.syndication.twimg.com/tweet-result"));
    QUrlQuery query;
    query.addQueryItem(QStringLiteral("id"), statusId);
    query.addQueryItem(QStringLiteral("lang"), QStringLiteral("en"));
    query.addQueryItem(QStringLiteral("token"), xSyndicationToken(statusId));
    apiUrl.setQuery(query);

    QNetworkRequest request(apiUrl);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::UserVerifiedRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setRawHeader("Accept", "application/json");
    request.setRawHeader(
        "User-Agent",
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36");

    QNetworkReply *reply = network_.get(request);
    resolveReplies_.insert(jobId, reply);

    QTimer::singleShot(15000, reply, [reply]() {
        if (reply->isRunning())
            reply->abort();
    });

    connect(reply, &QNetworkReply::redirected, reply, [reply](const QUrl &target) {
        const QUrl resolved = reply->url().resolved(target);
        if (isAllowedHttpUrl(resolved))
            reply->redirectAllowed();
        else
            reply->abort();
    });

    connect(reply, &QNetworkReply::finished, this,
            [this, jobId, reply, wantVideo, oneBasedIndex, originalUrl]() {
                const bool tracked = resolveReplies_.value(jobId) == reply;
                if (tracked)
                    resolveReplies_.remove(jobId);

                const int httpStatus =
                    reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
                const QByteArray body =
                    (reply->error() == QNetworkReply::NoError) ? reply->readAll() : QByteArray{};
                reply->deleteLater();

                if (!tracked)
                    return;

                if (body.isEmpty() || httpStatus < 200 || httpStatus >= 300) {
                    emit downloadFailed(
                        jobId,
                        QStringLiteral("Could not extract media from this X post (the post may be private or restricted)."),
                        httpStatus);
                    return;
                }

                const QJsonObject rootObj = QJsonDocument::fromJson(body).object();
                const QJsonArray mediaDetails = rootObj.value(QStringLiteral("mediaDetails")).toArray();

                QUrl resolvedMediaUrl;
                auto pickVideoVariant = [](const QJsonArray &variants) -> QUrl {
                    QUrl bestUrl;
                    qint64 bestBitrate = -1;
                    for (const QJsonValue &val : variants) {
                        const QJsonObject v = val.toObject();
                        const QString ct = v.value(QStringLiteral("content_type")).toString().toLower();
                        if (ct != QLatin1String("video/mp4") && ct != QLatin1String("video/webm"))
                            continue;
                        const QUrl candidate(v.value(QStringLiteral("url")).toString());
                        if (!isAllowedHttpUrl(candidate))
                            continue;
                        const qint64 bitrate = v.value(QStringLiteral("bitrate")).toInteger(0);
                        if (!bestUrl.isValid() || bitrate >= bestBitrate) {
                            bestBitrate = bitrate;
                            bestUrl = candidate;
                        }
                    }
                    return bestUrl;
                };

                if (!mediaDetails.isEmpty()) {
                    const int idx = std::clamp(oneBasedIndex - 1, 0, static_cast<int>(mediaDetails.size()) - 1);
                    const QJsonObject item = mediaDetails.at(idx).toObject();
                    if (wantVideo) {
                        const QJsonArray variants =
                            item.value(QStringLiteral("video_info")).toObject().value(QStringLiteral("variants")).toArray();
                        resolvedMediaUrl = pickVideoVariant(variants);
                    } else {
                        const QUrl photoUrl(item.value(QStringLiteral("media_url_https")).toString());
                        if (isAllowedHttpUrl(photoUrl))
                            resolvedMediaUrl = photoUrl;
                    }
                }

                if (!resolvedMediaUrl.isValid() && wantVideo) {
                    const QJsonArray variants =
                        rootObj.value(QStringLiteral("video")).toObject().value(QStringLiteral("variants")).toArray();
                    resolvedMediaUrl = pickVideoVariant(variants);
                }

                if (!resolvedMediaUrl.isValid()) {
                    emit downloadFailed(
                        jobId,
                        QStringLiteral("No downloadable %1 was found on this X post.")
                            .arg(wantVideo ? QStringLiteral("video") : QStringLiteral("image")),
                        httpStatus);
                    return;
                }

                beginRequest(jobId, resolvedMediaUrl, originalUrl, wantVideo, false, false);
            });
}

void WebMediaDropArea::resolveInstagramMediaAndDownload(const QString &jobId,
                                                        const QUrl &embedUrl,
                                                        const QString &originalUrl)
{
    QNetworkRequest request(embedUrl);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::UserVerifiedRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setMaximumRedirectsAllowed(kMaxRedirects);
    request.setRawHeader("Accept", "text/html");
    // Instagram renders the embed's media data on the server only for non-browser clients;
    // a desktop-browser User-Agent gets an empty shell that loads it with JavaScript.
    request.setRawHeader("User-Agent", "HappyNotes/Desktop");

    QNetworkReply *reply = network_.get(request);
    resolveReplies_.insert(jobId, reply);
    const qint64 maxBytes = qint64(notes_web_media::instagram_embed_fetch_limit());

    QTimer::singleShot(15000, reply, [reply]() {
        if (reply->isRunning())
            reply->abort();
    });

    connect(reply, &QNetworkReply::redirected, reply, [reply](const QUrl &target) {
        const QUrl resolved = reply->url().resolved(target);
        if (isAllowedHttpUrl(resolved))
            reply->redirectAllowed();
        else
            reply->abort();
    });

    connect(reply, &QNetworkReply::downloadProgress, reply, [reply, maxBytes](qint64 received, qint64) {
        if (received > maxBytes)
            reply->abort();
    });

    connect(reply, &QNetworkReply::finished, this, [this, jobId, reply, originalUrl]() {
        const bool tracked = resolveReplies_.value(jobId) == reply;
        if (tracked)
            resolveReplies_.remove(jobId);

        const int httpStatus = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body =
            (reply->error() == QNetworkReply::NoError) ? reply->readAll() : QByteArray{};
        reply->deleteLater();

        if (!tracked)
            return;

        const QByteArray urlUtf8 = originalUrl.toUtf8();
        const notes_web_media::ResolvedMediaDto resolved = notes_web_media::pick_instagram_media_url(
            rust::Str(urlUtf8.constData(), size_t(urlUtf8.size())),
            rust::Slice<const std::uint8_t>(reinterpret_cast<const std::uint8_t *>(body.constData()),
                                            size_t(body.size())));
        const QUrl mediaUrl(QString::fromUtf8(resolved.url.data(), qsizetype(resolved.url.size())));
        if (!resolved.error.empty() || !isAllowedHttpUrl(mediaUrl)) {
            emit downloadFailed(
                jobId,
                QString::fromUtf8(resolved.error.data(), qsizetype(resolved.error.size())),
                httpStatus);
            return;
        }

        beginRequest(jobId, mediaUrl, originalUrl, resolved.is_video, false, false);
    });
}

void WebMediaDropArea::beginRequest(const QString &jobId,
                                    const QUrl &url,
                                    const QString &referer,
                                    bool isVideo,
                                    bool sendReferer,
                                    bool alreadyRetried)
{
    auto *tempFile = new QTemporaryFile(
        QDir::tempPath() + QStringLiteral("/happynotes-webmedia-XXXXXX.tmp"), this);
    tempFile->setAutoRemove(false);
    if (!tempFile->open()) {
        delete tempFile;
        emit downloadFailed(jobId, QStringLiteral("Could not create a temporary file for download."), 0);
        return;
    }

    QNetworkRequest request(url.adjusted(QUrl::RemoveFragment));
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::UserVerifiedRedirectPolicy);
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::AuthenticationReuseAttribute, QNetworkRequest::Manual);
    request.setMaximumRedirectsAllowed(kMaxRedirects);
    request.setRawHeader(
        "Accept",
        isVideo
            ? "video/mp4,video/webm,video/quicktime,video/*;q=0.9,*/*;q=0.5"
            : "image/avif,image/webp,image/png,image/jpeg,image/gif,image/svg+xml,image/*;q=0.9,video/*;q=0.5,*/*;q=0.3");
    request.setRawHeader(
        "User-Agent",
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36");
    if (sendReferer && !referer.isEmpty()) {
        const QUrl refUrl(referer);
        if (isAllowedHttpUrl(refUrl))
            request.setRawHeader("Referer", refUrl.toEncoded());
    }

    QNetworkReply *reply = network_.get(request);
    reply->setReadBufferSize(256 * 1024);

    auto *timer = new QTimer(this);
    timer->setSingleShot(true);
    timer->setInterval(kInactivityTimeoutMs);

    ActiveDownload job;
    job.reply = reply;
    job.tempFile = tempFile;
    job.timeoutTimer = timer;
    job.originalUrl = url;
    job.referer = referer;
    job.isVideo = isVideo;
    job.retriedWithReferer = alreadyRetried;
    job.maxBytes = isVideo ? kMaxVideoBytes : kMaxImageBytes;
    downloads_.insert(jobId, job);

    connect(timer, &QTimer::timeout, this, [this, jobId]() {
        auto it = downloads_.find(jobId);
        if (it == downloads_.end() || !it->reply)
            return;
        it->abortedForTimeout = true;
        it->reply->abort();
    });
    timer->start();

    connect(reply, &QNetworkReply::redirected, this, [this, jobId, reply](const QUrl &target) {
        auto it = downloads_.find(jobId);
        if (it == downloads_.end() || it->reply != reply)
            return;
        const QUrl resolved = reply->url().resolved(target);
        if (isAllowedHttpUrl(resolved)) {
            if (it->timeoutTimer)
                it->timeoutTimer->start();
            reply->redirectAllowed();
        } else {
            reply->abort();
        }
    });

    connect(reply, &QNetworkReply::metaDataChanged, this, [this, jobId, reply]() {
        auto it = downloads_.find(jobId);
        if (it == downloads_.end() || it->reply != reply)
            return;
        const QString mime = reply->header(QNetworkRequest::ContentTypeHeader).toString().toLower();
        if (mime.startsWith(QLatin1String("video/"))) {
            it->isVideo = true;
            it->maxBytes = kMaxVideoBytes;
        }
        const QVariant lenVar = reply->header(QNetworkRequest::ContentLengthHeader);
        if (lenVar.isValid()) {
            const qint64 contentLen = lenVar.toLongLong();
            if (contentLen > it->maxBytes) {
                it->abortedForSize = true;
                reply->abort();
            }
        }
    });

    connect(reply, &QNetworkReply::downloadProgress, this,
            [this, jobId, reply](qint64 received, qint64 total) {
                auto it = downloads_.find(jobId);
                if (it == downloads_.end() || it->reply != reply || it->cancelled)
                    return;
                emit downloadProgress(jobId, received, total);
            });

    connect(reply, &QNetworkReply::readyRead, this, [this, jobId, reply]() {
        auto it = downloads_.find(jobId);
        if (it == downloads_.end() || it->reply != reply || !it->tempFile)
            return;
        if (it->timeoutTimer)
            it->timeoutTimer->start();
        while (reply->bytesAvailable() > 0) {
            const QByteArray chunk = reply->read(64 * 1024);
            if (chunk.isEmpty())
                break;
            it->bytesWritten += chunk.size();
            if (it->bytesWritten > it->maxBytes) {
                it->abortedForSize = true;
                reply->abort();
                return;
            }
            if (it->tempFile->write(chunk) != chunk.size()) {
                reply->abort();
                return;
            }
        }
    });

    connect(reply, &QNetworkReply::finished, this, [this, jobId, reply]() {
        auto it = downloads_.find(jobId);
        if (it == downloads_.end() || it->reply != reply) {
            reply->deleteLater();
            return;
        }

        if (it->timeoutTimer)
            it->timeoutTimer->stop();

        if (it->cancelled) {
            cleanupDownload(jobId, true);
            return;
        }

        // Drain any remaining buffered bytes on normal completion.
        if (reply->error() == QNetworkReply::NoError && it->tempFile && reply->bytesAvailable() > 0) {
            const QByteArray tail = reply->readAll();
            it->bytesWritten += tail.size();
            if (it->bytesWritten > it->maxBytes) {
                it->abortedForSize = true;
            } else {
                it->tempFile->write(tail);
            }
        }

        const int httpStatus = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();

        // Retry once with Referer when a server rejects a referer-less request with 403.
        if (httpStatus == 403 && !it->retriedWithReferer && !it->referer.isEmpty()
            && !it->abortedForSize && !it->abortedForTimeout) {
            const QUrl retryUrl = it->originalUrl;
            const QString retryReferer = it->referer;
            const bool retryVideo = it->isVideo;
            cleanupDownload(jobId, true);
            beginRequest(jobId, retryUrl, retryReferer, retryVideo, true, true);
            return;
        }

        const bool ok = !it->abortedForSize && !it->abortedForTimeout
            && reply->error() == QNetworkReply::NoError
            && httpStatus >= 200 && httpStatus < 300
            && it->bytesWritten > 0
            && it->tempFile && it->tempFile->flush();

        if (!ok) {
            const QString errorMsg = friendlyNetworkError(
                reply, httpStatus, it->abortedForSize, it->abortedForTimeout);
            cleanupDownload(jobId, true);
            emit downloadFailed(jobId, errorMsg, httpStatus);
            return;
        }

        const QString tempPath = it->tempFile->fileName();
        const QString finalUrl = reply->url().toString();
        const QString contentDisposition =
            QString::fromUtf8(reply->rawHeader("Content-Disposition"));
        const QString contentType =
            reply->header(QNetworkRequest::ContentTypeHeader).toString();
        it->tempFile->close();

        cleanupDownload(jobId, false);
        emit downloadFinished(jobId, tempPath, finalUrl, contentDisposition, contentType);
    });
}

void WebMediaDropArea::cancelJob(const QString &jobId)
{
    if (auto resolveIt = resolveReplies_.find(jobId); resolveIt != resolveReplies_.end()) {
        QNetworkReply *reply = resolveIt.value();
        resolveReplies_.erase(resolveIt);
        if (reply) {
            reply->disconnect(this);
            if (reply->isRunning())
                reply->abort();
            reply->deleteLater();
        }
    }
    auto it = downloads_.find(jobId);
    if (it == downloads_.end())
        return;
    it->cancelled = true;
    if (it->timeoutTimer)
        it->timeoutTimer->stop();
    if (it->reply && it->reply->isRunning())
        it->reply->abort();
    cleanupDownload(jobId, true);
}

void WebMediaDropArea::cancelAll()
{
    const QStringList resolveIds = resolveReplies_.keys();
    for (const QString &id : resolveIds)
        cancelJob(id);
    const QStringList ids = downloads_.keys();
    for (const QString &id : ids)
        cancelJob(id);
}

void WebMediaDropArea::cleanupDownload(const QString &jobId, bool removeTempFile)
{
    auto it = downloads_.find(jobId);
    if (it == downloads_.end())
        return;
    ActiveDownload job = *it;
    downloads_.erase(it);

    if (job.timeoutTimer) {
        job.timeoutTimer->stop();
        job.timeoutTimer->deleteLater();
    }
    if (job.reply) {
        job.reply->disconnect(this);
        job.reply->deleteLater();
    }
    if (job.tempFile) {
        const QString path = job.tempFile->fileName();
        job.tempFile->close();
        delete job.tempFile;
        if (removeTempFile && !path.isEmpty())
            QFile::remove(path);
    }
}
