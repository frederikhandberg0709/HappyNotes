#ifndef NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H
#define NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H

#include <QObject>
#include <QSettings>

void registerMarkdownEditorSettingsQmlType();

class MarkdownEditorSettings : public QObject {
    Q_OBJECT
    Q_PROPERTY(qreal textScale READ textScale WRITE setTextScale NOTIFY textScaleChanged)
    Q_PROPERTY(bool defaultSourceMode READ defaultSourceMode WRITE setDefaultSourceMode NOTIFY defaultSourceModeChanged)

public:
    explicit MarkdownEditorSettings(QObject *parent = nullptr);

    qreal textScale() const { return textScale_; }
    void setTextScale(qreal scale);
    bool defaultSourceMode() const { return defaultSourceMode_; }
    void setDefaultSourceMode(bool sourceMode);

signals:
    void textScaleChanged();
    void defaultSourceModeChanged();

private:
    QSettings settings_;
    qreal textScale_;
    bool defaultSourceMode_;
};

#endif // NOTES_QT_EDITOR_MARKDOWN_EDITOR_SETTINGS_H
