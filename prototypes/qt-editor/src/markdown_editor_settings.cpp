#include "markdown_editor_settings.h"

#include <QtQml/qqml.h>

namespace {

constexpr auto textScaleKey = "markdownEditor/textScale";
constexpr auto defaultSourceModeKey = "markdownEditor/defaultSourceMode";
constexpr auto mediaAlignmentKey = "markdownEditor/mediaAlignment";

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
          int(Left), settings_.value(mediaAlignmentKey, int(Left)).toInt(), int(Center))))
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
