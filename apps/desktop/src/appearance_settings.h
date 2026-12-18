#ifndef NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H
#define NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H

#include <QObject>
#include <QColor>
#include <QPalette>
#include <QHash>
#include <QString>
#include <QVariantList>

#include <optional>

class QQuickWindow;
class QWindow;

void registerAppearanceSettingsQmlType();
void requestAppearanceSettings();
void requestAppearanceAbout();

class AppearanceSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(WindowStyle windowStyle READ windowStyle WRITE setWindowStyle NOTIFY windowStyleChanged)
    Q_PROPERTY(Theme theme READ theme WRITE setTheme NOTIFY themeChanged)
    Q_PROPERTY(bool darkTheme READ darkTheme NOTIFY darkThemeChanged)
    Q_PROPERTY(int appBackgroundShade READ appBackgroundShade WRITE setAppBackgroundShade NOTIFY backgroundShadesChanged)
    Q_PROPERTY(int panelBackgroundShade READ panelBackgroundShade WRITE setPanelBackgroundShade NOTIFY backgroundShadesChanged)
    Q_PROPERTY(int minimumBackgroundShade READ minimumBackgroundShade NOTIFY darkThemeChanged)
    Q_PROPERTY(int maximumBackgroundShade READ maximumBackgroundShade NOTIFY darkThemeChanged)
    Q_PROPERTY(qreal panelBackgroundOpacity READ panelBackgroundOpacity WRITE setPanelBackgroundOpacity NOTIFY panelBackgroundOpacityChanged)
    Q_PROPERTY(qreal defaultPanelBackgroundOpacity READ defaultPanelBackgroundOpacity CONSTANT)
    Q_PROPERTY(QColor primaryColor READ primaryColor WRITE setPrimaryColor NOTIFY primaryColorChanged)
    Q_PROPERTY(bool usesGrayscale READ usesGrayscale NOTIFY primaryColorChanged)
    Q_PROPERTY(QVariantList primaryColorPresets READ primaryColorPresets CONSTANT)
    Q_PROPERTY(qreal blurBackgroundOpacity READ blurBackgroundOpacity WRITE setBlurBackgroundOpacity NOTIFY backdropChanged)
    Q_PROPERTY(qreal defaultBlurBackgroundOpacity READ defaultBlurBackgroundOpacity NOTIFY backdropChanged)
    Q_PROPERTY(qreal glassTint READ glassTint WRITE setGlassTint NOTIFY glassTintChanged)
    Q_PROPERTY(qreal defaultGlassTint READ defaultGlassTint CONSTANT)
    Q_PROPERTY(qreal hoverBackgroundOpacity READ hoverBackgroundOpacity WRITE setHoverBackgroundOpacity NOTIFY hoverBackgroundOpacityChanged)
    Q_PROPERTY(qreal defaultHoverBackgroundOpacity READ defaultHoverBackgroundOpacity CONSTANT)
    Q_PROPERTY(qreal selectedBackgroundOpacity READ selectedBackgroundOpacity WRITE setSelectedBackgroundOpacity NOTIFY selectedBackgroundOpacityChanged)
    Q_PROPERTY(qreal defaultSelectedBackgroundOpacity READ defaultSelectedBackgroundOpacity CONSTANT)
    Q_PROPERTY(qreal clickBackgroundOpacity READ clickBackgroundOpacity WRITE setClickBackgroundOpacity NOTIFY clickBackgroundOpacityChanged)
    Q_PROPERTY(qreal defaultClickBackgroundOpacity READ defaultClickBackgroundOpacity CONSTANT)
    Q_PROPERTY(qreal pressedBackgroundOpacity READ pressedBackgroundOpacity NOTIFY pressedBackgroundOpacityChanged)
    Q_PROPERTY(int preferredSidebarWidth READ preferredSidebarWidth WRITE setPreferredSidebarWidth NOTIFY preferredSidebarWidthChanged)
    Q_PROPERTY(bool sidebarShown READ sidebarShown WRITE setSidebarShown NOTIFY sidebarShownChanged)
    Q_PROPERTY(bool canvasHoverLabels READ canvasHoverLabels WRITE setCanvasHoverLabels NOTIFY canvasHoverLabelsChanged)
    Q_PROPERTY(bool canvasHoverScale READ canvasHoverScale WRITE setCanvasHoverScale NOTIFY canvasHoverScaleChanged)
    // Shows Figma-style alignment and spacing guidelines and snaps objects while moving or resizing.
    Q_PROPERTY(bool canvasObjectGuidelines READ canvasObjectGuidelines WRITE setCanvasObjectGuidelines NOTIFY canvasObjectGuidelinesChanged)
    // Draws a dot grid behind the objects on the canvas.
    Q_PROPERTY(bool canvasGridDots READ canvasGridDots WRITE setCanvasGridDots NOTIFY canvasGridDotsChanged)
    // When off, canvas text objects keep Markdown markers hidden even at the caret.
    Q_PROPERTY(bool canvasMarkdownSyntax READ canvasMarkdownSyntax WRITE setCanvasMarkdownSyntax NOTIFY canvasMarkdownSyntaxChanged)
    // Corner radius of canvas objects at 100% zoom, in pixels.
    Q_PROPERTY(int canvasCornerRadius READ canvasCornerRadius WRITE setCanvasCornerRadius NOTIFY canvasCornerRadiusChanged)
    Q_PROPERTY(int defaultCanvasCornerRadius READ defaultCanvasCornerRadius CONSTANT)
    Q_PROPERTY(int minimumCanvasCornerRadius READ minimumCanvasCornerRadius CONSTANT)
    Q_PROPERTY(int maximumCanvasCornerRadius READ maximumCanvasCornerRadius CONSTANT)
    Q_PROPERTY(bool translucent READ translucent NOTIFY windowStyleChanged)
    Q_PROPERTY(qreal backgroundOpacity READ backgroundOpacity NOTIFY backdropChanged)

