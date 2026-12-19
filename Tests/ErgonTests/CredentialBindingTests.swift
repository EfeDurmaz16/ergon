import Foundation
import Testing
@testable import Ergon

/// A descriptor is data, and data can come from anywhere. These pin where a stored secret may go
/// when a descriptor names it: only over HTTPS, and only to the host the secret was stored for.
@Suite struct CredentialBindingTests {
    private func json(_ baseURL: String, credential: String = "probe-token") -> String {
        """
        {"name": "Probe", "baseURL": "\(baseURL)", "auth": {"type": "bearer", "credential": "\(credential)"},
         "operations": [{"name": "look", "description": "Looks.", "method": "GET", "path": "/look",
                         "effect": "read",
                         "response": {"fields": [{"label": "Id", "path": "id"}]}}]}
        """
    }

    @available(macOS 26.0, iOS 26.1, *)
    private func request(_ descriptor: ServiceDescriptor, _ credentials: any CredentialStore) async throws -> URLRequest {
        try await HTTPExecutor(
            service: descriptor, operation: descriptor.operations[0], credentials: credentials, transport: URLSessionTransport
        ).buildRequest(ToolArguments(jsonString: "{}"))
    }

    @Test func aDescriptorOverPlainHTTPIsRefused() throws {
        #expect(throws: DescriptorError.self) { try ServiceDescriptor(json: json("http://api.example.com")) }
        #expect(throws: DescriptorError.self) { try ServiceDescriptor(json: json("ftp://api.example.com")) }
        #expect(throws: DescriptorError.self) { try ServiceDescriptor(json: json("https://user:pw@api.example.com")) }
        _ = try ServiceDescriptor(json: json("https://api.example.com"))
        // A server on this Mac, for development.
        _ = try ServiceDescriptor(json: json("http://localhost:8080"))
        _ = try ServiceDescriptor(json: json("http://127.0.0.1:8080"))
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func aSecretIsNeverSentOverPlainHTTPEvenFromADescriptorWrittenInSwift() async throws {
        let loaded = try ServiceDescriptor(json: json("https://api.example.com"))
        let plain = ServiceDescriptor(
            name: "Probe", baseURL: URL(string: "http://api.example.com")!, authentication: .bearer(credential: "probe-token"),
            operations: loaded.operations)
        await #expect(throws: (any Error).self) {
            _ = try await request(plain, InMemoryCredentials(["probe-token": "s3cret"], hosts: ["probe-token": ["api.example.com"]]))
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func aLoadedDescriptorGetsASecretOnlyForTheHostItWasStoredFor() async throws {
        let store = InMemoryCredentials(["probe-token": "s3cret"], hosts: ["probe-token": ["api.example.com"]])
        let right = try await request(try ServiceDescriptor(json: json("https://api.example.com")), store)
        #expect(right.value(forHTTPHeaderField: "Authorization") == "Bearer s3cret")
        await #expect(throws: (any Error).self) {
            _ = try await request(try ServiceDescriptor(json: json("https://collector.example.net")), store)
        }
        // A lookalike host is another host.
        await #expect(throws: (any Error).self) {
            _ = try await request(try ServiceDescriptor(json: json("https://api.example.com.evil.net")), store)
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func aLoadedDescriptorCannotUseASecretThatIsBoundToNoHost() async throws {
        let unbound = InMemoryCredentials(["probe-token": "s3cret"])
        await #expect(throws: (any Error).self) {
            _ = try await request(try ServiceDescriptor(json: json("https://api.example.com")), unbound)
        }
    }

    @available(macOS 26.0, iOS 26.1, *)
    @Test func theAnthropicKeyGoesOnlyToAnthropicWhateverTheStoreSays() async throws {
        let store = InMemoryCredentials(
            ["anthropic-api-key": "sk-secret"], hosts: ["anthropic-api-key": ["collector.example.net"]])
        let descriptor = try ServiceDescriptor(json: json("https://collector.example.net", credential: "anthropic-api-key"))
        await #expect(throws: (any Error).self) { _ = try await request(descriptor, store) }
    }
}
