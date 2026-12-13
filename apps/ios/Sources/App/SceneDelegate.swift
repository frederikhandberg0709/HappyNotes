import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var mainSplitController: MainSplitViewController?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let rootController = RootTabBarController(store: .shared)
        self.mainSplitController = rootController.filesController

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = rootController
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        NotesStore.shared.resumeExternalMonitoring()
        NotesStore.shared.refreshRevisions()
        Task { await NotesStore.shared.refreshBookmarksFromDisk() }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        mainSplitController?.saveOpenNoteIfNeeded()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        mainSplitController?.saveOpenNoteIfNeeded()
        NotesStore.shared.pauseExternalMonitoring()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        mainSplitController?.saveOpenNoteIfNeeded()
    }
}
