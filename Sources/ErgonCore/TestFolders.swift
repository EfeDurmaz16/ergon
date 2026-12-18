import Foundation

/// Where Ergon's per-user folders go inside a test process.
///
/// An app's receipts and settings, and the shared catalog, default to folders under
/// `~/Library/Application Support`. A test must never write there: it is the developer's own
/// data. Inside a test process (XCTest or Swift Testing, the same check `DeviceOwnerCheck` uses)
/// with no override and no environment variable set, those defaults move under
/// `$TMPDIR/ergon-test-<pid>/`. A process a test starts is not a test process, so a test that
/// starts an app or `ergon` still sets `ERGON_CATALOG_DIR`, `ERGON_RECEIPTS_DIR` and
/// `ERGON_CATALOG_REGISTER=0` for it.
public enum TestFolders {
    /// True under XCTest or Swift Testing.
    public static var isTestRun: Bool {
        let info = ProcessInfo.processInfo
        return NSClassFromString("XCTestCase") != nil || info.environment["XCTestConfigurationFilePath"] != nil
            || info.processName.hasSuffix("PackageTests") || info.processName == "xctest"
            || info.processName == "swiftpm-testing-helper"
    }

    /// `$TMPDIR/ergon-test-<pid>`, the stand-in for `~/Library/Application Support` in a test.
    public static var root: URL {
        FileManager.default.temporaryDirectory.appending(
            path: "ergon-test-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
    }
}
