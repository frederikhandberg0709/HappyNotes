#include "general_settings.h"
#include "notes-desktop/src/settings_bridge.cxx.h"

#include <QtQml/qqml.h>

namespace {

QString toQString(const rust::String &s)
{
    return QString::fromUtf8(s.data(), qsizetype(s.size()));
}

rust::String toRustString(const QString &s)
{
    const QByteArray utf8 = s.toUtf8();
    return rust::String(utf8.constData(), size_t(utf8.size()));
}

const notes_settings::SettingsConstants &constants()
{
    static const auto c = notes_settings::settings_constants();
    return c;
}

QString urlToLocalPath(const QUrl &url)
{
    if (url.isLocalFile())
        return url.toLocalFile();
    const QString raw = url.toString().trimmed();
    if (raw.isEmpty())
        return {};
    if (raw.startsWith(QStringLiteral("file:"), Qt::CaseInsensitive))
        return QUrl(raw).toLocalFile();
    return raw;
}

} // namespace

void registerGeneralSettingsQmlType()
{
    qmlRegisterSingletonType<GeneralSettings>("Notes.Editor", 1, 0, "GeneralSettings",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new GeneralSettings; });
}

GeneralSettings::GeneralSettings(QObject *parent)
    : QObject(parent)
{
    const auto snapshot = notes_settings::load_general_settings();
    autoSave_ = snapshot.auto_save;
    mediaFolderMode_ = static_cast<MediaFolderMode>(snapshot.media_folder_mode);
    mediaFolderPath_ = toQString(snapshot.media_folder_path);
    fullWidthToolbar_ = snapshot.full_width_toolbar;
    floatingSidebars_ = snapshot.floating_sidebars;
    sidebarBlur_ = snapshot.sidebar_blur;
    sidebarBlurRadius_ = snapshot.sidebar_blur_radius;
    sidebarOpacity_ = snapshot.sidebar_opacity;
    sidebarBorderOpacity_ = snapshot.sidebar_border_opacity;
    spaceSwitcherInSidebar_ = snapshot.space_switcher_in_sidebar;
    canvasNameLabels_ = snapshot.canvas_name_labels;
    canvasMinimap_ = snapshot.canvas_minimap;
}

void GeneralSettings::persist()
{
    notes_settings::GeneralSettingsSnapshot snapshot;
    snapshot.auto_save = autoSave_;
    snapshot.media_folder_mode = int(mediaFolderMode_);
    snapshot.media_folder_path = toRustString(mediaFolderPath_);
    snapshot.full_width_toolbar = fullWidthToolbar_;
    snapshot.floating_sidebars = floatingSidebars_;
    snapshot.sidebar_blur = sidebarBlur_;
    snapshot.sidebar_blur_radius = sidebarBlurRadius_;
    snapshot.sidebar_opacity = sidebarOpacity_;
    snapshot.sidebar_border_opacity = sidebarBorderOpacity_;
    snapshot.space_switcher_in_sidebar = spaceSwitcherInSidebar_;
    snapshot.canvas_name_labels = canvasNameLabels_;
    snapshot.canvas_minimap = canvasMinimap_;

    const auto saved = notes_settings::save_general_settings(snapshot);
    autoSave_ = saved.auto_save;
    mediaFolderMode_ = static_cast<MediaFolderMode>(saved.media_folder_mode);
    mediaFolderPath_ = toQString(saved.media_folder_path);
    fullWidthToolbar_ = saved.full_width_toolbar;
    floatingSidebars_ = saved.floating_sidebars;
    sidebarBlur_ = saved.sidebar_blur;
    sidebarBlurRadius_ = saved.sidebar_blur_radius;
    sidebarOpacity_ = saved.sidebar_opacity;
    sidebarBorderOpacity_ = saved.sidebar_border_opacity;
    spaceSwitcherInSidebar_ = saved.space_switcher_in_sidebar;
    canvasNameLabels_ = saved.canvas_name_labels;
    canvasMinimap_ = saved.canvas_minimap;
}

void GeneralSettings::setAutoSave(bool enabled)
{
    if (autoSave_ == enabled)
        return;
    autoSave_ = enabled;
    persist();
    emit autoSaveChanged();
}

void GeneralSettings::setMediaFolderMode(MediaFolderMode mode)
{
    mode = static_cast<MediaFolderMode>(qBound(int(SpaceSubfolder), int(mode), int(CurrentFileSubfolder)));
    if (mediaFolderMode_ == mode)
        return;
    mediaFolderMode_ = mode;
    persist();
    emit mediaFolderModeChanged();
}

void GeneralSettings::setMediaFolderPath(const QString &path)
{
    const QByteArray utf8 = path.toUtf8();
    const auto validation = notes_settings::validate_media_folder(rust::Str(utf8.constData(), size_t(utf8.size())));
    if (!validation.ok)
        return;
    const QString normalized = toQString(validation.normalized);
    if (mediaFolderPath_ == normalized)
        return;
    mediaFolderPath_ = normalized;
    persist();
    emit mediaFolderPathChanged();
}

