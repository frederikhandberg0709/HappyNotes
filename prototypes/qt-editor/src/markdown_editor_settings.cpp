#include "markdown_editor_settings.h"

#include <QtQml/qqml.h>

namespace {

constexpr auto textScaleKey = "markdownEditor/textScale";
constexpr auto defaultSourceModeKey = "markdownEditor/defaultSourceMode";
constexpr auto mediaAlignmentKey = "markdownEditor/mediaAlignment";
constexpr auto paginatedEditorWidthKey = "markdownEditor/paginatedEditorWidth";
constexpr auto singlePageEditorWidthKey = "markdownEditor/singlePageEditorWidth";
constexpr auto fullWidthEditorWidthKey = "markdownEditor/fullWidthEditorWidth";

} // namespace

void registerMarkdownEditorSettingsQmlType()
{
    qmlRegisterSingletonType<MarkdownEditorSettings>("Notes.Editor", 1, 0, "MarkdownEditorSettings",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new MarkdownEditorSettings; });
}

MarkdownEditorSettings::MarkdownEditorSettings(QObject *parent)
    : QObject(parent),
      settings_(QStringLiteral("HAPPYDIAMOND"), QStringLiteral("HappyNotes")),
      textScale_(defaultTextScale()),
      defaultSourceMode_(settings_.value(defaultSourceModeKey, false).toBool()),
      mediaAlignment_(static_cast<MediaAlignment>(qBound(
          int(Left), settings_.value(mediaAlignmentKey, int(Left)).toInt(), int(Center)))),
      paginatedEditorWidth_(storedEditorWidth(paginatedEditorWidthKey, defaultPageEditorWidth())),
      singlePageEditorWidth_(storedEditorWidth(singlePageEditorWidthKey, defaultPageEditorWidth())),
      fullWidthEditorWidth_(storedEditorWidth(fullWidthEditorWidthKey, defaultFullWidthEditorWidth()))
{
    bool valid = false;
    const qreal scale = settings_.value(textScaleKey).toDouble(&valid);
    if (valid)
        textScale_ = boundedTextScale(scale);
}

qreal MarkdownEditorSettings::boundedTextScale(qreal scale) const
{
    return qIsFinite(scale) ? qBound(minimumTextScale(), scale, maximumTextScale()) : defaultTextScale();
}

void MarkdownEditorSettings::setTextScale(qreal scale)
{
    scale = boundedTextScale(scale);
    if (qFuzzyCompare(textScale_, scale))
        return;
    textScale_ = scale;
    settings_.setValue(textScaleKey, textScale_);
    emit textScaleChanged();
}

void MarkdownEditorSettings::setDefaultSourceMode(bool sourceMode)
{
    if (defaultSourceMode_ == sourceMode)
        return;
    defaultSourceMode_ = sourceMode;
    settings_.setValue(defaultSourceModeKey, defaultSourceMode_);
    emit defaultSourceModeChanged();
}

void MarkdownEditorSettings::setMediaAlignment(MediaAlignment alignment)
{
    alignment = static_cast<MediaAlignment>(qBound(int(Left), int(alignment), int(Center)));
    if (mediaAlignment_ == alignment)
        return;
    mediaAlignment_ = alignment;
    settings_.setValue(mediaAlignmentKey, int(mediaAlignment_));
    emit mediaAlignmentChanged();
}

qreal MarkdownEditorSettings::boundedEditorWidth(qreal width) const
{
    width = qRound(width / editorWidthStep()) * editorWidthStep();
    return qBound(minimumEditorWidth(), width, maximumEditorWidth());
}

qreal MarkdownEditorSettings::storedEditorWidth(const char *key, qreal fallback) const
{
    bool valid = false;
    const qreal width = settings_.value(key).toDouble(&valid);
    return valid && qIsFinite(width) ? boundedEditorWidth(width) : fallback;
}

bool MarkdownEditorSettings::storeEditorWidth(qreal &field, qreal width, const char *key)
{
    if (!qIsFinite(width))
        return false;
    width = boundedEditorWidth(width);
    if (qFuzzyCompare(field, width))
        return false;
    field = width;
    settings_.setValue(key, field);
    return true;
}

void MarkdownEditorSettings::setPaginatedEditorWidth(qreal width)
{
    if (storeEditorWidth(paginatedEditorWidth_, width, paginatedEditorWidthKey))
        emit paginatedEditorWidthChanged();
}

void MarkdownEditorSettings::setSinglePageEditorWidth(qreal width)
{
    if (storeEditorWidth(singlePageEditorWidth_, width, singlePageEditorWidthKey))
        emit singlePageEditorWidthChanged();
}

void MarkdownEditorSettings::setFullWidthEditorWidth(qreal width)
{
    if (storeEditorWidth(fullWidthEditorWidth_, width, fullWidthEditorWidthKey))
        emit fullWidthEditorWidthChanged();
}
