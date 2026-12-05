#ifndef NOTES_QT_EDITOR_GENERAL_SETTINGS_H
#define NOTES_QT_EDITOR_GENERAL_SETTINGS_H

#include <QObject>
#include <QSettings>

void registerGeneralSettingsQmlType();

class GeneralSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool autoSave READ autoSave WRITE setAutoSave NOTIFY autoSaveChanged)
    Q_PROPERTY(bool fullWidthToolbar READ fullWidthToolbar WRITE setFullWidthToolbar NOTIFY fullWidthToolbarChanged)
    Q_PROPERTY(bool floatingSidebars READ floatingSidebars WRITE setFloatingSidebars NOTIFY floatingSidebarsChanged)

public:
    explicit GeneralSettings(QObject *parent = nullptr);

    bool autoSave() const { return autoSave_; }
    void setAutoSave(bool enabled);

    bool fullWidthToolbar() const { return fullWidthToolbar_; }
    void setFullWidthToolbar(bool enabled);

    bool floatingSidebars() const { return floatingSidebars_; }
    void setFloatingSidebars(bool enabled);

signals:
    void autoSaveChanged();
    void fullWidthToolbarChanged();
    void floatingSidebarsChanged();

private:
    QSettings settings_;
    bool autoSave_;
    bool fullWidthToolbar_;
    bool floatingSidebars_;
};

#endif // NOTES_QT_EDITOR_GENERAL_SETTINGS_H
