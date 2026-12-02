#include "appearance_settings.h"
#include "window_backdrop.h"

#include <QGuiApplication>
#include <QPlatformSurfaceEvent>
#include <QPointer>
#include <QQuickWindow>
#include <QStyleHints>
#include <QtQml/qqml.h>

namespace {

QPointer<AppearanceSettings> appearanceSettings;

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
}

void requestAppearanceSettings()
{
    if (appearanceSettings)
        appearanceSettings->requestOpen();
}

AppearanceSettings::AppearanceSettings(QObject *parent)
    : QObject(parent),
      settings_(QStringLiteral("HAPPYDIAMOND"), QStringLiteral("HappyNotes")),
      systemPalette_(QGuiApplication::palette()),
      mode_(static_cast<Mode>(qBound(int(Light), settings_.value(
          "appearance/mode", isDark(systemPalette_) ? Dark : Light).toInt(), int(Glass)))),
      windowOpacity_(qBound(85, settings_.value("appearance/opacity", 100).toInt(), 100)),
      blurStrength_(qBound(0, settings_.value("appearance/blur", 65).toInt(), 100)),
      liquidGlass_(settings_.value("appearance/liquidGlass", true).toBool())
{
    applyColorScheme();
}

void AppearanceSettings::setMode(Mode mode)
{
    if (mode < Light || mode > Glass || mode_ == mode)
        return;

    mode_ = mode;
    settings_.setValue("appearance/mode", int(mode));
    applyColorScheme();
    updateBackdrops();
    emit modeChanged();
}

void AppearanceSettings::setWindowOpacity(int opacity)
{
    opacity = qBound(85, opacity, 100);
    if (windowOpacity_ == opacity)
        return;

    windowOpacity_ = opacity;
    settings_.setValue("appearance/opacity", opacity);
    emit windowOpacityChanged();
}

void AppearanceSettings::setBlurStrength(int strength)
{
    strength = qBound(0, strength, 100);
    if (blurStrength_ == strength)
        return;

    blurStrength_ = strength;
    settings_.setValue("appearance/blur", strength);
    updateBackdrops();
    emit blurStrengthChanged();
}

void AppearanceSettings::setLiquidGlass(bool enabled)
{
    if (liquidGlass_ == enabled)
        return;

    liquidGlass_ = enabled;
    settings_.setValue("appearance/liquidGlass", enabled);
    updateBackdrops();
    emit liquidGlassChanged();
}

bool AppearanceSettings::nativeBlurAvailable() const
{
    return nativeWindowBlurAvailable();
}

bool AppearanceSettings::liquidGlassAvailable() const
{
    return nativeLiquidGlassAvailable();
}

void AppearanceSettings::applyColorScheme()
{
#if QT_VERSION >= QT_VERSION_CHECK(6, 8, 0)
    const auto scheme = translucent() ? Qt::ColorScheme::Unknown
        : mode_ == Dark ? Qt::ColorScheme::Dark : Qt::ColorScheme::Light;
    // Clear any fallback palette before asking the platform for its colors.
    QGuiApplication::setPalette(QPalette());
    QGuiApplication::styleHints()->setColorScheme(scheme);
    if (!translucent() && isDark(QGuiApplication::palette()) != (mode_ == Dark))
        QGuiApplication::setPalette(contrastPalette(mode_ == Dark));
#else
    QGuiApplication::setPalette(translucent() || isDark(systemPalette_) == (mode_ == Dark)
        ? QPalette() : contrastPalette(mode_ == Dark));
#endif
}

void AppearanceSettings::watchWindow(QQuickWindow *window)
{
    if (!window || windows_.contains(window))
        return;

    windows_.insert(window);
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
        else if (window->handle())
            applyNativeWindowBackdrop(window, false, 0, false, false);
    }
    return QObject::eventFilter(watched, event);
}

void AppearanceSettings::updateBackdrops()
{
    for (auto *window : windows_)
        updateBackdrop(window);
}

void AppearanceSettings::updateBackdrop(QWindow *window)
{
    if (window->handle())
        applyNativeWindowBackdrop(window, translucent(), blurStrength_,
                                  mode_ == Glass && liquidGlass_,
                                  isDark(QGuiApplication::palette()));
}
