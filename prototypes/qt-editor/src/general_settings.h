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
    // Blurs the content behind floating sidebars.
    Q_PROPERTY(bool sidebarBlur READ sidebarBlur WRITE setSidebarBlur NOTIFY sidebarBlurChanged)
    // Blur radius behind floating sidebars, in pixels.
    Q_PROPERTY(int sidebarBlurRadius READ sidebarBlurRadius WRITE setSidebarBlurRadius NOTIFY sidebarBlurRadiusChanged)
    Q_PROPERTY(int defaultSidebarBlurRadius READ defaultSidebarBlurRadius CONSTANT)
    Q_PROPERTY(int minimumSidebarBlurRadius READ minimumSidebarBlurRadius CONSTANT)
    Q_PROPERTY(int maximumSidebarBlurRadius READ maximumSidebarBlurRadius CONSTANT)
    Q_PROPERTY(bool spaceSwitcherInSidebar READ spaceSwitcherInSidebar WRITE setSpaceSwitcherInSidebar NOTIFY spaceSwitcherInSidebarChanged)
    // Shows names below images and videos on the canvas, like folders do.
    Q_PROPERTY(bool canvasNameLabels READ canvasNameLabels WRITE setCanvasNameLabels NOTIFY canvasNameLabelsChanged)

public:
    explicit GeneralSettings(QObject *parent = nullptr);

    bool autoSave() const { return autoSave_; }
    void setAutoSave(bool enabled);

    bool fullWidthToolbar() const { return fullWidthToolbar_; }
    void setFullWidthToolbar(bool enabled);

    bool floatingSidebars() const { return floatingSidebars_; }
    void setFloatingSidebars(bool enabled);

    bool sidebarBlur() const { return sidebarBlur_; }
    void setSidebarBlur(bool enabled);

    int sidebarBlurRadius() const { return sidebarBlurRadius_; }
    void setSidebarBlurRadius(int radius);
    int defaultSidebarBlurRadius() const;
    int minimumSidebarBlurRadius() const;
    int maximumSidebarBlurRadius() const;

    bool spaceSwitcherInSidebar() const { return spaceSwitcherInSidebar_; }
    void setSpaceSwitcherInSidebar(bool enabled);

    bool canvasNameLabels() const { return canvasNameLabels_; }
    void setCanvasNameLabels(bool enabled);

signals:
    void autoSaveChanged();
    void fullWidthToolbarChanged();
    void floatingSidebarsChanged();
    void sidebarBlurChanged();
    void sidebarBlurRadiusChanged();
    void spaceSwitcherInSidebarChanged();
    void canvasNameLabelsChanged();

private:
    QSettings settings_;
    bool autoSave_;
    bool fullWidthToolbar_;
    bool floatingSidebars_;
    bool sidebarBlur_;
    int sidebarBlurRadius_;
    bool spaceSwitcherInSidebar_;
    bool canvasNameLabels_;
};

#endif // NOTES_QT_EDITOR_GENERAL_SETTINGS_H
