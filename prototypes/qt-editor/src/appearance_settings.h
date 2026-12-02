#ifndef NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H
#define NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H

#include <QObject>
#include <QColor>
#include <QPalette>
#include <QHash>
#include <QSettings>
#include <QString>

#include <optional>

class QQuickWindow;
class QWindow;

void registerAppearanceSettingsQmlType();
void requestAppearanceSettings();

class AppearanceSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(WindowStyle windowStyle READ windowStyle WRITE setWindowStyle NOTIFY windowStyleChanged)
    Q_PROPERTY(Theme theme READ theme WRITE setTheme NOTIFY themeChanged)
    Q_PROPERTY(bool darkTheme READ darkTheme NOTIFY darkThemeChanged)
    Q_PROPERTY(Background appBackground READ appBackground WRITE setAppBackground NOTIFY backgroundPreferencesChanged)
    Q_PROPERTY(Background editorBackground READ editorBackground WRITE setEditorBackground NOTIFY backgroundPreferencesChanged)
    Q_PROPERTY(QColor primaryColor READ primaryColor WRITE setPrimaryColor NOTIFY primaryColorChanged)
    Q_PROPERTY(qreal blurBackgroundOpacity READ blurBackgroundOpacity WRITE setBlurBackgroundOpacity NOTIFY backdropChanged)
    Q_PROPERTY(qreal glassTint READ glassTint WRITE setGlassTint NOTIFY glassTintChanged)
    Q_PROPERTY(qreal hoverBackgroundOpacity READ hoverBackgroundOpacity WRITE setHoverBackgroundOpacity NOTIFY hoverBackgroundOpacityChanged)
    Q_PROPERTY(qreal clickBackgroundOpacity READ clickBackgroundOpacity WRITE setClickBackgroundOpacity NOTIFY clickBackgroundOpacityChanged)
    Q_PROPERTY(qreal pressedBackgroundOpacity READ pressedBackgroundOpacity NOTIFY pressedBackgroundOpacityChanged)
    Q_PROPERTY(bool translucent READ translucent NOTIFY windowStyleChanged)
    Q_PROPERTY(qreal backgroundOpacity READ backgroundOpacity NOTIFY backdropChanged)

public:
    enum WindowStyle { Solid, Blur, LiquidGlass };
    Q_ENUM(WindowStyle)

    enum Theme { System, Light, Dark };
    Q_ENUM(Theme)

    enum Background { DefaultBackground, SoftBackground, BlackOrWhiteBackground, MatchAppBackground };
    Q_ENUM(Background)

    explicit AppearanceSettings(QObject *parent = nullptr);

    WindowStyle windowStyle() const { return windowStyle_; }
    void setWindowStyle(WindowStyle style);
    Theme theme() const { return theme_; }
    void setTheme(Theme theme);
    bool darkTheme() const { return darkTheme_; }
    Background appBackground() const { return (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).app; }
    void setAppBackground(Background background);
    Background editorBackground() const { return (darkTheme_ ? darkBackgrounds_ : lightBackgrounds_).editor; }
    void setEditorBackground(Background background);
    QColor primaryColor() const { return primaryColor_; }
    void setPrimaryColor(const QColor &color);
    qreal blurBackgroundOpacity() const;
    void setBlurBackgroundOpacity(qreal opacity);
    qreal glassTint() const { return glassTint_; }
    void setGlassTint(qreal tint);
    qreal hoverBackgroundOpacity() const { return hoverBackgroundOpacity_; }
    void setHoverBackgroundOpacity(qreal opacity);
    qreal clickBackgroundOpacity() const { return clickBackgroundOpacity_; }
    void setClickBackgroundOpacity(qreal opacity);
    qreal pressedBackgroundOpacity() const;
    bool translucent() const { return windowStyle_ != Solid; }
    qreal backgroundOpacity() const;

    Q_INVOKABLE void requestOpen() { emit openRequested(); }
    Q_INVOKABLE void watchWindow(QQuickWindow *window, bool hideNativeTitle = false);

signals:
    void windowStyleChanged();
    void themeChanged();
    void darkThemeChanged();
    void backgroundPreferencesChanged();
    void primaryColorChanged();
    void glassTintChanged();
    void hoverBackgroundOpacityChanged();
    void clickBackgroundOpacityChanged();
    void pressedBackgroundOpacityChanged();
    void backdropChanged();
    void openRequested();

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    struct Backgrounds {
        Background app = DefaultBackground;
        Background editor = DefaultBackground;
    };

    void applyColorScheme();
    void updateBackdrops();
    void updateBackdrop(QWindow *window);
    void refreshBackdropAvailability();

    QSettings settings_;
    QPalette systemPalette_;
    QHash<QWindow *, bool> windows_;
    WindowStyle windowStyle_;
    Theme theme_;
    Backgrounds lightBackgrounds_;
    Backgrounds darkBackgrounds_;
    bool darkTheme_ = false;
    QColor primaryColor_;
    std::optional<qreal> blurBackgroundOpacity_;
    qreal glassTint_;
    qreal hoverBackgroundOpacity_;
    qreal clickBackgroundOpacity_;
    bool nativeBlurAvailable_;
};

#endif // NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H
