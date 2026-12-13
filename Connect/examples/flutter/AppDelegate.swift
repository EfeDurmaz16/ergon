import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    func didInitializeImplicitFlutterEngine(_ bridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: bridge.pluginRegistry)
        let channel = FlutterMethodChannel(
            name: "dev.ergon/books", binaryMessenger: bridge.applicationRegistrar.messenger())
        channel.setMethodCallHandler { call, reply in
            switch call.method {
            case "providerToken":
                // Simulator fixtures only. Provision credentials securely in a real app.
                reply(ProcessInfo.processInfo.environment["ERGON_PROVIDER_TOKEN"])
            case "searchBooks":
                guard let query = call.arguments as? String else {
                    reply(FlutterError(code: "input", message: nil, details: nil))
                    return
                }
                let books = ["Swift by Example", "A Guide to Urban Trees"]
                reply(books.first { $0.localizedCaseInsensitiveContains(query) } ?? "No matching book.")
            default:
                reply(FlutterMethodNotImplemented)
            }
        }
    }
}
