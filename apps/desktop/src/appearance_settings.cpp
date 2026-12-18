#include "appearance_settings.h"
#include "native_blur_region.h"
#include "notes-desktop/src/settings_bridge.cxx.h"
#include "window_title_bar.h"
#include "window_backdrop.h"

#include <QGuiApplication>
#include <QPlatformSurfaceEvent>
#include <QPointer>
#include <QQuickWindow>
#include <QStyleHints>
#include <QtQml/qqml.h>

#include <cmath>

namespace {

QPointer<AppearanceSettings> appearanceSettings;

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

void applyBackground(QPalette &palette, QPalette::ColorRole role, int shade)
{
    if (shade == AppearanceSettings::MatchAppShade) {
        for (const auto group : {QPalette::Active, QPalette::Inactive, QPalette::Disabled})
            palette.setBrush(group, role, palette.brush(group, QPalette::Window));
    } else if (shade >= 0) {
        palette.setColor(role, QColor(shade, shade, shade));
    }
}

qreal linearColorChannel(qreal channel)
{
    return channel <= 0.04045 ? channel / 12.92 : std::pow((channel + 0.055) / 1.055, 2.4);
}

qreal luminance(const QColor &color)
{
    return 0.2126 * linearColorChannel(color.redF())
        + 0.7152 * linearColorChannel(color.greenF())
        + 0.0722 * linearColorChannel(color.blueF());
}

QColor contrastingAccent(const QColor &color, const QColor &background)
{
    const qreal backdrop = luminance(background);
    const qreal toward = (backdrop + 0.05) / 0.05 >= 1.05 / (backdrop + 0.05) ? 0.0 : 1.0;
    for (int step = 0; step < 20; ++step) {
        const qreal mix = step / 20.0;
        const QColor accent = QColor::fromRgbF(
            color.redF() * (1 - mix) + toward * mix,
            color.greenF() * (1 - mix) + toward * mix,
            color.blueF() * (1 - mix) + toward * mix);
        const qreal foreground = luminance(accent);
        if ((qMax(foreground, backdrop) + 0.05) / (qMin(foreground, backdrop) + 0.05) >= 5.0)
            return accent;
    }
    return toward == 0 ? Qt::black : Qt::white;
}

bool isDark(const QPalette &palette)
{
    return palette.color(QPalette::Base).lightnessF() < 0.5;
}

QPalette contrastPalette(bool dark)
{
    const QColor text(dark ? "#f5f5f7" : "#1d1d1f");
    const QColor window(dark ? "#242427" : "#f5f5f7");
    QPalette palette(window, window);
    palette.setColor(QPalette::WindowText, text);
    palette.setColor(QPalette::Text, text);
    palette.setColor(QPalette::ButtonText, text);
    palette.setColor(QPalette::ToolTipText, text);
    palette.setColor(QPalette::ToolTipBase, window);
    palette.setColor(QPalette::Base, QColor(dark ? "#1c1c1e" : "#ffffff"));
    palette.setColor(QPalette::AlternateBase, QColor(dark ? "#303034" : "#ededf0"));
    palette.setColor(QPalette::Light, QColor(dark ? "#444449" : "#ffffff"));
    palette.setColor(QPalette::Midlight, QColor(dark ? "#39393d" : "#e4e4e7"));
    palette.setColor(QPalette::Mid, QColor(dark ? "#48484e" : "#d1d1d6"));
    palette.setColor(QPalette::Dark, QColor(dark ? "#19191b" : "#ababaf"));
    palette.setColor(QPalette::Shadow, QColor(dark ? "#101011" : "#77777d"));
    palette.setColor(QPalette::BrightText, Qt::white);
    palette.setColor(QPalette::PlaceholderText, QColor(dark ? "#b3b3bd" : "#62626b"));
    palette.setColor(QPalette::Link, QColor(dark ? "#8ac5ff" : "#0054a8"));
    palette.setColor(QPalette::LinkVisited, QColor(dark ? "#d5a9ff" : "#6e409a"));
    palette.setColor(QPalette::Highlight, QColor(dark ? "#a3cfff" : "#0054a8"));
    palette.setColor(QPalette::HighlightedText, dark ? Qt::black : Qt::white);
#if QT_VERSION >= QT_VERSION_CHECK(6, 6, 0)
    palette.setColor(QPalette::Accent, palette.color(QPalette::Highlight));
#endif
    const QColor disabled(dark ? "#9a9aa1" : "#66666f");
    for (const auto role : {QPalette::WindowText, QPalette::Text, QPalette::ButtonText})
        palette.setColor(QPalette::Disabled, role, disabled);
    return palette;
}

} // namespace

