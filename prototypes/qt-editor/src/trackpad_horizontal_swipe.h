#pragma once

#include <QAbstractNativeEventFilter>
#include <QElapsedTimer>
#include <QList>
#include <QObject>
#include <QPointer>
#include <QQuickItem>
#include <QQuickWindow>
#include <QVariantList>

class TrackpadHorizontalSwipe : public QObject, private QAbstractNativeEventFilter
{
    Q_OBJECT
    Q_PROPERTY(QQuickWindow *window READ window WRITE setWindow NOTIFY windowChanged)
    Q_PROPERTY(QQuickItem *area READ area WRITE setArea NOTIFY areaChanged)
    Q_PROPERTY(QVariantList excludedAreas READ excludedAreas WRITE setExcludedAreas NOTIFY excludedAreasChanged)
    Q_PROPERTY(bool enabled READ isEnabled WRITE setEnabled NOTIFY enabledChanged)

public:
    TrackpadHorizontalSwipe();
    ~TrackpadHorizontalSwipe() override;

    QQuickWindow *window() const { return window_; }
    void setWindow(QQuickWindow *window);
    QQuickItem *area() const { return area_; }
    void setArea(QQuickItem *area);
    QVariantList excludedAreas() const { return excludedAreas_; }
    void setExcludedAreas(const QVariantList &areas);
    bool isEnabled() const { return enabled_; }
    void setEnabled(bool enabled);

    Q_INVOKABLE void thresholdHaptic() const;

signals:
    void windowChanged();
    void areaChanged();
    void excludedAreasChanged();
    void enabledChanged();
    void swipeStarted();
    void swipeMoved(qreal dx);
    void swipeFinished(bool canceled, qreal velocityX);
    void discreteSwipe(int direction);

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    enum class AxisState {
        Idle,
        Undecided,
        Horizontal,
        Vertical,
    };

    bool nativeEventFilter(const QByteArray &eventType, void *message, qintptr *result) override;
    bool canStartAt(const QPointF &position) const;
    void recordHorizontalVelocity(qreal dx);
    qreal currentReleaseVelocity() const;
    void cancelActiveSwipe();
    bool handleMayBegin(const QPointF &position);
    bool handleScrollBegin(const QPointF &position, const QPointF &delta);
    bool handleScrollUpdate(const QPointF &delta);
    bool handleScrollEnd(bool canceled);
    bool handleMomentum(bool ended);
    bool handleDiscreteSwipe(const QPointF &position, qreal deltaX);

    QPointer<QQuickWindow> window_;
    QPointer<QQuickItem> area_;
    QVariantList excludedAreas_;
    QList<QPointer<QQuickItem>> excludedItems_;
    bool enabled_ = false;
    bool nativeFilterInstalled_ = false;
    AxisState axisState_ = AxisState::Idle;
    bool consumeMomentum_ = false;
    qreal accumX_ = 0.0;
    qreal accumY_ = 0.0;
    qreal velocityX_ = 0.0;
    bool hasVelocity_ = false;
    qint64 lastMoveMs_ = 0;
    QElapsedTimer timer_;
};
