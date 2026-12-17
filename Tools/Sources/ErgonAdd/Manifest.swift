import CryptoKit
import ErgonScan
import ErgonVerify
import Foundation

/// `ergon.json` at the project root. It is the committed selection: generated code is a pure
/// function of this file and the current scan.
public struct ErgonManifest: Codable, Sendable, Equatable {
    public static let fileName = "ergon.json"
    public static let currentVersion = 1

    public var version: Int
    /// Name used for the MCP server and the receipt folder.
    public var app: String
    public var target: TargetInfo
    public var ergon: Dependency
    /// How the app starts. Recorded at the first `ergon add` so later runs do not depend on
    /// finding `@main` again after it was moved.
    public var entry: EntryInfo?
    /// Sorted by name.
    public var actions: [Action]

    public struct TargetInfo: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case swiftpm, xcode }
        public var kind: Kind
        /// SwiftPM target name. nil for Xcode folders.
        public var name: String?
        /// Folder that receives generated files, relative to the project root.
        public var path: String
    }

    public struct Dependency: Codable, Sendable, Equatable {
        /// Local checkout of the ergon package, used while there is no release tag.
        public var path: String?
        public var url: String?
        public var from: String?

        /// SwiftPM package identity used in `.product(name:package:)`.
        public var identity: String {
            let source = path ?? url ?? "ergon"
            var last = (source as NSString).lastPathComponent
            if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
            return last.lowercased()
        }
    }

    public struct EntryInfo: Codable, Sendable, Equatable {
        public enum Style: String, Codable, Sendable {
            /// `@main` moved from `appType` to the generated `ErgonEntry`.
            case attribute
            /// A call inserted as the first statement of `main.swift`.
            case mainSwift
        }
        public var style: Style
        /// The type that had `@main`, for `attribute`.
        public var appType: String?
        /// File that was edited, relative to the project root.
        public var file: String
    }

    public struct Action: Codable, Sendable, Equatable {
        public enum Effect: String, Codable, Sendable { case read, write }
        /// Candidate id from `ergon scan`.
        public var id: String
        /// MCP tool name.
        public var name: String
        public var effect: Effect
        public var description: String
        /// Hash of the candidate's signature and binding when it was added. A change means the
        /// function changed and the developer must confirm it again with `ergon add`.
        public var snapshot: String
        /// A known input and its expected result, used by `ergon verify`.
        public var verify: VerifyExample?
    }

    public struct VerifyExample: Codable, Sendable, Equatable {
        public var arguments: JSON
        public var expected: JSON
        public init(arguments: JSON, expected: JSON) {
            self.arguments = arguments
            self.expected = expected
        }
    }

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self) + "\n"
    }

    public static func decode(_ text: String) throws -> ErgonManifest {
        let manifest = try JSONDecoder().decode(ErgonManifest.self, from: Data(text.utf8))
        guard manifest.version == currentVersion else {
            throw AddError("ergon.json has version \(manifest.version); this ergon reads version \(currentVersion).")
        }
        return manifest
    }
}

public struct AddError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Hash of what a binding depends on: kind, name, signature, and assessment. Line numbers, doc
/// comments, and hints are left out so moving or documenting a function does not invalidate it.
public func candidateSnapshot(_ candidate: Candidate) -> String {
    struct Snapshot: Encodable {
        var kind: Candidate.Kind
        var qualifiedName: String
        var signature: Signature
        var appIntent: AppIntentInfo?
        var binding: Binding
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = (try? encoder.encode(Snapshot(kind: candidate.kind, qualifiedName: candidate.qualifiedName,
                                             signature: candidate.signature, appIntent: candidate.appIntent,
                                             binding: candidate.binding))) ?? Data()
    return "sha256:" + sha256(String(decoding: data, as: UTF8.self))
}
