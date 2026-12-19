import ErgonMCP
import Foundation
import Testing

/// One server, two protocol revisions. 2026-07-28 has no handshake: every request states its
/// version, the client's capabilities and, if it likes, who the client is. 2025-11-25 starts
/// with `initialize`. A client may try the first and fall back to the second on one connection.
@MainActor
struct ProtocolVersionsTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "ergon-protocol-\(UUID())")

    @MainActor private final class Host {
        var callers: [String?] = []
        var runs = 0
    }

    private func server(_ host: Host) throws -> MCPServer {
        let save = DynamicTool.approvalRequired(
            "save", description: "save", inputs: [], preview: { _ in ActionPreview(title: "save", detail: "") }
        ) { _ in
            await MainActor.run { host.runs += 1 }
            return "saved"
        }.repeatable()
        return try MCPServer(
            name: "Ledger", actions: [DynamicTool.read("peek", description: "peek") { "seen" }, save], exposing: ["peek"],
            allowingWrites: ["save"], receiptsURL: directory.appending(path: "receipts.jsonl"),
            confirmWrite: { _ in
                host.callers.append(MCPCaller.name)
                return true
            })
    }

    private func modern(_ extra: String = "", version: String = "2026-07-28") -> String {
        #""_meta":{"io.modelcontextprotocol/protocolVersion":"\#(version)","io.modelcontextprotocol/clientCapabilities":{}\#(extra)}"#
    }

    private func ask(_ server: MCPServer, _ session: MCPServer.Session, _ method: String, _ params: String) async throws -> [String: JSONValue] {
        let raw = try #require(await server.handle(#"{"jsonrpc":"2.0","id":7,"method":"\#(method)","params":{\#(params)}}"#, session: session))
        guard case .object(let reply)? = JSONValue(jsonString: raw) else { throw CocoaError(.coderInvalidValue) }
        return reply
    }

    private func result(_ reply: [String: JSONValue]) -> [String: JSONValue] {
        if case .object(let result)? = reply["result"] { return result }
        return [:]
    }

    private func errorCode(_ reply: [String: JSONValue]) -> Double? {
        if case .object(let error)? = reply["error"], case .number(let code)? = error["code"] { return code }
        return nil
    }

    private func receipts() throws -> String {
        try String(contentsOf: directory.appending(path: "receipts.jsonl"), encoding: .utf8)
    }

    private func cleanup() { try? FileManager.default.removeItem(at: directory) }

    // MARK: 2026-07-28

    @Test func aModernClientNeedsNoHandshakeAndEveryResultIsComplete() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        // The probe a client sends first.
        let discover = result(try await ask(server, session, "server/discover", modern()))
        #expect(discover["supportedVersions"] == .array([.string("2026-07-28"), .string("2025-11-25")]))
        #expect(discover["resultType"] == .string("complete") && discover["capabilities"] == .object(["tools": .object([:])]))
        #expect(discover["ttlMs"] == .number(0) && discover["cacheScope"] == .string("private"))
        guard case .object(let meta)? = discover["_meta"], case .object(let info)? = meta["io.modelcontextprotocol/serverInfo"] else {
            Issue.record("no server info")
            return
        }
        #expect(info["name"] == .string("Ledger"))
        // Then straight to work, with no initialize.
        let list = result(try await ask(server, session, "tools/list", modern()))
        #expect(list["resultType"] == .string("complete") && list["ttlMs"] == .number(0) && list["cacheScope"] == .string("private"))
        let read = result(try await ask(server, session, "tools/call", modern() + #","name":"peek","arguments":{}"#))
        #expect(read["resultType"] == .string("complete") && read["isError"] == nil)
        // Each request stands alone: a new connection can call at once.
        let other = result(try await ask(server, MCPServer.Session(), "tools/call", modern() + #","name":"peek","arguments":{}"#))
        #expect(other["resultType"] == .string("complete"))
    }

    @Test func aModernClientIsNamedFromItsRequestInThePromptAndTheReceipt() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let who = #","io.modelcontextprotocol/clientInfo":{"name":"claude-code","version":"2.1.340"}"#
        let session = MCPServer.Session()
        let saved = result(try await ask(server, session, "tools/call", modern(who) + #","name":"save","arguments":{}"#))
        #expect(saved["isError"] == nil)
        #expect(host.callers == ["claude-code"], "the prompt did not say who asked")
        #expect(try receipts().contains(#""client":"claude-code""#))
        _ = try await ask(server, session, "tools/call", modern(who) + #","name":"peek","arguments":{}"#)
        #expect(try receipts().components(separatedBy: #""client":"claude-code""#).count - 1 >= 3)
        #expect(session.clientName == "claude-code")
        // A request that names nobody is not given the last name by default on another connection.
        _ = try await ask(server, MCPServer.Session(), "tools/call", modern() + #","name":"save","arguments":{}"#)
        #expect(host.callers == ["claude-code", nil])
        // A name that is not text is ignored, not an error.
        let odd = #","io.modelcontextprotocol/clientInfo":{"name":7}"#
        let reply = try await ask(server, MCPServer.Session(), "tools/call", modern(odd) + #","name":"peek","arguments":{}"#)
        #expect(errorCode(reply) == nil)
    }

    @Test func modernRequestsThatBreakTheRulesGetTheCodesTheRevisionNames() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        // A version this server does not speak: the supported ones come back, and the client
        // must not take it for an old server.
        let unknown = try await ask(server, session, "server/discover", modern(version: "2027-01-01"))
        #expect(errorCode(unknown) == -32022)
        guard case .object(let error)? = unknown["error"], case .object(let data)? = error["data"] else {
            Issue.record("no error data")
            return
        }
        #expect(data["supported"] == .array([.string("2026-07-28"), .string("2025-11-25")]) && data["requested"] == .string("2027-01-01"))
        // The old revision named in the new way is not a modern request either.
        #expect(errorCode(try await ask(server, session, "tools/list", modern(version: "2025-11-25"))) == -32022)
        // Capabilities are required on every request.
        let bare = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}"#
        #expect(errorCode(try await ask(server, session, "tools/list", bare)) == -32602)
        // Modern fields without the version: invalid params, not "not initialized".
        let noVersion = #""_meta":{"io.modelcontextprotocol/clientCapabilities":{}}"#
        #expect(errorCode(try await ask(server, session, "tools/list", noVersion)) == -32602)
        #expect(errorCode(try await ask(server, session, "server/discover", noVersion)) == -32602)
        // What the revision removed is not there.
        #expect(errorCode(try await ask(server, session, "ping", modern())) == -32601)
        #expect(errorCode(try await ask(server, session, "logging/setLevel", modern() + #","level":"debug""#)) == -32601)
        #expect(host.runs == 0)
    }

    // MARK: 2025-11-25

    /// The app's server does not push list changes. It must say so in the three places a client
    /// looks: it declares no `listChanged`, it refuses `subscriptions/listen` as a method it does
    /// not have instead of leaving a stream open that never speaks, and its lists expire at once
    /// so the client asks again. docs/mcp.md says why.
    @Test func listChangesArePolledNotPushedAndTheServerSaysSo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = try server(Host()), session = MCPServer.Session()
        let discover = try #require(try await ask(server, session, "server/discover", modern())["result"])
        guard case .object(let result) = discover, case .object(let capabilities)? = result["capabilities"],
            case .object(let tools)? = capabilities["tools"]
        else { throw CocoaError(.coderInvalidValue) }
        #expect(tools["listChanged"] == nil)
        let listen = try await ask(
            server, session, "subscriptions/listen", modern() + #","notifications":{"toolsListChanged":true}"#)
        guard case .object(let error)? = listen["error"] else { throw CocoaError(.coderInvalidValue) }
        #expect(error["code"] == .number(-32601) && listen["result"] == nil)
        guard case .object(let list)? = try await ask(server, session, "tools/list", modern())["result"] else {
            throw CocoaError(.coderInvalidValue)
        }
        #expect(list["ttlMs"] == .number(0) && list["cacheScope"] == .string("private"))
    }

    @Test func aLegacyClientStillShakesHandsAndGetsLegacyResults() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        let session = MCPServer.Session()
        // Before the handshake nothing but ping is served.
        #expect(errorCode(try await ask(server, session, "tools/list", "")) == -32002)
        #expect(errorCode(try await ask(server, session, "ping", "")) == nil)
        let hello = result(try await ask(
            server, session, "initialize",
            #""protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"old-client","version":"1"}"#))
        #expect(hello["protocolVersion"] == .string("2025-11-25") && hello["resultType"] == nil)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, session: session)
        let list = result(try await ask(server, session, "tools/list", ""))
        // No modern fields on a legacy result.
        #expect(list["tools"] != nil && list["resultType"] == nil && list["ttlMs"] == nil && list["cacheScope"] == nil)
        let saved = result(try await ask(server, session, "tools/call", #""name":"save","arguments":{}"#))
        #expect(saved["isError"] == nil && saved["resultType"] == nil)
        #expect(host.callers == ["old-client"])
        // A legacy request may carry its own `_meta` keys under the same prefix. That does not make it modern.
        let tagged = try await ask(server, session, "tools/list", #""_meta":{"io.modelcontextprotocol/related-task":{"taskId":"t1"}}"#)
        #expect(errorCode(tagged) == nil && result(tagged)["resultType"] == nil)
        // A client that asks for an older or newer legacy revision is answered with ours.
        let other = result(try await ask(
            server, MCPServer.Session(), "initialize",
            #""protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"older","version":"1"}"#))
        #expect(other["protocolVersion"] == .string("2025-11-25"))
    }

    // MARK: Both on one connection

    @Test func aClientMayProbeTheNewRevisionAndThenFallBackOrStay() async throws {
        defer { cleanup() }
        let host = Host()
        let server = try server(host)
        // Probe, then stay modern. Never initialized, and that is fine.
        let stays = MCPServer.Session()
        #expect(errorCode(try await ask(server, stays, "server/discover", modern())) == nil)
        #expect(errorCode(try await ask(server, stays, "tools/list", modern())) == nil)
        // Probe, then use the old handshake anyway, as a client that prefers it may.
        let falls = MCPServer.Session()
        #expect(errorCode(try await ask(server, falls, "server/discover", modern())) == nil)
        let hello = try await ask(
            server, falls, "initialize", #""protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"both","version":"1"}"#)
        #expect(errorCode(hello) == nil)
        _ = await server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, session: falls)
        #expect(result(try await ask(server, falls, "tools/list", ""))["resultType"] == nil)
        // And a modern request on that connection is still served in the modern way.
        #expect(result(try await ask(server, falls, "tools/list", modern()))["resultType"] == .string("complete"))
        // A legacy probe of discover, with no version, is an error that leaves the connection usable.
        let old = MCPServer.Session()
        #expect(errorCode(try await ask(server, old, "server/discover", "")) != nil)
        #expect(errorCode(try await ask(
            server, old, "initialize", #""protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"old","version":"1"}"#)) == nil)
    }
}