public:
    enum WindowStyle { Solid, Blur, LiquidGlass };
    Q_ENUM(WindowStyle)

    enum Theme { System, Light, Dark };
    Q_ENUM(Theme)

    enum BackgroundShade { MatchAppShade = -2, ThemeShade = -1 };
    Q_ENUM(BackgroundShade)

    explicit AppearanceSettings(QObject *parent = nullptr);

    WindowStyle windowStyle() const { return windowStyle_; }
    void setWindowStyle(WindowStyle style);
    Theme theme() const { return theme_; }
    void setTheme(Theme theme);
    bool darkTheme() const { return darkTheme_; }
    int appBackgroundShade() const { return (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).app; }
    void setAppBackgroundShade(int shade);
    int panelBackgroundShade() const { return (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).panels; }
    void setPanelBackgroundShade(int shade);
    int minimumBackgroundShade() const;
    int maximumBackgroundShade() const;
    qreal panelBackgroundOpacity() const { return translucent() ? panelBackgroundOpacity_ : 1.0; }
    qreal defaultPanelBackgroundOpacity() const;
    void setPanelBackgroundOpacity(qreal opacity);
    QColor primaryColor() const { return primaryColor_; }
    void setPrimaryColor(const QColor &color);
    bool usesGrayscale() const;
    QVariantList primaryColorPresets() const;
    qreal blurBackgroundOpacity() const;
    qreal defaultBlurBackgroundOpacity() const;
    void setBlurBackgroundOpacity(qreal opacity);
    qreal glassTint() const { return glassTint_; }
    qreal defaultGlassTint() const;
    void setGlassTint(qreal tint);
    qreal hoverBackgroundOpacity() const { return hoverBackgroundOpacity_; }
    qreal defaultHoverBackgroundOpacity() const;
    void setHoverBackgroundOpacity(qreal opacity);
    qreal selectedBackgroundOpacity() const { return selectedBackgroundOpacity_; }
    qreal defaultSelectedBackgroundOpacity() const;
    void setSelectedBackgroundOpacity(qreal opacity);
    qreal clickBackgroundOpacity() const { return clickBackgroundOpacity_; }
    qreal defaultClickBackgroundOpacity() const;
    void setClickBackgroundOpacity(qreal opacity);
    qreal pressedBackgroundOpacity() const;
    // Zero selects the editor window's responsive default.
    int preferredSidebarWidth() const { return preferredSidebarWidth_; }
    void setPreferredSidebarWidth(int width);
    bool sidebarShown() const { return sidebarShown_; }
    void setSidebarShown(bool shown);
    bool canvasHoverLabels() const { return canvasHoverLabels_; }
    void setCanvasHoverLabels(bool enabled);
    bool canvasHoverScale() const { return canvasHoverScale_; }
    void setCanvasHoverScale(bool enabled);
    bool canvasObjectGuidelines() const { return canvasObjectGuidelines_; }
    void setCanvasObjectGuidelines(bool enabled);
    bool canvasGridDots() const { return canvasGridDots_; }
    void setCanvasGridDots(bool enabled);
    bool canvasMarkdownSyntax() const { return canvasMarkdownSyntax_; }
    void setCanvasMarkdownSyntax(bool enabled);
    int canvasCornerRadius() const { return canvasCornerRadius_; }
    void setCanvasCornerRadius(int radius);
    int defaultCanvasCornerRadius() const;
    int minimumCanvasCornerRadius() const;
    int maximumCanvasCornerRadius() const;
    bool translucent() const { return windowStyle_ != Solid; }
    qreal backgroundOpacity() const;

    Q_INVOKABLE void requestOpen() { emit openRequested(); }
    Q_INVOKABLE void requestOpenAbout() { emit openAboutRequested(); }
    Q_INVOKABLE void watchWindow(QQuickWindow *window, bool hideNativeTitle = false);

