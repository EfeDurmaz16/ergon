import Foundation

/// Arguments in ergon.json that choose which compiler, linker or toolchain runs, which settings
/// file is read, or where the build writes. A committed ergon.json is shared code: before the
/// first build with such arguments, and again whenever they change, the person building approves
/// them. The approval is kept per user, in the project's build cache, never in the project.
extension Workspace {
    /// Settings whose value is a program the build runs, or a folder it writes into.
    static let xcodeSensitiveSettings = ["SWIFT_EXEC", "CC", "CXX", "LD", "LDPLUSPLUS", "LIBTOOL", "TOOLCHAINS",
                                         "SYMROOT", "OBJROOT", "DSTROOT", "CONFIGURATION_BUILD_DIR", "SHARED_PRECOMPS_DIR",
                                         "OTHER_LDFLAGS", "OTHER_SWIFT_FLAGS", "OTHER_CFLAGS"]
    /// xcodebuild options that read a file, pick a toolchain or move where the build goes.
    static let xcodeSensitiveOptions = ["-xcconfig", "-toolchain", "-derivedDataPath", "-resultBundlePath",
                                        "-clonedSourcePackagesDirPath", "-packageCachePath", "-sdk", "-scmProvider"]

    /// The arguments in ergon.json's xcodebuildArguments that need the person's approval, with the
    /// value that follows an option. Empty when there are none.
    public static func xcodeArgumentsNeedingApproval(_ manifest: ErgonManifest) -> [String] {
        let arguments = manifest.target.xcodebuildArguments ?? []
        var found: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            let name = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
            if argument.contains("="), !argument.hasPrefix("-"),
               xcodeSensitiveSettings.contains(name) || name.hasSuffix("_EXEC") || name.hasSuffix("_PATH") {
                found.append(argument)
            } else if xcodeSensitiveOptions.contains(name) || name.hasPrefix("-IDE") {
                // An option and the value after it, or `-option=value`, which xcodebuild also reads.
                if !argument.contains("="), index + 1 < arguments.count {
                    found.append(argument + " " + arguments[index + 1])
                    index += 1
                } else {
                    found.append(argument)
                }
            }
            index += 1
        }
        return found
    }

    /// Where this user's approval of the project's sensitive arguments is kept.
    var xcodeApprovalFile: String { xcodeBuildFolder + "/approved-arguments" }

    /// The digest that stands for one exact set of sensitive arguments, in order.
    static func xcodeApprovalDigest(_ arguments: [String]) -> String {
        sha256(arguments.joined(separator: "\u{0}"))
    }

    /// The sensitive arguments the person has not approved yet. Empty when there are none, or when
    /// these exact ones were approved before.
    public func xcodeArgumentsToApprove(_ manifest: ErgonManifest) -> [String] {
        let arguments = Self.xcodeArgumentsNeedingApproval(manifest)
        guard !arguments.isEmpty else { return [] }
        let approved = (try? String(contentsOfFile: xcodeApprovalFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return approved == Self.xcodeApprovalDigest(arguments) ? [] : arguments
    }

    /// Records that the person approved these exact sensitive arguments.
    public func approveXcodeArguments(_ manifest: ErgonManifest) throws {
        let arguments = Self.xcodeArgumentsNeedingApproval(manifest)
        try FileManager.default.createDirectory(atPath: xcodeBuildFolder, withIntermediateDirectories: true)
        try (Self.xcodeApprovalDigest(arguments) + "\n").write(toFile: xcodeApprovalFile, atomically: true, encoding: .utf8)
    }
}
