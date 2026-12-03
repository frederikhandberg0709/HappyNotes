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

public:
    explicit MarkdownEditorSettings(QObject *parent = nullptr);

    qreal textScale() const { return textScale_; }
    void setTextScale(qreal scale);
    qreal minimumTextScale() const { return 0.75; }
    qreal maximumTextScale() const { return 2.0; }
    qreal defaultTextScale() const { return 1.0; }
    qreal textScaleStep() const { return 0.05; }
    bool defaultSourceMode() const { return defaultSourceMode_; }
    void setDefaultSourceMode(bool sourceMode);

signals:
    void textScaleChanged();
    void defaultSourceModeChanged();

private:
    qreal boundedTextScale(qreal scale) const;

    QSettings settings_;
    qreal textScale_;
    bool defaultSourceMode_;
};

#endif // NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H
