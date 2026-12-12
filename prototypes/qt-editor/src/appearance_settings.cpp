#include "appearance_settings.h"
#include "native_blur_region.h"
#include "window_title_bar.h"
#include "window_backdrop.h"

#include <QGuiApplication>
#include <QPlatformSurfaceEvent>
#include <QPointer>
#include <QQuickWindow>
#include <QStyleHints>
#include <QtQml/qqml.h>

#include <algorithm>
#include <cmath>
#include <iterator>

namespace {

QPointer<AppearanceSettings> appearanceSettings;
constexpr auto selectedBackgroundOpacityKey = "appearance/selectedBackgroundOpacity";
constexpr qreal defaultSelectedBackgroundOpacityValue = 0.12;
constexpr qreal defaultHoverBackgroundOpacityValue = 0.07;
constexpr qreal defaultClickBackgroundOpacityValue = 0.04;
constexpr qreal defaultGlassTintValue = 0.5;
constexpr auto legacyDarkBackgroundKey = "appearance/darkBackground";
constexpr auto darkAppShadeKey = "appearance/darkAppBackgroundShade";
constexpr auto darkPanelShadeKey = "appearance/darkPanelBackgroundShade";
constexpr auto lightAppShadeKey = "appearance/lightAppBackgroundShade";
constexpr auto lightPanelShadeKey = "appearance/lightPanelBackgroundShade";
constexpr auto panelOpacityKey = "appearance/panelBackgroundOpacity";
constexpr qreal defaultPanelOpacity = 0.65;
constexpr auto primaryColorKey = "appearance/primaryColor";
constexpr auto preferredSidebarWidthKey = "appearance/preferredSidebarWidth";
constexpr auto sidebarShownKey = "appearance/sidebarShown";
constexpr auto canvasHoverLabelsKey = "canvas/hoverLabels";
constexpr auto canvasHoverScaleKey = "canvas/hoverScale";
constexpr auto canvasObjectGuidelinesKey = "canvas/objectGuidelines";
constexpr auto canvasMarkdownSyntaxKey = "canvas/markdownSyntax";
// Percentage of an object's shorter side; 50 rounds that side completely.
constexpr auto canvasCornerRadiusKey = "canvas/cornerRadiusPercent";
constexpr int defaultCanvasCornerRadiusValue = 5;
constexpr int minimumCanvasCornerRadiusValue = 0;
constexpr int maximumCanvasCornerRadiusValue = 50;

int savedCanvasCornerRadius(const QSettings &settings)
{
    int radius = defaultCanvasCornerRadiusValue;
    if (settings.contains(canvasCornerRadiusKey)) {
        radius = settings.value(canvasCornerRadiusKey).toInt();
    } else if (settings.contains("canvas/cornerRadius")) {
        // Older versions saved pixels. Keep the look of a default 280 x 170 object.
        radius = qRound(settings.value("canvas/cornerRadius").toInt() * 100 / 170.0);
    }
    return qBound(minimumCanvasCornerRadiusValue, radius, maximumCanvasCornerRadiusValue);
}

constexpr QRgb defaultPrimaryColor = 0xff4275d6;
constexpr QRgb grayscale = 0xff777777;
struct PrimaryColorPreset {
    const char *name;
    QRgb color;
};
constexpr PrimaryColorPreset primaryPresets[] = {
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Blue"), defaultPrimaryColor},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Cyan"), 0xff18a5bf},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Green"), 0xff299760},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Pink"), 0xffd54d92},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Purple"), 0xff5139b5},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Orange"), 0xffe27832},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Red"), 0xffd54a54},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Yellow"), 0xffe6b52e},
    {QT_TRANSLATE_NOOP("AppearanceSettings", "Grayscale"), grayscale},
};

QColor closestPrimaryColor(const QColor &color)
{
    if (!color.isValid())
        return QColor::fromRgb(defaultPrimaryColor);

    if (color.red() == color.green() && color.green() == color.blue())
        return QColor::fromRgb(grayscale);

    const QRgb rgb = color.rgb();
    const auto distance = [rgb](QRgb preset) {
        const int red = qRed(rgb) - qRed(preset);
        const int green = qGreen(rgb) - qGreen(preset);
        const int blue = qBlue(rgb) - qBlue(preset);
        return red * red + green * green + blue * blue;
    };
    const auto closest = std::min_element(std::begin(primaryPresets), std::end(primaryPresets),
        [&distance](const auto &first, const auto &second) {
            return distance(first.color) < distance(second.color);
        });
    return QColor::fromRgb(closest->color);
}

QColor loadPrimaryColor(QSettings &settings)
{
    const QVariant saved = settings.value(primaryColorKey);
    const QColor color = closestPrimaryColor(QColor(saved.toString()));
    if (saved.isValid() && saved.toString() != color.name())
        settings.setValue(primaryColorKey, color.name());
    return color;
}

