#ifndef NOTES_QT_EDITOR_APP_LIFECYCLE_H
#define NOTES_QT_EDITOR_APP_LIFECYCLE_H

#include <QEvent>
#include <QObject>
#include <QTimer>
#ifndef QT_NO_SESSIONMANAGER
#include <QSessionManager>
#endif

void registerAppLifecycleQmlTypes();
void requestAppReopen();
void requestAppNewWindow();
void requestAppShowAllSpaces();
void requestAppOpenFile();
void requestAppOpenFolder();

class AppLifecycle : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool quitAllowed READ quitAllowed WRITE setQuitAllowed)
    Q_PROPERTY(bool linkModifierHeld READ linkModifierHeld NOTIFY linkModifierHeldChanged)

public:
    explicit AppLifecycle(QObject *parent = nullptr);
    ~AppLifecycle() override;

    bool quitAllowed() const { return quitAllowed_; }
    void setQuitAllowed(bool allowed) { quitAllowed_ = allowed; }
    bool linkModifierHeld() const { return linkModifierHeld_; }

    Q_INVOKABLE void completeQuit();

signals:
    void quitRequested();
    void quitAborted();
    void linkModifierHeldChanged();
    void reopenRequested();
    void newWindowRequested();
    void showAllSpacesRequested();
    void openFileRequested();
    void openFolderRequested();

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
#ifndef QT_NO_SESSIONMANAGER
    void onCommitDataRequest(QSessionManager &manager);
#endif
    void onQuitAbortTimeout();

    bool quitAllowed_ = true;
    bool linkModifierHeld_ = false;
    bool handlingQuit_ = false;
    bool completingQuit_ = false;
    bool explicitQuit_ = false;
    QTimer quitRecoveryTimer_;
};

#endif // NOTES_QT_EDITOR_APP_LIFECYCLE_H
