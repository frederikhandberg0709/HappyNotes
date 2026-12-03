#ifndef NOTES_QT_EDITOR_GENERAL_SETTINGS_H
#define NOTES_QT_EDITOR_GENERAL_SETTINGS_H

#include <QObject>
#include <QSettings>

void registerGeneralSettingsQmlType();

class GeneralSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool autoSave READ autoSave WRITE setAutoSave NOTIFY autoSaveChanged)

public:
    explicit GeneralSettings(QObject *parent = nullptr);

    bool autoSave() const { return autoSave_; }
    void setAutoSave(bool enabled);

signals:
    void autoSaveChanged();

private:
    QSettings settings_;
    bool autoSave_;
};

#endif // NOTES_QT_EDITOR_GENERAL_SETTINGS_H