void registerAppearanceSettingsQmlType()
{
    QQuickWindow::setDefaultAlphaBuffer(true);
    qmlRegisterSingletonType<AppearanceSettings>("Notes.Editor", 1, 0, "AppearanceSettings",
        [](QQmlEngine *, QJSEngine *) -> QObject * {
            appearanceSettings = new AppearanceSettings;
            return appearanceSettings;
        });
    qmlRegisterType<NativeBlurRegion>("Notes.Editor", 1, 0, "NativeBlurRegion");
    qmlRegisterType<WindowTitleBar>("Notes.Editor", 1, 0, "WindowTitleBar");
}

void requestAppearanceSettings()
{
    if (appearanceSettings)
        appearanceSettings->requestOpen();
}

void requestAppearanceAbout()
{
    if (appearanceSettings)
        appearanceSettings->requestOpenAbout();
}

AppearanceSettings::AppearanceSettings(QObject *parent)
    : QObject(parent),
      systemPalette_(QGuiApplication::palette()),
      nativeBlurAvailable_(nativeWindowBlurAvailable())
{
    const auto snapshot = notes_settings::load_appearance_settings();
    windowStyle_ = static_cast<WindowStyle>(snapshot.window_style);
    theme_ = static_cast<Theme>(snapshot.theme);
    lightBackgrounds_.app = snapshot.light_app_shade;
    lightBackgrounds_.panels = snapshot.light_panel_shade;
    darkBackgrounds_.app = snapshot.dark_app_shade;
    darkBackgrounds_.panels = snapshot.dark_panel_shade;
    panelBackgroundOpacity_ = snapshot.panel_background_opacity;
    primaryColor_ = QColor(toQString(snapshot.primary_color));
    if (snapshot.has_blur_background_opacity)
        blurBackgroundOpacity_ = snapshot.blur_background_opacity;
    glassTint_ = snapshot.glass_tint;
    hoverBackgroundOpacity_ = snapshot.hover_background_opacity;
    selectedBackgroundOpacity_ = snapshot.selected_background_opacity;
    clickBackgroundOpacity_ = snapshot.click_background_opacity;
    preferredSidebarWidth_ = snapshot.preferred_sidebar_width;
    sidebarShown_ = snapshot.sidebar_shown;
    canvasHoverLabels_ = snapshot.canvas_hover_labels;
    canvasHoverScale_ = snapshot.canvas_hover_scale;
    canvasObjectGuidelines_ = snapshot.canvas_object_guidelines;
    canvasGridDots_ = snapshot.canvas_grid_dots;
    canvasMarkdownSyntax_ = snapshot.canvas_markdown_syntax;
    canvasCornerRadius_ = snapshot.canvas_corner_radius;

    applyColorScheme();
#if QT_VERSION >= QT_VERSION_CHECK(6, 8, 0)
    connect(QGuiApplication::styleHints(), &QStyleHints::colorSchemeChanged, this, [this] {
        if (theme_ == System)
            applyColorScheme();
    }, Qt::QueuedConnection);
#endif
    connect(qApp, &QGuiApplication::applicationStateChanged, this, [this](Qt::ApplicationState state) {
        if (state == Qt::ApplicationActive)
            updateBackdrops();
    });
}

