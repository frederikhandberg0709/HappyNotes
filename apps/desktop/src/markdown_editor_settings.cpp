#include "markdown_editor_settings.h"
#include "notes-desktop/src/settings_bridge.cxx.h"

#include <QtQml/qqml.h>

namespace {

const notes_settings::SettingsConstants &constants()
{
    static const auto c = notes_settings::settings_constants();
    return c;
}

} // namespace

void registerMarkdownEditorSettingsQmlType()
{
    qmlRegisterSingletonType<MarkdownEditorSettings>("Notes.Editor", 1, 0, "MarkdownEditorSettings",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new MarkdownEditorSettings; });
}

MarkdownEditorSettings::MarkdownEditorSettings(QObject *parent)
    : QObject(parent)
{
    const auto snapshot = notes_settings::load_markdown_editor_settings();
    textScale_ = snapshot.text_scale;
    defaultSourceMode_ = snapshot.default_source_mode;
    mediaAlignment_ = static_cast<MediaAlignment>(snapshot.media_alignment);
    paginatedEditorWidth_ = snapshot.paginated_editor_width;
    singlePageEditorWidth_ = snapshot.single_page_editor_width;
    fullWidthEditorWidth_ = snapshot.full_width_editor_width;
}

void MarkdownEditorSettings::persist()
{
    notes_settings::MarkdownEditorSettingsSnapshot snapshot;
    snapshot.text_scale = textScale_;
    snapshot.default_source_mode = defaultSourceMode_;
    snapshot.media_alignment = int(mediaAlignment_);
    snapshot.paginated_editor_width = paginatedEditorWidth_;
    snapshot.single_page_editor_width = singlePageEditorWidth_;
    snapshot.full_width_editor_width = fullWidthEditorWidth_;

    const auto saved = notes_settings::save_markdown_editor_settings(snapshot);
    textScale_ = saved.text_scale;
    defaultSourceMode_ = saved.default_source_mode;
    mediaAlignment_ = static_cast<MediaAlignment>(saved.media_alignment);
    paginatedEditorWidth_ = saved.paginated_editor_width;
    singlePageEditorWidth_ = saved.single_page_editor_width;
    fullWidthEditorWidth_ = saved.full_width_editor_width;
}

qreal MarkdownEditorSettings::minimumTextScale() const { return constants().min_text_scale; }
qreal MarkdownEditorSettings::maximumTextScale() const { return constants().max_text_scale; }
qreal MarkdownEditorSettings::defaultTextScale() const { return constants().default_text_scale; }
qreal MarkdownEditorSettings::textScaleStep() const { return constants().text_scale_step; }
qreal MarkdownEditorSettings::minimumEditorWidth() const { return constants().min_editor_width; }
qreal MarkdownEditorSettings::maximumEditorWidth() const { return constants().max_editor_width; }
qreal MarkdownEditorSettings::defaultPageEditorWidth() const { return constants().default_page_editor_width; }
qreal MarkdownEditorSettings::defaultFullWidthEditorWidth() const { return constants().default_full_width_editor_width; }
qreal MarkdownEditorSettings::editorWidthStep() const { return constants().editor_width_step; }

void MarkdownEditorSettings::setTextScale(qreal scale)
{
    const qreal prev = textScale_;
    textScale_ = scale;
    persist();
    if (!qFuzzyCompare(prev, textScale_))
        emit textScaleChanged();
}

void MarkdownEditorSettings::setDefaultSourceMode(bool sourceMode)
{
    if (defaultSourceMode_ == sourceMode)
        return;
    defaultSourceMode_ = sourceMode;
    persist();
    emit defaultSourceModeChanged();
}

void MarkdownEditorSettings::setMediaAlignment(MediaAlignment alignment)
{
    const MediaAlignment prev = mediaAlignment_;
    mediaAlignment_ = static_cast<MediaAlignment>(qBound(int(Left), int(alignment), int(Center)));
    if (prev == mediaAlignment_)
        return;
    persist();
    emit mediaAlignmentChanged();
}

void MarkdownEditorSettings::setPaginatedEditorWidth(qreal width)
{
    if (!qIsFinite(width))
        return;
    const qreal prev = paginatedEditorWidth_;
    paginatedEditorWidth_ = width;
    persist();
    if (!qFuzzyCompare(prev, paginatedEditorWidth_))
        emit paginatedEditorWidthChanged();
}

void MarkdownEditorSettings::setSinglePageEditorWidth(qreal width)
{
    if (!qIsFinite(width))
        return;
    const qreal prev = singlePageEditorWidth_;
    singlePageEditorWidth_ = width;
    persist();
    if (!qFuzzyCompare(prev, singlePageEditorWidth_))
        emit singlePageEditorWidthChanged();
}

void MarkdownEditorSettings::setFullWidthEditorWidth(qreal width)
{
    if (!qIsFinite(width))
        return;
    const qreal prev = fullWidthEditorWidth_;
    fullWidthEditorWidth_ = width;
    persist();
    if (!qFuzzyCompare(prev, fullWidthEditorWidth_))
        emit fullWidthEditorWidthChanged();
}
