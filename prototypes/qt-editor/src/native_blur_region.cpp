#include "native_blur_region.h"
#include "window_backdrop.h"

NativeBlurRegion::NativeBlurRegion(QQuickItem *parent)
    : QQuickItem(parent)
{
}

NativeBlurRegion::~NativeBlurRegion()
{
    attach(nullptr);
}

void NativeBlurRegion::setActive(bool active)
{
    if (active_ == active)
        return;
    active_ = active;
    sync();
    emit activeChanged();
}

void NativeBlurRegion::setCornerRadius(qreal radius)
{
    if (qFuzzyCompare(cornerRadius_, radius))
        return;
    cornerRadius_ = radius;
    sync();
    emit cornerRadiusChanged();
}

void NativeBlurRegion::setBlurRadius(qreal radius)
{
    if (qFuzzyCompare(blurRadius_, radius))
        return;
    blurRadius_ = radius;
    sync();
    emit blurRadiusChanged();
}

void NativeBlurRegion::setDark(bool dark)
{
    if (dark_ == dark)
        return;
    dark_ = dark;
    sync();
    emit darkChanged();
}

void NativeBlurRegion::itemChange(ItemChange change, const ItemChangeData &value)
{
    QQuickItem::itemChange(change, value);
    if (change == ItemSceneChange)
        attach(value.window);
    else if (change == ItemVisibleHasChanged)
        sync();
}

void NativeBlurRegion::attach(QQuickWindow *window)
{
    if (window_ == window)
        return;
    clear();
    QObject::disconnect(frameConnection_);
    window_ = window;
    // Ancestors move and resize without notifying this item, so follow the
    // scene position once per frame, just before the frame is synchronized.
    if (window_)
        frameConnection_ = connect(window_, &QQuickWindow::afterAnimating, this, &NativeBlurRegion::sync);
    sync();
}

void NativeBlurRegion::sync()
{
    if (!window_ || !window_->handle())
        return;

    const QRectF rect = mapRectToScene(QRectF(0, 0, width(), height()))
                            .intersected(QRectF(QPointF(0, 0), QSizeF(window_->size())));
    if (!active_ || !isVisible() || rect.isEmpty()) {
        clear();
        return;
    }
    if (applied_ && appliedRect_ == rect && qFuzzyCompare(appliedCornerRadius_, cornerRadius_)
        && qFuzzyCompare(appliedBlurRadius_, blurRadius_) && appliedDark_ == dark_)
        return;

    setNativeBlurRegion(window_, this, rect, cornerRadius_, blurRadius_, dark_);
    applied_ = true;
    appliedRect_ = rect;
    appliedCornerRadius_ = cornerRadius_;
    appliedBlurRadius_ = blurRadius_;
    appliedDark_ = dark_;
}

void NativeBlurRegion::clear()
{
    if (!applied_)
        return;
    applied_ = false;
    if (window_ && window_->handle())
        removeNativeBlurRegion(window_, this);
}