QString GeneralSettings::defaultMediaFolderPath() const
{
    return toQString(constants().default_media_folder_path);
}

QVariantMap GeneralSettings::validateMediaFolderPath(const QString &rawPath) const
{
    const QByteArray utf8 = rawPath.toUtf8();
    const auto res = notes_settings::validate_media_folder(rust::Str(utf8.constData(), size_t(utf8.size())));
    if (!res.ok) {
        return {
            { QStringLiteral("ok"), false },
            { QStringLiteral("error"), toQString(res.error) },
        };
    }
    return {
        { QStringLiteral("ok"), true },
        { QStringLiteral("normalized"), toQString(res.normalized) },
        { QStringLiteral("usedDefault"), res.used_default },
    };
}

QVariantMap GeneralSettings::resolveChosenMediaFolder(const QUrl &workspaceUrl, const QUrl &chosenFolderUrl) const
{
    const QByteArray wsUtf8 = urlToLocalPath(workspaceUrl).toUtf8();
    const QByteArray chosenUtf8 = urlToLocalPath(chosenFolderUrl).toUtf8();
    const auto res = notes_settings::resolve_chosen_media_folder(
        rust::Str(wsUtf8.constData(), size_t(wsUtf8.size())),
        rust::Str(chosenUtf8.constData(), size_t(chosenUtf8.size())));
    if (!res.ok) {
        return {
            { QStringLiteral("ok"), false },
            { QStringLiteral("error"), toQString(res.error) },
        };
    }
    return {
        { QStringLiteral("ok"), true },
        { QStringLiteral("isSpaceRoot"), res.is_space_root },
        { QStringLiteral("relativePath"), toQString(res.relative_path) },
    };
}

void GeneralSettings::setFullWidthToolbar(bool enabled)
{
    if (fullWidthToolbar_ == enabled)
        return;
    fullWidthToolbar_ = enabled;
    persist();
    emit fullWidthToolbarChanged();
}

void GeneralSettings::setFloatingSidebars(bool enabled)
{
    if (floatingSidebars_ == enabled)
        return;
    floatingSidebars_ = enabled;
    persist();
    emit floatingSidebarsChanged();
}

void GeneralSettings::setSidebarBlur(bool enabled)
{
    if (sidebarBlur_ == enabled)
        return;
    sidebarBlur_ = enabled;
    persist();
    emit sidebarBlurChanged();
}

void GeneralSettings::setSidebarBlurRadius(int radius)
{
    radius = qBound(minimumSidebarBlurRadius(), radius, maximumSidebarBlurRadius());
    if (sidebarBlurRadius_ == radius)
        return;
    sidebarBlurRadius_ = radius;
    persist();
    emit sidebarBlurRadiusChanged();
}

int GeneralSettings::defaultSidebarBlurRadius() const { return constants().default_sidebar_blur_radius; }
int GeneralSettings::minimumSidebarBlurRadius() const { return constants().min_sidebar_blur_radius; }
int GeneralSettings::maximumSidebarBlurRadius() const { return constants().max_sidebar_blur_radius; }

void GeneralSettings::setSidebarOpacity(qreal opacity)
{
    opacity = qBound(0.0, opacity, 1.0);
    if (qFuzzyCompare(sidebarOpacity_, opacity))
        return;
    sidebarOpacity_ = opacity;
    persist();
    emit sidebarOpacityChanged();
}

qreal GeneralSettings::defaultSidebarOpacity() const { return constants().default_sidebar_opacity; }

void GeneralSettings::setSidebarBorderOpacity(qreal opacity)
{
    opacity = qBound(0.0, opacity, 1.0);
    if (qFuzzyCompare(sidebarBorderOpacity_, opacity))
        return;
    sidebarBorderOpacity_ = opacity;
    persist();
    emit sidebarBorderOpacityChanged();
}

qreal GeneralSettings::defaultSidebarBorderOpacity() const { return constants().default_sidebar_border_opacity; }

void GeneralSettings::setSpaceSwitcherInSidebar(bool enabled)
{
    if (spaceSwitcherInSidebar_ == enabled)
        return;
    spaceSwitcherInSidebar_ = enabled;
    persist();
    emit spaceSwitcherInSidebarChanged();
}

void GeneralSettings::setCanvasNameLabels(bool enabled)
{
    if (canvasNameLabels_ == enabled)
        return;
    canvasNameLabels_ = enabled;
    persist();
    emit canvasNameLabelsChanged();
}

void GeneralSettings::setCanvasMinimap(bool enabled)
{
    if (canvasMinimap_ == enabled)
        return;
    canvasMinimap_ = enabled;
    persist();
    emit canvasMinimapChanged();
}