void AppearanceSettings::persist()
{
    notes_settings::AppearanceSettingsSnapshot snapshot;
    snapshot.window_style = int(windowStyle_);
    snapshot.theme = int(theme_);
    snapshot.light_app_shade = lightBackgrounds_.app;
    snapshot.light_panel_shade = lightBackgrounds_.panels;
    snapshot.dark_app_shade = darkBackgrounds_.app;
    snapshot.dark_panel_shade = darkBackgrounds_.panels;
    snapshot.panel_background_opacity = panelBackgroundOpacity_;
    snapshot.primary_color = toRustString(primaryColor_.name());
    snapshot.has_blur_background_opacity = blurBackgroundOpacity_.has_value();
    snapshot.blur_background_opacity = blurBackgroundOpacity_.value_or(0.0);
    snapshot.glass_tint = glassTint_;
    snapshot.hover_background_opacity = hoverBackgroundOpacity_;
    snapshot.selected_background_opacity = selectedBackgroundOpacity_;
    snapshot.click_background_opacity = clickBackgroundOpacity_;
    snapshot.preferred_sidebar_width = preferredSidebarWidth_;
    snapshot.sidebar_shown = sidebarShown_;
    snapshot.canvas_hover_labels = canvasHoverLabels_;
    snapshot.canvas_hover_scale = canvasHoverScale_;
    snapshot.canvas_object_guidelines = canvasObjectGuidelines_;
    snapshot.canvas_grid_dots = canvasGridDots_;
    snapshot.canvas_markdown_syntax = canvasMarkdownSyntax_;
    snapshot.canvas_corner_radius = canvasCornerRadius_;

    const auto saved = notes_settings::save_appearance_settings(snapshot);
    windowStyle_ = static_cast<WindowStyle>(saved.window_style);
    theme_ = static_cast<Theme>(saved.theme);
    lightBackgrounds_.app = saved.light_app_shade;
    lightBackgrounds_.panels = saved.light_panel_shade;
    darkBackgrounds_.app = saved.dark_app_shade;
    darkBackgrounds_.panels = saved.dark_panel_shade;
    panelBackgroundOpacity_ = saved.panel_background_opacity;
    primaryColor_ = QColor(toQString(saved.primary_color));
    blurBackgroundOpacity_ = saved.has_blur_background_opacity
        ? std::optional<qreal>(saved.blur_background_opacity)
        : std::nullopt;
    glassTint_ = saved.glass_tint;
    hoverBackgroundOpacity_ = saved.hover_background_opacity;
    selectedBackgroundOpacity_ = saved.selected_background_opacity;
    clickBackgroundOpacity_ = saved.click_background_opacity;
    preferredSidebarWidth_ = saved.preferred_sidebar_width;
    sidebarShown_ = saved.sidebar_shown;
    canvasHoverLabels_ = saved.canvas_hover_labels;
    canvasHoverScale_ = saved.canvas_hover_scale;
    canvasObjectGuidelines_ = saved.canvas_object_guidelines;
    canvasGridDots_ = saved.canvas_grid_dots;
    canvasMarkdownSyntax_ = saved.canvas_markdown_syntax;
    canvasCornerRadius_ = saved.canvas_corner_radius;
}

void AppearanceSettings::setPreferredSidebarWidth(int width)
{
    width = qMax(0, width);
    if (preferredSidebarWidth_ == width)
        return;

    preferredSidebarWidth_ = width;
    persist();
    emit preferredSidebarWidthChanged();
}

void AppearanceSettings::setSidebarShown(bool shown)
{
    if (sidebarShown_ == shown)
        return;

    sidebarShown_ = shown;
    persist();
    emit sidebarShownChanged();
}

void AppearanceSettings::setCanvasHoverLabels(bool enabled)
{
    if (canvasHoverLabels_ == enabled)
        return;

    canvasHoverLabels_ = enabled;
    persist();
    emit canvasHoverLabelsChanged();
}

void AppearanceSettings::setCanvasHoverScale(bool enabled)
{
    if (canvasHoverScale_ == enabled)
        return;

    canvasHoverScale_ = enabled;
    persist();
    emit canvasHoverScaleChanged();
}

void AppearanceSettings::setCanvasObjectGuidelines(bool enabled)
{
    if (canvasObjectGuidelines_ == enabled)
        return;

    canvasObjectGuidelines_ = enabled;
    persist();
    emit canvasObjectGuidelinesChanged();
}

void AppearanceSettings::setCanvasGridDots(bool enabled)
{
    if (canvasGridDots_ == enabled)
        return;

    canvasGridDots_ = enabled;
    persist();
    emit canvasGridDotsChanged();
}

