#include "native_blur_region.h"
#include "window_backdrop.h"

#include <QSGGeometry>
#include <QSGGeometryNode>
#include <QSGMaterial>
#include <QSGMaterialShader>

#include <cstring>

namespace {

class CutoutShader final : public QSGMaterialShader
{
public:
    CutoutShader()
    {
        setFlag(UpdatesGraphicsPipelineState);
        setShaderFileName(VertexStage, QStringLiteral(":/qt/qml/Notes/Editor/shaders/window_cutout.vert.qsb"));
        setShaderFileName(FragmentStage, QStringLiteral(":/qt/qml/Notes/Editor/shaders/window_cutout.frag.qsb"));
    }

    bool updateUniformData(RenderState &state, QSGMaterial *newMaterial, QSGMaterial *oldMaterial) override;

    bool updateGraphicsPipelineState(RenderState &, GraphicsPipelineState *ps, QSGMaterial *,
                                     QSGMaterial *) override
    {
        // dst = dst * (1 - coverage): clears color and alpha under the shape.
        ps->blendEnable = true;
        ps->separateBlendFactors = true;
        ps->srcColor = GraphicsPipelineState::Zero;
        ps->dstColor = GraphicsPipelineState::OneMinusSrcAlpha;
        ps->srcAlpha = GraphicsPipelineState::Zero;
        ps->dstAlpha = GraphicsPipelineState::OneMinusSrcAlpha;
        ps->opColor = GraphicsPipelineState::BlendOp::Add;
        ps->opAlpha = GraphicsPipelineState::BlendOp::Add;
        return true;
    }
};

class CutoutMaterial final : public QSGMaterial
{
public:
    CutoutMaterial() { setFlag(Blending, true); }

    QSGMaterialType *type() const override
    {
        static QSGMaterialType materialType;
        return &materialType;
    }

    QSGMaterialShader *createShader(QSGRendererInterface::RenderMode) const override
    {
        return new CutoutShader();
    }

    int compare(const QSGMaterial *other) const override
    {
        const auto *rhs = static_cast<const CutoutMaterial *>(other);
        if (cornerRadius != rhs->cornerRadius)
            return cornerRadius < rhs->cornerRadius ? -1 : 1;
        if (size.width() != rhs->size.width())
            return size.width() < rhs->size.width() ? -1 : 1;
        if (size.height() != rhs->size.height())
            return size.height() < rhs->size.height() ? -1 : 1;
        return 0;
    }

    float cornerRadius = 0;
    QSizeF size;
};

bool CutoutShader::updateUniformData(RenderState &state, QSGMaterial *newMaterial, QSGMaterial *oldMaterial)
{
    bool changed = false;
    QByteArray *buf = state.uniformData();
    Q_ASSERT(buf->size() >= 80);
    if (state.isMatrixDirty()) {
        std::memcpy(buf->data(), state.combinedMatrix().constData(), 64);
        changed = true;
    }
    if (state.isOpacityDirty()) {
        const float opacity = state.opacity();
        std::memcpy(buf->data() + 64, &opacity, 4);
        changed = true;
    }
    const auto *material = static_cast<const CutoutMaterial *>(newMaterial);
    const auto *previous = static_cast<const CutoutMaterial *>(oldMaterial);
    if (!previous || previous->cornerRadius != material->cornerRadius || previous->size != material->size) {
        const float values[3] = {material->cornerRadius, float(material->size.width()),
                                 float(material->size.height())};
        std::memcpy(buf->data() + 68, values, sizeof(values));
        changed = true;
    }
    return changed;
}

} // namespace

NativeBlurRegion::NativeBlurRegion(QQuickItem *parent)
    : QQuickItem(parent)
{
    setFlag(ItemHasContents);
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
    update();
    emit activeChanged();
}

void NativeBlurRegion::setCornerRadius(qreal radius)
{
    if (qFuzzyCompare(cornerRadius_, radius))
        return;
    cornerRadius_ = radius;
    sync();
    update();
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

void NativeBlurRegion::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry)
{
    QQuickItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size())
        update();
}

QSGNode *NativeBlurRegion::updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *)
{
    if (!active_ || width() <= 0 || height() <= 0) {
        delete oldNode;
        return nullptr;
    }

    auto *node = static_cast<QSGGeometryNode *>(oldNode);
    if (!node) {
        node = new QSGGeometryNode;
        auto *geometry = new QSGGeometry(QSGGeometry::defaultAttributes_TexturedPoint2D(), 4);
        node->setGeometry(geometry);
        node->setFlag(QSGNode::OwnsGeometry);
        node->setMaterial(new CutoutMaterial);
        node->setFlag(QSGNode::OwnsMaterial);
    }
    const QSizeF size(width(), height());
    auto *material = static_cast<CutoutMaterial *>(node->material());
    if (material->size != size || material->cornerRadius != float(cornerRadius_)) {
        material->size = size;
        material->cornerRadius = float(cornerRadius_);
        node->markDirty(QSGNode::DirtyMaterial);
    }
    QSGGeometry::updateTexturedRectGeometry(node->geometry(), QRectF(QPointF(0, 0), size),
                                            QRectF(0, 0, 1, 1));
    node->markDirty(QSGNode::DirtyGeometry);
    return node;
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