int minimumShade(bool dark) { return dark ? 0 : 224; }
int maximumShade(bool dark) { return dark ? 64 : 255; }

bool validShade(int shade, bool dark, bool allowMatch = false)
{
    return shade == AppearanceSettings::ThemeShade || (allowMatch && shade == AppearanceSettings::MatchAppShade)
        || (shade >= minimumShade(dark) && shade <= maximumShade(dark));
}

int savedShade(const QSettings &settings, const char *key, bool dark, int fallback, bool allowMatch = false)
{
    bool valid = false;
    const int value = settings.value(key).toInt(&valid);
    return valid && validShade(value, dark, allowMatch) ? value : fallback;
}

int legacyShade(const QSettings &settings, const char *key, bool dark,
    int fallback = AppearanceSettings::ThemeShade, bool allowMatch = false)
{
    bool valid = false;
    const int preset = settings.value(key).toInt(&valid);
    if (!valid)
        return fallback;

    switch (preset) {
    case 0: return AppearanceSettings::ThemeShade;
    case 1: return dark ? 32 : 232;
    case 2: return dark ? 0 : 255;
    case 3: return allowMatch ? AppearanceSettings::MatchAppShade : fallback;
    default: return fallback;
    }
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

enum class LegacyMode { Light, Dark, Blur, Glass };

AppearanceSettings::WindowStyle legacyWindowStyle(const QSettings &settings)
{
    switch (static_cast<LegacyMode>(settings.value("appearance/mode", int(LegacyMode::Glass)).toInt())) {
    case LegacyMode::Light:
    case LegacyMode::Dark:
        return AppearanceSettings::Solid;
    case LegacyMode::Blur:
        return AppearanceSettings::Blur;
    case LegacyMode::Glass:
        return AppearanceSettings::LiquidGlass;
    }
    return AppearanceSettings::LiquidGlass;
}

AppearanceSettings::Theme legacyTheme(const QSettings &settings)
{
    const int legacyMode = settings.value("appearance/mode", -1).toInt();
    if (legacyMode == int(LegacyMode::Light))
        return AppearanceSettings::Light;
    if (legacyMode == int(LegacyMode::Dark))
        return AppearanceSettings::Dark;
    return AppearanceSettings::System;
}

qreal boundedOpacity(qreal value, qreal fallback)
{
    return qIsFinite(value) ? qBound(0.0, value, 1.0) : fallback;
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
      settings_(QStringLiteral("HAPPYDIAMOND"), QStringLiteral("HappyNotes")),
      systemPalette_(QGuiApplication::palette()),
      windowStyle_(static_cast<WindowStyle>(qBound(int(Solid), settings_.value(
          "appearance/windowStyle", int(legacyWindowStyle(settings_))).toInt(), int(LiquidGlass)))),
      theme_(static_cast<Theme>(qBound(int(System), settings_.value(
          "appearance/theme", int(legacyTheme(settings_))).toInt(), int(Dark)))),
      panelBackgroundOpacity_(defaultPanelOpacity),
      primaryColor_(loadPrimaryColor(settings_)),
      glassTint_(boundedOpacity(settings_.value("appearance/glassTint", defaultGlassTintValue).toDouble(), defaultGlassTintValue)),
      hoverBackgroundOpacity_(boundedOpacity(settings_.value("appearance/hoverBackgroundOpacity", defaultHoverBackgroundOpacityValue).toDouble(), defaultHoverBackgroundOpacityValue)),
      selectedBackgroundOpacity_(boundedOpacity(
          settings_.value(selectedBackgroundOpacityKey, defaultSelectedBackgroundOpacityValue).toDouble(),
          defaultSelectedBackgroundOpacityValue)),
      clickBackgroundOpacity_(boundedOpacity(
          settings_.value("appearance/clickBackgroundOpacity", defaultClickBackgroundOpacityValue).toDouble(),
          defaultClickBackgroundOpacityValue)),
      preferredSidebarWidth_(qMax(0, settings_.value(preferredSidebarWidthKey).toInt())),
      sidebarShown_(settings_.value(sidebarShownKey, true).toBool()),
      canvasHoverLabels_(settings_.value(canvasHoverLabelsKey, true).toBool()),
      canvasHoverScale_(settings_.value(canvasHoverScaleKey, true).toBool()),
      canvasObjectGuidelines_(settings_.value(canvasObjectGuidelinesKey, true).toBool()),
      canvasMarkdownSyntax_(settings_.value(canvasMarkdownSyntaxKey, true).toBool()),
      canvasCornerRadius_(savedCanvasCornerRadius(settings_)),
      nativeBlurAvailable_(nativeWindowBlurAvailable())
{
    const int legacyDark = legacyShade(settings_, legacyDarkBackgroundKey, true);
    // The old dark preference applied to both surfaces.
    const int legacyDarkPanels = legacyDark == ThemeShade ? ThemeShade : MatchAppShade;
    lightBackgrounds_.app = savedShade(settings_, lightAppShadeKey, false,
        legacyShade(settings_, "appearance/lightAppBackground", false));
    lightBackgrounds_.panels = savedShade(settings_, lightPanelShadeKey, false,
        legacyShade(settings_, "appearance/lightEditorBackground", false, ThemeShade, true), true);
    darkBackgrounds_.app = savedShade(settings_, darkAppShadeKey, true,
        legacyShade(settings_, "appearance/darkAppBackground", true, legacyDark));
    darkBackgrounds_.panels = savedShade(settings_, darkPanelShadeKey, true,
        legacyShade(settings_, "appearance/darkEditorBackground", true, legacyDarkPanels, true), true);

    bool hasSavedOpacity = false;
    const qreal savedPanelOpacity = settings_.value(panelOpacityKey).toDouble(&hasSavedOpacity);
    if (hasSavedOpacity)
        panelBackgroundOpacity_ = boundedOpacity(savedPanelOpacity, defaultPanelOpacity);

    const qreal savedOpacity = settings_.value("appearance/blurBackgroundOpacity").toDouble(&hasSavedOpacity);
    if (hasSavedOpacity && qIsFinite(savedOpacity))
        blurBackgroundOpacity_ = boundedOpacity(savedOpacity, blurBackgroundOpacity());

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

void AppearanceSettings::setPreferredSidebarWidth(int width)
{
    width = qMax(0, width);
    if (preferredSidebarWidth_ == width)
        return;

    preferredSidebarWidth_ = width;
    if (width > 0)
        settings_.setValue(preferredSidebarWidthKey, width);
    else
        settings_.remove(preferredSidebarWidthKey);
    emit preferredSidebarWidthChanged();
}

void AppearanceSettings::setSidebarShown(bool shown)
{
    if (sidebarShown_ == shown)
        return;

    sidebarShown_ = shown;
    settings_.setValue(sidebarShownKey, shown);
    emit sidebarShownChanged();
}

void AppearanceSettings::setCanvasHoverLabels(bool enabled)
{
    if (canvasHoverLabels_ == enabled)
        return;

    canvasHoverLabels_ = enabled;
    settings_.setValue(canvasHoverLabelsKey, enabled);
    emit canvasHoverLabelsChanged();
}

void AppearanceSettings::setCanvasHoverScale(bool enabled)
{
    if (canvasHoverScale_ == enabled)
        return;

    canvasHoverScale_ = enabled;
    settings_.setValue(canvasHoverScaleKey, enabled);
    emit canvasHoverScaleChanged();
}

void AppearanceSettings::setCanvasObjectGuidelines(bool enabled)
{
    if (canvasObjectGuidelines_ == enabled)
        return;

    canvasObjectGuidelines_ = enabled;
    settings_.setValue(canvasObjectGuidelinesKey, enabled);
    emit canvasObjectGuidelinesChanged();
}

void AppearanceSettings::setCanvasCornerRadius(int radius)
{
    radius = qBound(minimumCanvasCornerRadiusValue, radius, maximumCanvasCornerRadiusValue);
    if (canvasCornerRadius_ == radius)
        return;

    canvasCornerRadius_ = radius;
    settings_.setValue(canvasCornerRadiusKey, radius);
    emit canvasCornerRadiusChanged();
}

int AppearanceSettings::defaultCanvasCornerRadius() const { return defaultCanvasCornerRadiusValue; }
int AppearanceSettings::minimumCanvasCornerRadius() const { return minimumCanvasCornerRadiusValue; }
int AppearanceSettings::maximumCanvasCornerRadius() const { return maximumCanvasCornerRadiusValue; }

void AppearanceSettings::setCanvasMarkdownSyntax(bool enabled)
{
    if (canvasMarkdownSyntax_ == enabled)
        return;

    canvasMarkdownSyntax_ = enabled;
    settings_.setValue(canvasMarkdownSyntaxKey, enabled);
    emit canvasMarkdownSyntaxChanged();
}

void AppearanceSettings::setWindowStyle(WindowStyle style)
{
    if (style < Solid || style > LiquidGlass || windowStyle_ == style)
        return;

    windowStyle_ = style;
    settings_.setValue("appearance/windowStyle", int(style));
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
    settings_.setValue("appearance/theme", int(theme));
    applyColorScheme();
    updateBackdrops();
    emit themeChanged();
}

int AppearanceSettings::minimumBackgroundShade() const { return minimumShade(darkTheme_); }
int AppearanceSettings::maximumBackgroundShade() const { return maximumShade(darkTheme_); }

void AppearanceSettings::setAppBackgroundShade(int shade)
{
    auto &current = (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).app;
    if (!validShade(shade, darkTheme_) || current == shade)
        return;

    current = shade;
    settings_.setValue(darkTheme_ ? darkAppShadeKey : lightAppShadeKey, shade);
    applyPalette();
    emit backgroundShadesChanged();
}

void AppearanceSettings::setPanelBackgroundShade(int shade)
{
    auto &current = (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).panels;
    if (!validShade(shade, darkTheme_, true) || current == shade)
        return;

    current = shade;
    settings_.setValue(darkTheme_ ? darkPanelShadeKey : lightPanelShadeKey, shade);
    applyPalette();
    emit backgroundShadesChanged();
}

qreal AppearanceSettings::defaultPanelBackgroundOpacity() const
{
    return defaultPanelOpacity;
}

void AppearanceSettings::setPanelBackgroundOpacity(qreal opacity)
{
    opacity = boundedOpacity(opacity, panelBackgroundOpacity_);
    if (panelBackgroundOpacity_ == opacity)
        return;

    panelBackgroundOpacity_ = opacity;
    settings_.setValue(panelOpacityKey, opacity);
    emit panelBackgroundOpacityChanged();
}

void AppearanceSettings::setPrimaryColor(const QColor &color)
{
    if (!color.isValid())
        return;
    const QColor nextColor = closestPrimaryColor(color);
    if (primaryColor_ == nextColor)
        return;

    primaryColor_ = nextColor;
    settings_.setValue(primaryColorKey, primaryColor_.name());
    applyPalette();
    emit primaryColorChanged();
}

bool AppearanceSettings::usesGrayscale() const
{
    return primaryColor_.rgb() == grayscale;
}

QVariantList AppearanceSettings::primaryColorPresets() const
{
    QVariantList presets;
    for (const auto &preset : primaryPresets) {
        presets.append(QVariantMap{
            {QStringLiteral("name"), tr(preset.name)},
            {QStringLiteral("color"), QColor::fromRgb(preset.color)},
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
    opacity = boundedOpacity(opacity, blurBackgroundOpacity());
    if (blurBackgroundOpacity_ == opacity)
        return;

    blurBackgroundOpacity_ = opacity;
    settings_.setValue("appearance/blurBackgroundOpacity", opacity);
    emit backdropChanged();
}

qreal AppearanceSettings::defaultGlassTint() const
{
    return defaultGlassTintValue;
}

void AppearanceSettings::setGlassTint(qreal tint)
{
    tint = boundedOpacity(tint, defaultGlassTintValue);
    if (glassTint_ == tint)
        return;

    glassTint_ = tint;
    settings_.setValue("appearance/glassTint", tint);
    updateBackdrops();
    emit glassTintChanged();
    emit backdropChanged();
}

qreal AppearanceSettings::defaultHoverBackgroundOpacity() const
{
    return defaultHoverBackgroundOpacityValue;
}

void AppearanceSettings::setHoverBackgroundOpacity(qreal opacity)
{
    opacity = boundedOpacity(opacity, defaultHoverBackgroundOpacityValue);
    if (hoverBackgroundOpacity_ == opacity)
        return;

    hoverBackgroundOpacity_ = opacity;
    settings_.setValue("appearance/hoverBackgroundOpacity", opacity);
    emit hoverBackgroundOpacityChanged();
    emit pressedBackgroundOpacityChanged();
}

qreal AppearanceSettings::defaultSelectedBackgroundOpacity() const
{
    return defaultSelectedBackgroundOpacityValue;
}

void AppearanceSettings::setSelectedBackgroundOpacity(qreal opacity)
{
    opacity = boundedOpacity(opacity, defaultSelectedBackgroundOpacityValue);
    if (selectedBackgroundOpacity_ == opacity)
        return;

    selectedBackgroundOpacity_ = opacity;
    settings_.setValue(selectedBackgroundOpacityKey, opacity);
    emit selectedBackgroundOpacityChanged();
}

qreal AppearanceSettings::defaultClickBackgroundOpacity() const
{
    return defaultClickBackgroundOpacityValue;
}

void AppearanceSettings::setClickBackgroundOpacity(qreal opacity)
{
    opacity = boundedOpacity(opacity, defaultClickBackgroundOpacityValue);
    if (clickBackgroundOpacity_ == opacity)
        return;

    clickBackgroundOpacity_ = opacity;
    settings_.setValue("appearance/clickBackgroundOpacity", opacity);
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