void AppearanceSettings::setCanvasCornerRadius(int radius)
{
    radius = qBound(minimumCanvasCornerRadius(), radius, maximumCanvasCornerRadius());
    if (canvasCornerRadius_ == radius)
        return;

    canvasCornerRadius_ = radius;
    persist();
    emit canvasCornerRadiusChanged();
}

int AppearanceSettings::defaultCanvasCornerRadius() const { return constants().default_canvas_corner_radius; }
int AppearanceSettings::minimumCanvasCornerRadius() const { return constants().min_canvas_corner_radius; }
int AppearanceSettings::maximumCanvasCornerRadius() const { return constants().max_canvas_corner_radius; }

void AppearanceSettings::setCanvasMarkdownSyntax(bool enabled)
{
    if (canvasMarkdownSyntax_ == enabled)
        return;

    canvasMarkdownSyntax_ = enabled;
    persist();
    emit canvasMarkdownSyntaxChanged();
}

void AppearanceSettings::setWindowStyle(WindowStyle style)
{
    if (style < Solid || style > LiquidGlass || windowStyle_ == style)
        return;

    windowStyle_ = style;
    persist();
    updateBackdrops();
    emit windowStyleChanged();
    emit panelBackgroundOpacityChanged();
    emit backdropChanged();
}

void AppearanceSettings::setTheme(Theme theme)
{
    if (theme < System || theme > Dark || theme_ == theme)
        return;

    theme_ = theme;
    persist();
    applyColorScheme();
    updateBackdrops();
    emit themeChanged();
}

int AppearanceSettings::minimumBackgroundShade() const { return notes_settings::min_background_shade(darkTheme_); }
int AppearanceSettings::maximumBackgroundShade() const { return notes_settings::max_background_shade(darkTheme_); }

void AppearanceSettings::setAppBackgroundShade(int shade)
{
    auto &current = (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).app;
    if (!notes_settings::is_valid_background_shade(shade, darkTheme_, false) || current == shade)
        return;

    current = shade;
    persist();
    applyPalette();
    emit backgroundShadesChanged();
}

void AppearanceSettings::setPanelBackgroundShade(int shade)
{
    auto &current = (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).panels;
    if (!notes_settings::is_valid_background_shade(shade, darkTheme_, true) || current == shade)
        return;

    current = shade;
    persist();
    applyPalette();
    emit backgroundShadesChanged();
}

qreal AppearanceSettings::defaultPanelBackgroundOpacity() const
{
    return constants().default_panel_background_opacity;
}

void AppearanceSettings::setPanelBackgroundOpacity(qreal opacity)
{
    const qreal prev = panelBackgroundOpacity_;
    if (qIsFinite(opacity))
        panelBackgroundOpacity_ = qBound(0.0, opacity, 1.0);
    if (panelBackgroundOpacity_ == prev)
        return;

    persist();
    emit panelBackgroundOpacityChanged();
}

void AppearanceSettings::setPrimaryColor(const QColor &color)
{
    if (!color.isValid())
        return;
    const QByteArray hex = color.name().toUtf8();
    const QColor nextColor(toQString(notes_settings::closest_primary_color(
        rust::Str(hex.constData(), size_t(hex.size())))));
    if (primaryColor_ == nextColor)
        return;

    primaryColor_ = nextColor;
    persist();
    applyPalette();
    emit primaryColorChanged();
}

bool AppearanceSettings::usesGrayscale() const
{
    const QByteArray hex = primaryColor_.name().toUtf8();
    return notes_settings::uses_grayscale_color(rust::Str(hex.constData(), size_t(hex.size())));
}

QVariantList AppearanceSettings::primaryColorPresets() const
{
    QVariantList presets;
    auto entries = notes_settings::primary_color_presets();
    for (auto &entry : entries) {
        presets.append(QVariantMap{
            {QStringLiteral("name"), tr(entry.name.c_str())},
            {QStringLiteral("color"), QColor(toQString(entry.hex))},
        });
    }
    return presets;
}

qreal AppearanceSettings::defaultBlurBackgroundOpacity() const
{
    // The native Blur material is blur only, so this alone sets how dark the window is.
    return nativeBlurAvailable_ ? 0.6 : 0.86;
}

qreal AppearanceSettings::blurBackgroundOpacity() const
{
    return blurBackgroundOpacity_.value_or(defaultBlurBackgroundOpacity());
}

