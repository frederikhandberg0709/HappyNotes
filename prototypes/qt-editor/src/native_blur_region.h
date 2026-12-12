#pragma once

#include <QPointer>
#include <QQuickItem>
#include <QQuickWindow>

// Blurs what is behind the window under this item's visible area, so translucent
// window styles blur the desktop behind floating chrome and not only the app's own content.
// While active it also erases whatever the window drew beneath it, so sharp content
// under translucent chrome doesn't show through the blurred copy drawn above it.
class NativeBlurRegion : public QQuickItem
{
    Q_OBJECT
    Q_PROPERTY(bool active READ isActive WRITE setActive NOTIFY activeChanged)
    Q_PROPERTY(qreal cornerRadius READ cornerRadius WRITE setCornerRadius NOTIFY cornerRadiusChanged)
    Q_PROPERTY(qreal blurRadius READ blurRadius WRITE setBlurRadius NOTIFY blurRadiusChanged)
    Q_PROPERTY(bool dark READ isDark WRITE setDark NOTIFY darkChanged)

public:
    explicit NativeBlurRegion(QQuickItem *parent = nullptr);
    ~NativeBlurRegion() override;

    bool isActive() const { return active_; }
    void setActive(bool active);
    qreal cornerRadius() const { return cornerRadius_; }
    void setCornerRadius(qreal radius);
    qreal blurRadius() const { return blurRadius_; }
    void setBlurRadius(qreal radius);
    bool isDark() const { return dark_; }
    void setDark(bool dark);

signals:
    void activeChanged();
    void cornerRadiusChanged();
    void blurRadiusChanged();
    void darkChanged();

protected:
    void itemChange(ItemChange change, const ItemChangeData &value) override;
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
    QSGNode *updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *data) override;

private:
    void attach(QQuickWindow *window);
    void sync();
    void clear();

    QPointer<QQuickWindow> window_;
    QMetaObject::Connection frameConnection_;
    bool active_ = true;
    qreal cornerRadius_ = 0;
    qreal blurRadius_ = 0;
    bool dark_ = false;

    bool applied_ = false;
    QRectF appliedRect_;
    qreal appliedCornerRadius_ = 0;
    qreal appliedBlurRadius_ = 0;
    bool appliedDark_ = false;
};
