#include "general_settings.h"

#include <QtQml/qqml.h>

namespace {

constexpr auto autoSaveKey = "saving/autoSave";

} // namespace

void registerGeneralSettingsQmlType()
{
    qmlRegisterSingletonType<GeneralSettings>("Notes.Editor", 1, 0, "GeneralSettings",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new GeneralSettings; });
}

GeneralSettings::GeneralSettings(QObject *parent)
    : QObject(parent),
      settings_(QStringLiteral("HAPPYDIAMOND"), QStringLiteral("HappyNotes")),
      autoSave_(settings_.value(autoSaveKey, true).toBool())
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
