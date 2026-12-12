#pragma once

#include <QObject>
#include <QPointer>
#include <QQuickWindow>
#include <QRectF>

// Integrates the content of a window drawn under its title bar
// (Qt::ExpandedClientAreaHint) with the native title bar on macOS: it sizes the
// title bar so the traffic lights center in the top row of the content, reports
// where they are so that row can keep clear of them, and performs the title bar's
// double-click action for draggable areas of that row. Elsewhere it does nothing.
class WindowTitleBar : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QQuickWindow *window READ window WRITE setWindow NOTIFY windowChanged)
    Q_PROPERTY(bool enabled READ isEnabled WRITE setEnabled NOTIFY enabledChanged)
    // Centers the traffic lights in a 52 point row instead of a 40 point one.
    Q_PROPERTY(bool tall READ isTall WRITE setTall NOTIFY tallChanged)
    // The traffic lights' bounds in window coordinates; empty when the window has none.
    Q_PROPERTY(QRectF controlsRect READ controlsRect NOTIFY controlsRectChanged)

public:
    explicit WindowTitleBar(QObject *parent = nullptr);

    QQuickWindow *window() const { return window_; }
    void setWindow(QQuickWindow *window);
    bool isEnabled() const { return enabled_; }
    void setEnabled(bool enabled);
    bool isTall() const { return tall_; }
    void setTall(bool tall);
    QRectF controlsRect() const { return controlsRect_; }

    Q_INVOKABLE void performDoubleClickAction();

signals:
    void windowChanged();
    void enabledChanged();
    void tallChanged();
    void controlsRectChanged();

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    void apply();
    void refreshControlsRect();

    QPointer<QQuickWindow> window_;
    bool enabled_ = true;
    bool tall_ = false;
    QRectF controlsRect_;
};
