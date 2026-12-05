#ifndef NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H
#define NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H

#include <QObject>
#include <QSettings>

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
    qreal minimumTextScale() const { return 0.75; }
    qreal maximumTextScale() const { return 2.0; }
    qreal defaultTextScale() const { return 1.0; }
    qreal textScaleStep() const { return 0.05; }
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
    qreal minimumEditorWidth() const { return 480; }
    qreal maximumEditorWidth() const { return 1600; }
    qreal defaultPageEditorWidth() const { return 850; }
    qreal defaultFullWidthEditorWidth() const { return maximumEditorWidth(); }
    qreal editorWidthStep() const { return 10; }

signals:
    void textScaleChanged();
    void defaultSourceModeChanged();
    void mediaAlignmentChanged();
    void paginatedEditorWidthChanged();
    void singlePageEditorWidthChanged();
    void fullWidthEditorWidthChanged();

private:
    qreal boundedTextScale(qreal scale) const;
    qreal boundedEditorWidth(qreal width) const;
    qreal storedEditorWidth(const char *key, qreal fallback) const;
    bool storeEditorWidth(qreal &field, qreal width, const char *key);

    QSettings settings_;
    qreal textScale_;
    bool defaultSourceMode_;
    MediaAlignment mediaAlignment_;
    qreal paginatedEditorWidth_;
    qreal singlePageEditorWidth_;
    qreal fullWidthEditorWidth_;
};

#endif // NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H
