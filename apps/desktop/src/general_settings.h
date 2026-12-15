#ifndef NOTES_QT_EDITOR_GENERAL_SETTINGS_H
#define NOTES_QT_EDITOR_GENERAL_SETTINGS_H

#include <QObject>
#include <QUrl>
#include <QVariantMap>

void registerGeneralSettingsQmlType();

class GeneralSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool autoSave READ autoSave WRITE setAutoSave NOTIFY autoSaveChanged)
    Q_PROPERTY(MediaFolderMode mediaFolderMode READ mediaFolderMode WRITE setMediaFolderMode NOTIFY mediaFolderModeChanged)
    Q_PROPERTY(QString mediaFolderPath READ mediaFolderPath WRITE setMediaFolderPath NOTIFY mediaFolderPathChanged)
    Q_PROPERTY(QString defaultMediaFolderPath READ defaultMediaFolderPath CONSTANT)
    Q_PROPERTY(bool fullWidthToolbar READ fullWidthToolbar WRITE setFullWidthToolbar NOTIFY fullWidthToolbarChanged)
    Q_PROPERTY(bool floatingSidebars READ floatingSidebars WRITE setFloatingSidebars NOTIFY floatingSidebarsChanged)
    // Blurs the content behind floating sidebars.
    Q_PROPERTY(bool sidebarBlur READ sidebarBlur WRITE setSidebarBlur NOTIFY sidebarBlurChanged)
    // Blur radius behind floating sidebars, in pixels.
    Q_PROPERTY(int sidebarBlurRadius READ sidebarBlurRadius WRITE setSidebarBlurRadius NOTIFY sidebarBlurRadiusChanged)
    Q_PROPERTY(int defaultSidebarBlurRadius READ defaultSidebarBlurRadius CONSTANT)
    Q_PROPERTY(int minimumSidebarBlurRadius READ minimumSidebarBlurRadius CONSTANT)
    Q_PROPERTY(int maximumSidebarBlurRadius READ maximumSidebarBlurRadius CONSTANT)
    // How much of the window color covers floating sidebars, from 0 (clear) to 1 (opaque).
    Q_PROPERTY(qreal sidebarOpacity READ sidebarOpacity WRITE setSidebarOpacity NOTIFY sidebarOpacityChanged)
    Q_PROPERTY(qreal defaultSidebarOpacity READ defaultSidebarOpacity CONSTANT)
    // Outline of floating sidebars in the dark theme; hovering raises it a little and
    // the light theme scales it down.
    Q_PROPERTY(qreal sidebarBorderOpacity READ sidebarBorderOpacity WRITE setSidebarBorderOpacity NOTIFY sidebarBorderOpacityChanged)
    Q_PROPERTY(qreal defaultSidebarBorderOpacity READ defaultSidebarBorderOpacity CONSTANT)
    Q_PROPERTY(bool spaceSwitcherInSidebar READ spaceSwitcherInSidebar WRITE setSpaceSwitcherInSidebar NOTIFY spaceSwitcherInSidebarChanged)
    // Shows names below every object on the canvas, like folders do.
    Q_PROPERTY(bool canvasNameLabels READ canvasNameLabels WRITE setCanvasNameLabels NOTIFY canvasNameLabelsChanged)
    // Shows an overview of the whole board in the corner of the canvas.
    Q_PROPERTY(bool canvasMinimap READ canvasMinimap WRITE setCanvasMinimap NOTIFY canvasMinimapChanged)

public:
    enum MediaFolderMode {
        SpaceSubfolder,
        SpaceRoot,
        CurrentFileFolder,
        CurrentFileSubfolder,
    };
    Q_ENUM(MediaFolderMode)

    explicit GeneralSettings(QObject *parent = nullptr);

    bool autoSave() const { return autoSave_; }
    void setAutoSave(bool enabled);

    MediaFolderMode mediaFolderMode() const { return mediaFolderMode_; }
    void setMediaFolderMode(MediaFolderMode mode);

    QString mediaFolderPath() const { return mediaFolderPath_; }
    void setMediaFolderPath(const QString &path);
    QString defaultMediaFolderPath() const;

    Q_INVOKABLE QVariantMap validateMediaFolderPath(const QString &rawPath) const;
    Q_INVOKABLE QVariantMap resolveChosenMediaFolder(const QUrl &workspaceUrl, const QUrl &chosenFolderUrl) const;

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

    qreal sidebarOpacity() const { return sidebarOpacity_; }
    void setSidebarOpacity(qreal opacity);
    qreal defaultSidebarOpacity() const;
    qreal sidebarBorderOpacity() const { return sidebarBorderOpacity_; }
    void setSidebarBorderOpacity(qreal opacity);
    qreal defaultSidebarBorderOpacity() const;

    bool spaceSwitcherInSidebar() const { return spaceSwitcherInSidebar_; }
    void setSpaceSwitcherInSidebar(bool enabled);

    bool canvasNameLabels() const { return canvasNameLabels_; }
    void setCanvasNameLabels(bool enabled);

    bool canvasMinimap() const { return canvasMinimap_; }
    void setCanvasMinimap(bool enabled);

signals:
    void autoSaveChanged();
    void mediaFolderModeChanged();
    void mediaFolderPathChanged();
    void fullWidthToolbarChanged();
    void floatingSidebarsChanged();
    void sidebarBlurChanged();
    void sidebarBlurRadiusChanged();
    void sidebarOpacityChanged();
    void sidebarBorderOpacityChanged();
    void spaceSwitcherInSidebarChanged();
    void canvasNameLabelsChanged();
    void canvasMinimapChanged();

private:
    void persist();

    bool autoSave_;
    MediaFolderMode mediaFolderMode_;
    QString mediaFolderPath_;
    bool fullWidthToolbar_;
    bool floatingSidebars_;
    bool sidebarBlur_;
    int sidebarBlurRadius_;
    qreal sidebarOpacity_;
    qreal sidebarBorderOpacity_;
    bool spaceSwitcherInSidebar_;
    bool canvasNameLabels_;
    bool canvasMinimap_;
};

#endif // NOTES_QT_EDITOR_GENERAL_SETTINGS_H
