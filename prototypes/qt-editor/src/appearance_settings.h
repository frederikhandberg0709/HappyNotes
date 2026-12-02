#ifndef NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H
#define NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H

#include <QObject>
#include <QPalette>
#include <QSet>
#include <QSettings>
#include <QString>

class QQuickWindow;
class QWindow;

void registerAppearanceSettingsQmlType();
void requestAppearanceSettings();

class AppearanceSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(Mode mode READ mode WRITE setMode NOTIFY modeChanged)
    Q_PROPERTY(bool translucent READ translucent NOTIFY modeChanged)
    Q_PROPERTY(qreal backgroundOpacity READ backgroundOpacity NOTIFY modeChanged)
    Q_PROPERTY(int windowOpacity READ windowOpacity WRITE setWindowOpacity NOTIFY windowOpacityChanged)
    Q_PROPERTY(int blurStrength READ blurStrength WRITE setBlurStrength NOTIFY blurStrengthChanged)
    Q_PROPERTY(bool liquidGlass READ liquidGlass WRITE setLiquidGlass NOTIFY liquidGlassChanged)
    Q_PROPERTY(bool nativeBlurAvailable READ nativeBlurAvailable CONSTANT)
    Q_PROPERTY(bool liquidGlassAvailable READ liquidGlassAvailable CONSTANT)

public:
    enum Mode { Light, Dark, Blur, Glass };
    Q_ENUM(Mode)

    explicit AppearanceSettings(QObject *parent = nullptr);

    Mode mode() const { return mode_; }
    void setMode(Mode mode);
    bool translucent() const { return mode_ == Blur || mode_ == Glass; }
    qreal backgroundOpacity() const
    {
        if (mode_ == Glass)
            return 0.80;
        return mode_ == Blur ? 0.86 : 1.0;
    }
    int windowOpacity() const { return windowOpacity_; }
    void setWindowOpacity(int opacity);
    int blurStrength() const { return blurStrength_; }
    void setBlurStrength(int strength);
    bool liquidGlass() const { return liquidGlass_; }
    void setLiquidGlass(bool enabled);
    bool nativeBlurAvailable() const;
    bool liquidGlassAvailable() const;

    Q_INVOKABLE void requestOpen() { emit openRequested(); }
    Q_INVOKABLE void watchWindow(QQuickWindow *window);

signals:
    void modeChanged();
    void windowOpacityChanged();
    void blurStrengthChanged();
    void liquidGlassChanged();
    void openRequested();

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    void applyColorScheme();
    void updateBackdrops();
    void updateBackdrop(QWindow *window);

    QSettings settings_;
    QPalette systemPalette_;
    QSet<QQuickWindow *> windows_;
    Mode mode_;
    int windowOpacity_;
    int blurStrength_;
    bool liquidGlass_;
};

#endif // NOTES_QT_EDITOR_APPEARANCE_SETTINGS_H