void AppearanceSettings::setBlurBackgroundOpacity(qreal opacity)
{
    if (!qIsFinite(opacity))
        return;
    opacity = qBound(0.0, opacity, 1.0);
    if (blurBackgroundOpacity_ == opacity)
        return;

    blurBackgroundOpacity_ = opacity;
    persist();
    emit backdropChanged();
}

qreal AppearanceSettings::defaultGlassTint() const
{
    return constants().default_glass_tint;
}

void AppearanceSettings::setGlassTint(qreal tint)
{
    const qreal prev = glassTint_;
    glassTint_ = qIsFinite(tint) ? qBound(0.0, tint, 1.0) : defaultGlassTint();
    if (glassTint_ == prev)
        return;

    persist();
    updateBackdrops();
    emit glassTintChanged();
    emit backdropChanged();
}

qreal AppearanceSettings::defaultHoverBackgroundOpacity() const
{
    return constants().default_hover_background_opacity;
}

void AppearanceSettings::setHoverBackgroundOpacity(qreal opacity)
{
    const qreal prev = hoverBackgroundOpacity_;
    hoverBackgroundOpacity_ = qIsFinite(opacity) ? qBound(0.0, opacity, 1.0) : defaultHoverBackgroundOpacity();
    if (hoverBackgroundOpacity_ == prev)
        return;

    persist();
    emit hoverBackgroundOpacityChanged();
    emit pressedBackgroundOpacityChanged();
}

qreal AppearanceSettings::defaultSelectedBackgroundOpacity() const
{
    return constants().default_selected_background_opacity;
}

void AppearanceSettings::setSelectedBackgroundOpacity(qreal opacity)
{
    const qreal prev = selectedBackgroundOpacity_;
    selectedBackgroundOpacity_ = qIsFinite(opacity) ? qBound(0.0, opacity, 1.0) : defaultSelectedBackgroundOpacity();
    if (selectedBackgroundOpacity_ == prev)
        return;

    persist();
    emit selectedBackgroundOpacityChanged();
}

qreal AppearanceSettings::defaultClickBackgroundOpacity() const
{
    return constants().default_click_background_opacity;
}

void AppearanceSettings::setClickBackgroundOpacity(qreal opacity)
{
    const qreal prev = clickBackgroundOpacity_;
    clickBackgroundOpacity_ = qIsFinite(opacity) ? qBound(0.0, opacity, 1.0) : defaultClickBackgroundOpacity();
    if (clickBackgroundOpacity_ == prev)
        return;

    persist();
    emit clickBackgroundOpacityChanged();
    emit pressedBackgroundOpacityChanged();
}

qreal AppearanceSettings::pressedBackgroundOpacity() const
{
    return hoverBackgroundOpacity_ + (1.0 - hoverBackgroundOpacity_) * clickBackgroundOpacity_;
}

qreal AppearanceSettings::backgroundOpacity() const
{
    if (!translucent())
        return 1.0;
    if (windowStyle_ == Blur)
        return blurBackgroundOpacity();
    if (nativeLiquidGlassAvailable())
        return 0.12;

    // Tint the fallback material with the window palette to preserve contrast.
    return nativeBlurAvailable_ ? 0.10 + 0.24 * glassTint_ : 0.72 + 0.16 * glassTint_;
}

void AppearanceSettings::applyColorScheme()
{
#if QT_VERSION >= QT_VERSION_CHECK(6, 8, 0)
    const auto scheme = theme_ == System ? Qt::ColorScheme::Unknown
        : theme_ == Dark ? Qt::ColorScheme::Dark : Qt::ColorScheme::Light;
    // Clear any fallback palette before asking the platform for its colors.
    QGuiApplication::setPalette(QPalette());
    QGuiApplication::styleHints()->setColorScheme(scheme);
    const bool dark = isDark(QGuiApplication::palette());
#else
    QGuiApplication::setPalette(QPalette());
    const bool dark = isDark(systemPalette_);
#endif
    themePalette_ = theme_ != System && dark != (theme_ == Dark)
        ? contrastPalette(theme_ == Dark) : QPalette();
    const bool activeDark = theme_ == System ? dark : theme_ == Dark;
    const bool changed = darkTheme_ != activeDark;
    darkTheme_ = activeDark;
    applyPalette();
    if (changed) {
        emit darkThemeChanged();
        emit backgroundShadesChanged();
    }
}

