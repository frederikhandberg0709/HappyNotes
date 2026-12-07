#include "general_settings.h"

#include <QtQml/qqml.h>

namespace {

constexpr auto autoSaveKey = "saving/autoSave";
constexpr auto fullWidthToolbarKey = "experimental/fullWidthToolbar";
constexpr auto floatingSidebarsKey = "experimental/floatingSidebars";
constexpr auto sidebarBlurKey = "experimental/sidebarBlur";
constexpr auto sidebarBlurRadiusKey = "experimental/sidebarBlurRadius";
// MultiEffect blurs up to 64 px.
constexpr int defaultSidebarBlurRadiusValue = 48;
constexpr int minimumSidebarBlurRadiusValue = 4;
constexpr int maximumSidebarBlurRadiusValue = 64;
constexpr auto spaceSwitcherInSidebarKey = "experimental/spaceSwitcherInSidebar";
constexpr auto canvasNameLabelsKey = "experimental/canvasNameLabels";

} // namespace

void registerGeneralSettingsQmlType()
{
    qmlRegisterSingletonType<GeneralSettings>("Notes.Editor", 1, 0, "GeneralSettings",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new GeneralSettings; });
}

GeneralSettings::GeneralSettings(QObject *parent)
    : QObject(parent),
      settings_(QStringLiteral("HAPPYDIAMOND"), QStringLiteral("HappyNotes")),
      autoSave_(settings_.value(autoSaveKey, true).toBool()),
      fullWidthToolbar_(settings_.value(fullWidthToolbarKey, false).toBool()),
      floatingSidebars_(settings_.value(floatingSidebarsKey, false).toBool()),
      sidebarBlur_(settings_.value(sidebarBlurKey, true).toBool()),
      sidebarBlurRadius_(qBound(minimumSidebarBlurRadiusValue,
          settings_.value(sidebarBlurRadiusKey, defaultSidebarBlurRadiusValue).toInt(),
          maximumSidebarBlurRadiusValue)),
      spaceSwitcherInSidebar_(settings_.value(spaceSwitcherInSidebarKey, false).toBool()),
      canvasNameLabels_(settings_.value(canvasNameLabelsKey, false).toBool())
{
}

void GeneralSettings::setAutoSave(bool enabled)
{
    if (autoSave_ == enabled)
        return;
    autoSave_ = enabled;
    settings_.setValue(autoSaveKey, enabled);
    emit autoSaveChanged();
}

void GeneralSettings::setFullWidthToolbar(bool enabled)
{
    if (fullWidthToolbar_ == enabled)
        return;
    fullWidthToolbar_ = enabled;
    settings_.setValue(fullWidthToolbarKey, enabled);
    emit fullWidthToolbarChanged();
}

void GeneralSettings::setFloatingSidebars(bool enabled)
{
    if (floatingSidebars_ == enabled)
        return;
    floatingSidebars_ = enabled;
    settings_.setValue(floatingSidebarsKey, enabled);
    emit floatingSidebarsChanged();
}

void GeneralSettings::setSidebarBlur(bool enabled)
{
    if (sidebarBlur_ == enabled)
        return;
    sidebarBlur_ = enabled;
    settings_.setValue(sidebarBlurKey, enabled);
    emit sidebarBlurChanged();
}

void GeneralSettings::setSidebarBlurRadius(int radius)
{
    radius = qBound(minimumSidebarBlurRadiusValue, radius, maximumSidebarBlurRadiusValue);
    if (sidebarBlurRadius_ == radius)
        return;
    sidebarBlurRadius_ = radius;
    settings_.setValue(sidebarBlurRadiusKey, radius);
    emit sidebarBlurRadiusChanged();
}

int GeneralSettings::defaultSidebarBlurRadius() const { return defaultSidebarBlurRadiusValue; }
int GeneralSettings::minimumSidebarBlurRadius() const { return minimumSidebarBlurRadiusValue; }
int GeneralSettings::maximumSidebarBlurRadius() const { return maximumSidebarBlurRadiusValue; }

void GeneralSettings::setSpaceSwitcherInSidebar(bool enabled)
{
    if (spaceSwitcherInSidebar_ == enabled)
        return;
    spaceSwitcherInSidebar_ = enabled;
    settings_.setValue(spaceSwitcherInSidebarKey, enabled);
    emit spaceSwitcherInSidebarChanged();
}

void GeneralSettings::setCanvasNameLabels(bool enabled)
{
    if (canvasNameLabels_ == enabled)
        return;
    canvasNameLabels_ = enabled;
    settings_.setValue(canvasNameLabelsKey, enabled);
    emit canvasNameLabelsChanged();
}
