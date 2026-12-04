#ifndef NOTES_QT_EDITOR_CANVAS_TEXT_DOCUMENT_H
#define NOTES_QT_EDITOR_CANVAS_TEXT_DOCUMENT_H

#include <QObject>
#include <QPointer>
#include <QStringList>

class QQuickTextDocument;
class QTextDocument;

void registerCanvasTextDocumentQmlType();

class CanvasTextDocument : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool modified READ modified NOTIFY modifiedChanged)
    Q_PROPERTY(int revision READ revision NOTIFY revisionChanged)

public:
    using QObject::QObject;

    bool modified() const;
    int revision() const;
    Q_INVOKABLE void attach(QQuickTextDocument *document);
    Q_INVOKABLE void load(const QString &runs);
    Q_INVOKABLE QString content() const;
    Q_INVOKABLE QStringList styles(int start, int end) const;
    Q_INVOKABLE void setStyle(int start, int end, const QString &style, bool enabled);

signals:
    void modifiedChanged();
    void revisionChanged();

private:
    QPointer<QTextDocument> m_document;
};

#endif