signals:
    void windowStyleChanged();
    void themeChanged();
    void darkThemeChanged();
    void backgroundShadesChanged();
    void panelBackgroundOpacityChanged();
    void primaryColorChanged();
    void glassTintChanged();
    void hoverBackgroundOpacityChanged();
    void selectedBackgroundOpacityChanged();
    void clickBackgroundOpacityChanged();
    void pressedBackgroundOpacityChanged();
    void preferredSidebarWidthChanged();
    void sidebarShownChanged();
    void canvasHoverLabelsChanged();
    void canvasHoverScaleChanged();
    void canvasObjectGuidelinesChanged();
    void canvasGridDotsChanged();
    void canvasMarkdownSyntaxChanged();
    void canvasCornerRadiusChanged();
    void backdropChanged();
    void openRequested();
    void openAboutRequested();

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    struct Backgrounds {
        int app = ThemeShade;
        int panels = ThemeShade;
    };

    void persist();
    void applyColorScheme();
    void applyPalette();
    void updateBackdrops();
    void updateBackdrop(QWindow *window);
    void refreshBackdropAvailability();

    QPalette systemPalette_;
    QPalette themePalette_;
    QHash<QWindow *, bool> windows_;
    WindowStyle windowStyle_;
    Theme theme_;
    Backgrounds lightBackgrounds_;
    Backgrounds darkBackgrounds_;
    bool darkTheme_ = false;
    qreal panelBackgroundOpacity_;
    QColor primaryColor_;
    std::optional<qreal> blurBackgroundOpacity_;
    qreal glassTint_;
    qreal hoverBackgroundOpacity_;
    qreal selectedBackgroundOpacity_;
    qreal clickBackgroundOpacity_;
    int preferredSidebarWidth_;
    bool sidebarShown_;
    bool canvasHoverLabels_;
    bool canvasHoverScale_;
    bool canvasObjectGuidelines_;
    bool canvasGridDots_;
    bool canvasMarkdownSyntax_;
    int canvasCornerRadius_;
    bool nativeBlurAvailable_;
};

#endif // NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H
