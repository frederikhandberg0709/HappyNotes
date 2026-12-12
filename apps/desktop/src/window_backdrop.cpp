#include "window_backdrop.h"

#if defined(Q_OS_WIN)
#include <QGuiApplication>
#include <QOperatingSystemVersion>
#include <QWindow>
#include <qt_windows.h>
#include <dwmapi.h>

namespace {

// Documented DWM attribute and values, including when built with an older Windows SDK.
constexpr auto systemBackdropType = static_cast<DWORD>(38);
constexpr int noBackdrop = 1;
constexpr int desktopAcrylic = 3;

}

bool nativeWindowBlurAvailable()
{
    return QGuiApplication::platformName() == QLatin1String("windows")
        && QOperatingSystemVersion::current() >=
            QOperatingSystemVersion(QOperatingSystemVersion::Windows, 10, 0, 22621);
}

void applyNativeWindowBackdrop(QWindow *window, WindowBackdrop backdrop, qreal, bool)
{
    if (!nativeWindowBlurAvailable())
        return;

    const auto hwnd = reinterpret_cast<HWND>(window->winId());
    const bool enabled = backdrop != WindowBackdrop::None;
    const int material = enabled ? desktopAcrylic : noBackdrop;
    const MARGINS margins = enabled ? MARGINS{-1, -1, -1, -1} : MARGINS{};
    DwmExtendFrameIntoClientArea(hwnd, &margins);
    DwmSetWindowAttribute(hwnd, systemBackdropType, &material, sizeof(material));
}
#elif defined(NOTES_KDE_BACKDROP)
#include <KF6/KWindowSystem/kwindoweffects.h>

bool nativeWindowBlurAvailable()
{
    return KWindowEffects::isEffectAvailable(KWindowEffects::BlurBehind);
}

void applyNativeWindowBackdrop(QWindow *window, WindowBackdrop backdrop, qreal, bool)
{
    KWindowEffects::enableBlurBehind(window, backdrop != WindowBackdrop::None
                                           && nativeWindowBlurAvailable());
}
#else
bool nativeWindowBlurAvailable() { return false; }
void applyNativeWindowBackdrop(QWindow *, WindowBackdrop, qreal, bool) {}
#endif
