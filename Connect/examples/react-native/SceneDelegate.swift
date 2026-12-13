import React
import ReactAppDependencyProvider
import React_RCTAppDelegate
import UIKit

/// Only the current simulator process receives its own temporary demo credential.
final class SceneDelegate: RCTDefaultReactNativeFactoryDelegate, UIWindowSceneDelegate {
    var window: UIWindow?
    private var factory: RCTReactNativeFactory?

    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
    ) {
        let environment = ProcessInfo.processInfo.environment
        guard let scene = scene as? UIWindowScene,
            let app = Bundle.main.bundleIdentifier?.split(separator: ".").last,
            app == "Books" || app == "Assistant",
            let port = UInt16(environment["ERGON_PORT"] ?? "4783"), port > 0
        else { return }
        let key = app == "Books" ? "ERGON_PROVIDER_TOKEN" : "ERGON_CLIENT_TOKEN"
        dependencyProvider = RCTAppDependencyProvider()
        factory = RCTReactNativeFactory(delegate: self)
        window = UIWindow(windowScene: scene)
        factory?.startReactNative(
            withModuleName: String(app), in: window,
            initialProperties: ["url": "http://127.0.0.1:\(port)", "token": environment[key] ?? ""],
            connectionOptions: connectionOptions)
    }

    override func bundleURL() -> URL? {
        Bundle.main.url(forResource: "main", withExtension: "jsbundle")
    }
}
