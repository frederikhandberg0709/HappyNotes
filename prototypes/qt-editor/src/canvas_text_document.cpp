#include "canvas_text_document.h"

#include <QColor>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQuickTextDocument>
#include <QTextBlock>
#include <QTextCursor>
#include <QTextDocument>
#include <qqml.h>

namespace {

const QString bold = QStringLiteral("bold");
const QString italic = QStringLiteral("italic");
const QString underline = QStringLiteral("underline");
const QString strikethrough = QStringLiteral("strikethrough");

void applyStyle(QTextCharFormat &format, const QString &style, bool enabled)
{
    if (style == bold)
        format.setFontWeight(enabled ? QFont::Bold : QFont::Normal);
    else if (style == italic)
        format.setFontItalic(enabled);
    else if (style == underline)
        format.setFontUnderline(enabled);
    else if (style == strikethrough)
        format.setFontStrikeOut(enabled);
}

QStringList textStyles(const QTextCharFormat &format)
{
    QStringList styles;
    if (format.fontWeight() >= QFont::Bold)
        styles.append(bold);
    if (format.fontItalic())
        styles.append(italic);
    if (format.fontUnderline())
        styles.append(underline);
    if (format.fontStrikeOut())
        styles.append(strikethrough);
    return styles;
}

} // namespace

void registerCanvasTextDocumentQmlType()
{
    qmlRegisterType<CanvasTextDocument>("Notes.Editor", 1, 0, "CanvasTextDocument");
}

void CanvasTextDocument::attach(QQuickTextDocument *document)
{
    Q_ASSERT(!m_document);
    m_document = document->textDocument();
    connect(m_document, &QTextDocument::contentsChanged, this, &CanvasTextDocument::revisionChanged);
    connect(m_document, &QTextDocument::modificationChanged, this, &CanvasTextDocument::modifiedChanged);
}

int CanvasTextDocument::revision() const
{
    return m_document ? m_document->revision() : 0;
}

bool CanvasTextDocument::modified() const
{
    return m_document && m_document->isModified();
}

void CanvasTextDocument::load(const QString &runs)
{
    auto *document = m_document.data();
    document->setUndoRedoEnabled(false);
    QTextCursor cursor(document);
    cursor.select(QTextCursor::Document);
    cursor.removeSelectedText();
    cursor.setCharFormat(QTextCharFormat());
    const auto content = QJsonDocument::fromJson(runs.toUtf8()).array();
    for (const auto &value : content) {
        const auto run = value.toObject();
        QTextCharFormat format;
        const QColor color(run.value("color").toString());
        if (color.isValid())
            format.setForeground(color);
        const auto styles = run.value("styles").toArray();
        for (const auto &style : styles)
            applyStyle(format, style.toString(), true);
        cursor.insertText(run.value("text").toString(), format);
    }
    document->setUndoRedoEnabled(true);
    document->setModified(false);
}

QString CanvasTextDocument::content() const
{
    QJsonArray runs;
    QJsonObject pendingFormat;
    QString pendingText;
    auto flush = [&] {
        if (pendingText.isEmpty())
            return;
        pendingFormat.insert("text", pendingText);
        runs.append(pendingFormat);
        pendingText.clear();
    };
    auto append = [&](const QString &text, const QTextCharFormat &format) {
        QJsonObject run{{"styles", QJsonArray::fromStringList(textStyles(format))}};
        if (format.hasProperty(QTextFormat::ForegroundBrush)) {
            const auto color = format.foreground().color();
            run.insert("color", color.name(color.alpha() == 255 ? QColor::HexRgb : QColor::HexArgb));
        }
        if (pendingFormat != run) {
            flush();
            pendingFormat = run;
        }
        pendingText += text;
    };
    for (auto block = m_document->begin(); block.isValid(); block = block.next()) {
        for (auto it = block.begin(); !it.atEnd(); ++it)
            append(it.fragment().text(), it.fragment().charFormat());
        if (block.next().isValid())
            append(QStringLiteral("\n"), QTextCharFormat());
    }
    flush();
    return QString::fromUtf8(QJsonDocument(runs).toJson(QJsonDocument::Compact));
}

QStringList CanvasTextDocument::styles(int start, int end) const
{
    if (!m_document || start >= end)
        return {};
    QStringList shared{bold, italic, underline, strikethrough};
    bool foundText = false;
    for (auto block = m_document->findBlock(start);
         block.isValid() && block.position() < end && !shared.isEmpty(); block = block.next()) {
        for (auto it = block.begin(); !it.atEnd(); ++it) {
            const auto fragment = it.fragment();
            if (fragment.position() >= end)
                break;
            if (fragment.position() + fragment.length() <= start)
                continue;
            const auto styles = textStyles(fragment.charFormat());
            shared.removeIf([&](const QString &style) { return !styles.contains(style); });
            foundText = true;
        }
    }
    return foundText ? shared : QStringList{};
}

void CanvasTextDocument::setStyle(int start, int end, const QString &style, bool enabled)
{
    auto *document = m_document.data();
    if (!document || start < 0 || start >= end || end >= document->characterCount())
        return;
    QTextCursor cursor(document);
    cursor.setPosition(start);
    cursor.setPosition(end, QTextCursor::KeepAnchor);
    QTextCharFormat format;
    applyStyle(format, style, enabled);
    cursor.mergeCharFormat(format);
}
