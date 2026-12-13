#ifndef NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H
#define NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H

#include <QObject>

void registerMarkdownEditorSettingsQmlType();

class MarkdownEditorSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(qreal textScale READ textScale WRITE setTextScale NOTIFY textScaleChanged)
    Q_PROPERTY(qreal minimumTextScale READ minimumTextScale CONSTANT)
    Q_PROPERTY(qreal maximumTextScale READ maximumTextScale CONSTANT)
    Q_PROPERTY(qreal defaultTextScale READ defaultTextScale CONSTANT)
    Q_PROPERTY(qreal textScaleStep READ textScaleStep CONSTANT)
    Q_PROPERTY(bool defaultSourceMode READ defaultSourceMode WRITE setDefaultSourceMode NOTIFY defaultSourceModeChanged)
    Q_PROPERTY(MediaAlignment mediaAlignment READ mediaAlignment WRITE setMediaAlignment NOTIFY mediaAlignmentChanged)
    // Maximum content width per editor layout; each layout keeps its own value.
    // Full Width treats maximumEditorWidth as "no limit", which is its default.
    Q_PROPERTY(qreal paginatedEditorWidth READ paginatedEditorWidth WRITE setPaginatedEditorWidth NOTIFY paginatedEditorWidthChanged)
    Q_PROPERTY(qreal singlePageEditorWidth READ singlePageEditorWidth WRITE setSinglePageEditorWidth NOTIFY singlePageEditorWidthChanged)
    Q_PROPERTY(qreal fullWidthEditorWidth READ fullWidthEditorWidth WRITE setFullWidthEditorWidth NOTIFY fullWidthEditorWidthChanged)
    Q_PROPERTY(qreal minimumEditorWidth READ minimumEditorWidth CONSTANT)
    Q_PROPERTY(qreal maximumEditorWidth READ maximumEditorWidth CONSTANT)
    Q_PROPERTY(qreal defaultPageEditorWidth READ defaultPageEditorWidth CONSTANT)
    Q_PROPERTY(qreal defaultFullWidthEditorWidth READ defaultFullWidthEditorWidth CONSTANT)
    Q_PROPERTY(qreal editorWidthStep READ editorWidthStep CONSTANT)

public:
    enum MediaAlignment { Left, Center };
    Q_ENUM(MediaAlignment)

    explicit MarkdownEditorSettings(QObject *parent = nullptr);

    qreal textScale() const { return textScale_; }
    void setTextScale(qreal scale);
    qreal minimumTextScale() const;
    qreal maximumTextScale() const;
    qreal defaultTextScale() const;
    qreal textScaleStep() const;
    bool defaultSourceMode() const { return defaultSourceMode_; }
    void setDefaultSourceMode(bool sourceMode);
    MediaAlignment mediaAlignment() const { return mediaAlignment_; }
    void setMediaAlignment(MediaAlignment alignment);
    qreal paginatedEditorWidth() const { return paginatedEditorWidth_; }
    void setPaginatedEditorWidth(qreal width);
    qreal singlePageEditorWidth() const { return singlePageEditorWidth_; }
    void setSinglePageEditorWidth(qreal width);
    qreal fullWidthEditorWidth() const { return fullWidthEditorWidth_; }
    void setFullWidthEditorWidth(qreal width);
    qreal minimumEditorWidth() const;
    qreal maximumEditorWidth() const;
    qreal defaultPageEditorWidth() const;
    qreal defaultFullWidthEditorWidth() const;
    qreal editorWidthStep() const;

signals:
    void textScaleChanged();
    void defaultSourceModeChanged();
    void mediaAlignmentChanged();
    void paginatedEditorWidthChanged();
    void singlePageEditorWidthChanged();
    void fullWidthEditorWidthChanged();

private:
    void persist();

    qreal textScale_;
    bool defaultSourceMode_;
    MediaAlignment mediaAlignment_;
    qreal paginatedEditorWidth_;
    qreal singlePageEditorWidth_;
    qreal fullWidthEditorWidth_;
};

#endif // NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H