void AppearanceSettings::applyPalette()
{
    QPalette palette = themePalette_;
    const auto &backgrounds = darkTheme_ ? darkBackgrounds_ : lightBackgrounds_;
    applyBackground(palette, QPalette::Window, backgrounds.app);
    applyBackground(palette, QPalette::Base, backgrounds.panels);

    QColor accentBackground = palette.color(QPalette::Window);
    if (backgrounds.app != ThemeShade || backgrounds.panels != ThemeShade) {
        const QColor panelColor = palette.color(QPalette::Base);
        if (darkTheme_ ? luminance(panelColor) > luminance(accentBackground)
                       : luminance(panelColor) < luminance(accentBackground))
            accentBackground = panelColor;
    }
    const QColor accent = contrastingAccent(primaryColor_, accentBackground);
    const QColor selectedText = luminance(accent) > 0.179 ? Qt::black : Qt::white;
    palette.setColor(QPalette::Highlight, accent);
    palette.setColor(QPalette::HighlightedText, selectedText);
    palette.setColor(QPalette::Link, accent);
    if (usesGrayscale())
        palette.setColor(QPalette::LinkVisited, accent);
#if QT_VERSION >= QT_VERSION_CHECK(6, 6, 0)
    palette.setColor(QPalette::Accent, accent);
#endif
    QGuiApplication::setPalette(palette);
}

void AppearanceSettings::watchWindow(QQuickWindow *window, bool hideNativeTitle)
{
    if (!window || windows_.contains(window))
        return;

    // A new Qt Quick window can start with the platform palette even when
    // the saved application palette is already set. Sync it before showing.
    QEvent paletteChange(QEvent::ApplicationPaletteChange);
    QCoreApplication::sendEvent(window, &paletteChange);

    windows_.insert(window, hideNativeTitle);
    window->installEventFilter(this);
    connect(window, &QObject::destroyed, this, [this, window] { windows_.remove(window); });
    connect(window, &QWindow::visibilityChanged, this, [this, window = QPointer<QQuickWindow>(window)] {
        if (window)
            updateBackdrop(window);
    }, Qt::QueuedConnection);
    updateBackdrop(window);
}

bool AppearanceSettings::eventFilter(QObject *watched, QEvent *event)
{
    if (event->type() == QEvent::ApplicationPaletteChange) {
        updateBackdrop(static_cast<QWindow *>(watched));
    } else if (event->type() == QEvent::PlatformSurface) {
        auto *window = static_cast<QWindow *>(watched);
        auto *surface = static_cast<QPlatformSurfaceEvent *>(event);
        if (surface->surfaceEventType() == QPlatformSurfaceEvent::SurfaceCreated)
            updateBackdrop(window);
#ifdef Q_OS_MACOS
        else if (window->handle())
            applyNativeWindowBackdrop(window, WindowBackdrop::None, 0.0, false);
#endif
    }
    return QObject::eventFilter(watched, event);
}

void AppearanceSettings::updateBackdrops()
{
    for (auto it = windows_.cbegin(); it != windows_.cend(); ++it)
        updateBackdrop(it.key());
}

void AppearanceSettings::refreshBackdropAvailability()
{
    const bool available = nativeWindowBlurAvailable();
    if (available == nativeBlurAvailable_)
        return;
    nativeBlurAvailable_ = available;
    emit backdropChanged();
}

void AppearanceSettings::updateBackdrop(QWindow *window)
{
    if (!window->handle())
        return;

    refreshBackdropAvailability();
    if (windows_.value(window))
        hideNativeWindowTitle(window);

    WindowBackdrop backdrop = WindowBackdrop::None;
    if (nativeBlurAvailable_ && windowStyle_ == Blur)
        backdrop = WindowBackdrop::Blur;
    else if (nativeBlurAvailable_ && windowStyle_ == LiquidGlass)
        backdrop = nativeLiquidGlassAvailable() ? WindowBackdrop::LiquidGlass : WindowBackdrop::FrostedGlass;
    applyNativeWindowBackdrop(window, backdrop, glassTint_, isDark(QGuiApplication::palette()));
}
