#pragma once

#include <QAbstractNativeEventFilter>
#include <QObject>
#include <QPointer>
#include <QQuickItem>
#include <QQuickWindow>

class MediaViewerScroll : public QObject, private QAbstractNativeEventFilter
{
    Q_OBJECT
    Q_PROPERTY(QQuickWindow *window READ window WRITE setWindow NOTIFY windowChanged)
    Q_PROPERTY(QQuickItem *area READ area WRITE setArea)
    Q_PROPERTY(bool enabled READ isEnabled WRITE setEnabled NOTIFY enabledChanged)

public:
    MediaViewerScroll();

    QQuickWindow *window() const { return window_; }
    void setWindow(QQuickWindow *window);
    QQuickItem *area() const { return area_; }
    void setArea(QQuickItem *area) { area_ = area; }
    bool isEnabled() const { return enabled_; }
    void setEnabled(bool enabled);

    Q_INVOKABLE void thresholdHaptic() const;

signals:
    void windowChanged();
    void enabledChanged();
    void scrollStarted();
    void scrollMoved(qreal dx, qreal dy);
    void scrollFinished(bool canceled);

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    bool nativeEventFilter(const QByteArray &eventType, void *message, qintptr *result) override;
    bool canStartScroll(const QPointF &position) const;
    bool startScroll(const QPointF &position, const QPointF &delta);
    bool handleScroll(Qt::ScrollPhase phase, const QPointF &delta = {}, bool canceled = false);

    QPointer<QQuickWindow> window_;
    QPointer<QQuickItem> area_;
    bool enabled_ = false;
    bool captured_ = false;
    bool tracking_ = false;
};
