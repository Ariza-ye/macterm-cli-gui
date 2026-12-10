import AppKit
import Darwin
import Foundation
@testable import Macterm
import Testing
import WebKit

@MainActor
struct AgentBridgeTests {
    private func makeAppState() -> AppState {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-agent-tests-\(UUID().uuidString).json")
        let projectsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-agent-tests-projects-\(UUID().uuidString)", isDirectory: true)
        return AppState(
            workspaceStore: WorkspaceStore(fileURL: tmp),
            projectFiles: ProjectFileStore(directoryURL: projectsDir)
        )
    }

    private func makeHandler() -> (AgentRegistrationHandler, AgentRegistry, AppState, ProjectStore) {
        let appState = makeAppState()
        let projectStore = ProjectStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-agent-tests-store-\(UUID().uuidString).json"))
        let registry = AgentRegistry()
        let handler = AgentRegistrationHandler(appState: appState, registry: registry)
        return (handler, registry, appState, projectStore)
    }

    private func seedPane(_ appState: AppState, _ projectStore: ProjectStore) throws -> Pane {
        let project = Project(name: "demo", path: "/tmp", sortOrder: 0)
        projectStore.add(project)
        appState.selectProject(project)
        let workspace = try #require(appState.workspaces[project.id])
        return try #require(workspace.tabs.first?.splitRoot.allPanes().first)
    }

    /// Creates a real user-owned 0700 directory and Unix domain socket matching
    /// the bridge path format, returning its path and cleanup closure.
    private func makeBridgeSocket(prefix: String, directoryMode: mode_t = 0o700) throws -> (String, () -> Void) {
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6))
        let directory = "/tmp/macterm-\(prefix)-\(token)"
        try FileManager.default.createDirectory(
            atPath: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: directoryMode)]
        )
        let path = "\(directory)/bridge.sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in bytes.enumerated() {
                raw[index] = byte
            }
            raw[bytes.count] = 0
        }
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(result == 0)

        return (path, {
            close(fd)
            try? FileManager.default.removeItem(atPath: directory)
        })
    }

    // MARK: - Provider parsing

    @Test
    func provider_identifier_maps_known_and_custom_agents() {
        #expect(AgentBridge.Provider(identifier: "pi") == .pi)
        #expect(AgentBridge.Provider(identifier: "PI") == .pi)
        #expect(AgentBridge.Provider(identifier: "agy") == .antigravity)
        #expect(AgentBridge.Provider(identifier: "Antigravity") == .antigravity)
        #expect(AgentBridge.Provider(identifier: "opencode") == .opencode)
        #expect(AgentBridge.Provider(identifier: "OpenCode") == .opencode)
        #expect(AgentBridge.Provider(identifier: "  Claude Code  ") == .custom("Claude Code"))

        #expect(AgentBridge.Provider.pi.displayName == "Pi")
        #expect(AgentBridge.Provider.antigravity.displayName == "Antigravity")
        #expect(AgentBridge.Provider.opencode.displayName == "OpenCode")
        #expect(AgentBridge.Provider.opencode.icon == .opencode)
        #expect(AgentBridge.Provider.custom("claude").icon == .claude)
        #expect(AgentBridge.Provider.custom("UnknownAgent").icon == nil)
    }

    @Test
    func provider_identifier_rejects_empty_control_or_overlong_values() {
        #expect(AgentBridge.Provider(identifier: "") == nil)
        #expect(AgentBridge.Provider(identifier: "   \n") == nil)
        #expect(AgentBridge.Provider(identifier: "bad\u{0007}name") == nil)
        #expect(AgentBridge.Provider(identifier: String(repeating: "a", count: 65)) == nil)
    }

    // MARK: - Socket validation

    @Test
    func accepts_socket_validates_prefix_permissions_and_socket_type() throws {
        let (agentSocket, cleanupAgent) = try makeBridgeSocket(prefix: "agent")
        defer { cleanupAgent() }

        #expect(AgentBridge.acceptsSocket(at: agentSocket, for: .opencode))
        #expect(AgentBridge.acceptsSocket(at: agentSocket, for: .antigravity))
        #expect(AgentBridge.acceptsSocket(at: agentSocket, for: .custom("Codex")))

        let (opencodeSocket, cleanupOpenCode) = try makeBridgeSocket(prefix: "opencode")
        defer { cleanupOpenCode() }
        #expect(AgentBridge.acceptsSocket(at: opencodeSocket, for: .opencode))
        #expect(!AgentBridge.acceptsSocket(at: opencodeSocket, for: .antigravity))

        let (worldReadable, cleanupWorld) = try makeBridgeSocket(prefix: "agent", directoryMode: 0o755)
        defer { cleanupWorld() }
        #expect(!AgentBridge.acceptsSocket(at: worldReadable, for: .opencode))
    }

    // MARK: - AgentRegistrationHandler & AgentRegistrationServer

    @Test
    func agent_register_binds_opencode_and_custom_providers() throws {
        let (handler, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let (socketPath, cleanup) = try makeBridgeSocket(prefix: "agent")
        defer {
            registry.disconnect(pane: pane)
            cleanup()
        }

        let response = handler.handle(AgentRegistrationRequest(
            session: pane.sessionName,
            provider: "opencode",
            conversation: "conv-1",
            socket: socketPath,
            token: UUID()
        ))
        #expect(response.ok)
        #expect(registry.bridge(for: pane)?.provider == .opencode)

        let customResponse = handler.handle(AgentRegistrationRequest(
            session: pane.sessionName,
            provider: "Codex",
            conversation: "conv-2",
            socket: socketPath,
            token: UUID()
        ))
        #expect(customResponse.ok)
        #expect(registry.bridge(for: pane)?.provider == .custom("Codex"))
    }

    @Test
    func agent_register_requires_provider_while_legacy_commands_keep_defaults() throws {
        let (handler, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let (agySocket, cleanupAgy) = try makeBridgeSocket(prefix: "agy")
        defer {
            registry.disconnect(pane: pane)
            cleanupAgy()
        }

        let rejected = handler.handle(AgentRegistrationRequest(
            session: pane.sessionName,
            conversation: "conv-missing",
            socket: agySocket,
            token: UUID()
        ))
        #expect(!rejected.ok)
        #expect(rejected.error?.code == "bad_request")

        let legacyPayload = try JSONSerialization.data(withJSONObject: [
            "v": 1,
            "id": UUID().uuidString,
            "command": "agy.register",
            "args": [
                "session": pane.sessionName,
                "agentBridge": [
                    "conversation": "conv-legacy",
                    "socket": agySocket,
                    "token": UUID().uuidString,
                ],
            ],
        ])
        let legacyDecoded = try #require(AgentRegistrationRequest.decode(legacyPayload))
        let legacyResponse = handler.handle(legacyDecoded)
        #expect(legacyResponse.ok)
        #expect(registry.bridge(for: pane)?.provider == .antigravity)
    }

    @Test
    func agent_registration_server_accepts_socket_registration_round_trip() async throws {
        let (handler, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let (bridgeSocketPath, cleanupBridge) = try makeBridgeSocket(prefix: "agent")
        let serverDir = "/tmp/macterm-reg-test-\(UUID().uuidString.prefix(8))"
        let serverSocketPath = "\(serverDir)/agent.sock"
        let server = AgentRegistrationServer(socketPath: serverSocketPath)
        server.attach { raw in handler.handle(raw) }
        server.start()
        defer {
            registry.disconnect(pane: pane)
            server.stop()
            try? FileManager.default.removeItem(atPath: serverDir)
            cleanupBridge()
        }

        let payload = try JSONSerialization.data(withJSONObject: [
            "v": 1,
            "id": UUID().uuidString,
            "command": "agent.register",
            "args": [
                "session": pane.sessionName,
                "agentBridge": [
                    "provider": "opencode",
                    "conversation": "conv-sock",
                    "socket": bridgeSocketPath,
                    "token": UUID().uuidString,
                ],
            ],
        ])
        let replyData = try await sendUnixLine(payload, to: serverSocketPath)
        let reply = try JSONDecoder().decode(AgentRegistrationResponse.self, from: replyData)
        #expect(reply.ok)
        #expect(registry.bridge(for: pane)?.provider == .opencode)
    }

    @Test
    func agent_settings_defaults_and_persistence_round_trip() {
        let defaults = IsolatedDefaults.make()
        let settings = AgentSettings(defaults: defaults)
        #expect(settings.guiEnabled)

        var observed: [Bool] = []
        settings.onGUIEnabledChanged = { observed.append($0) }
        settings.guiEnabled = false
        settings.guiEnabled = false
        settings.guiEnabled = true
        #expect(observed == [false, true])

        settings.guiEnabled = false
        let reloaded = AgentSettings(defaults: defaults)
        #expect(!reloaded.guiEnabled)
    }

    @Test
    func agent_register_rejects_when_gui_is_disabled() throws {
        let appState = makeAppState()
        let projectStore = ProjectStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-agent-disabled-store-\(UUID().uuidString).json"))
        let pane = try seedPane(appState, projectStore)
        let registry = AgentRegistry()
        let handler = AgentRegistrationHandler(
            appState: appState,
            registry: registry,
            isGUIEnabled: { false }
        )
        let (socketPath, cleanup) = try makeBridgeSocket(prefix: "agent")
        defer {
            registry.disconnectAll()
            cleanup()
        }

        let response = handler.handle(AgentRegistrationRequest(
            session: pane.sessionName,
            provider: "opencode",
            conversation: "conv-disabled",
            socket: socketPath,
            token: UUID()
        ))
        #expect(!response.ok)
        #expect(response.error?.code == "disabled")
        #expect(registry.bridge(for: pane) == nil)
    }

    @Test
    func agent_runtime_toggles_socket_connections_and_intercept_scripts() async throws {
        let appState = makeAppState()
        let projectStore = ProjectStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-agent-runtime-store-\(UUID().uuidString).json"))
        let pane = try seedPane(appState, projectStore)
        let (bridgeSocketPath, cleanupBridge) = try makeBridgeSocket(prefix: "agent")
        let serverDir = "/tmp/macterm-runtime-test-\(UUID().uuidString.prefix(8))"
        let serverSocketPath = "\(serverDir)/agent.sock"
        let interceptDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-runtime-intercept-\(UUID().uuidString)", isDirectory: true)
        let defaults = IsolatedDefaults.make()
        let settings = AgentSettings(defaults: defaults)
        let registry = AgentRegistry()
        let server = AgentRegistrationServer(socketPath: serverSocketPath)
        let interceptStore = AgentInterceptStore(directory: interceptDir, agentSettings: settings)
        let runtime = AgentRuntime(
            server: server,
            registry: registry,
            settings: settings,
            interceptStore: interceptStore
        )
        defer {
            runtime.stop()
            registry.disconnectAll()
            try? FileManager.default.removeItem(atPath: serverDir)
            try? FileManager.default.removeItem(at: interceptDir)
            cleanupBridge()
        }

        runtime.attach(appState: appState)
        runtime.start()
        #expect(FileManager.default.fileExists(atPath: serverSocketPath))

        let payload = try JSONSerialization.data(withJSONObject: [
            "v": 1,
            "id": UUID().uuidString,
            "command": "agent.register",
            "args": [
                "session": pane.sessionName,
                "agentBridge": [
                    "provider": "opencode",
                    "conversation": "conv-runtime",
                    "socket": bridgeSocketPath,
                    "token": UUID().uuidString,
                ],
            ],
        ])
        let firstReply = try await JSONDecoder().decode(
            AgentRegistrationResponse.self,
            from: sendUnixLine(payload, to: serverSocketPath)
        )
        #expect(firstReply.ok)
        #expect(registry.bridge(for: pane)?.provider == .opencode)

        // Turning Agent GUI off stops the socket, disconnects active bridges, and clears shell wrappers.
        settings.guiEnabled = false
        #expect(!FileManager.default.fileExists(atPath: serverSocketPath))
        #expect(registry.bridge(for: pane) == nil)
        let disabledZsh = try String(contentsOf: interceptDir.appendingPathComponent("agent-intercept.zsh"), encoding: .utf8)
        #expect(!disabledZsh.contains("agy() {"))

        // Turning Agent GUI back on restarts the socket, accepts registrations, and restores wrappers.
        settings.guiEnabled = true
        #expect(FileManager.default.fileExists(atPath: serverSocketPath))
        let enabledZsh = try String(contentsOf: interceptDir.appendingPathComponent("agent-intercept.zsh"), encoding: .utf8)
        #expect(enabledZsh.contains("agy() {"))
        let secondReply = try await JSONDecoder().decode(
            AgentRegistrationResponse.self,
            from: sendUnixLine(payload, to: serverSocketPath)
        )
        #expect(secondReply.ok)
        #expect(registry.bridge(for: pane)?.provider == .opencode)
    }

    // MARK: - Model & speed configuration

    @Test
    func config_option_infers_categories_and_resolves_display_name() throws {
        let json = """
        [
          {
            "id": "model",
            "name": "Model",
            "currentValue": "gemini-4-neon",
            "options": [
              { "value": "gemini-4-neon", "name": "Gemini 4 Neon" }
            ]
          },
          {
            "id": "effort",
            "name": "Effort",
            "category": "thought_level",
            "currentValue": "high",
            "options": [
              { "value": "low", "name": "Low" },
              { "value": "high", "name": "High" }
            ]
          },
          {
            "id": "service_tier",
            "name": "Speed",
            "currentValue": "fast",
            "options": [
              { "value": "standard", "name": "Standard" },
              { "value": "fast", "name": "Fast" }
            ]
          },
          {
            "id": "session_mode",
            "name": "Session Mode",
            "currentValue": "build",
            "options": [
              { "value": "build", "name": "Build" },
              { "value": "plan", "name": "Plan" }
            ]
          },
          {
            "id": "custom_flag",
            "name": "Custom",
            "category": "future_unknown_category",
            "currentValue": "a",
            "options": [
              { "value": "a", "name": "A" }
            ]
          }
        ]
        """
        let decoded = try JSONDecoder().decode([AgentBridge.ConfigOption].self, from: Data(json.utf8))
        #expect(decoded.count == 5)
        #expect(decoded[0].effectiveCategory == .model)
        #expect(decoded[0].currentDisplayName == "Gemini 4 Neon")
        #expect(decoded[1].effectiveCategory == .thoughtLevel)
        #expect(decoded[1].currentDisplayName == "High")
        #expect(decoded[2].effectiveCategory == .speed)
        #expect(decoded[2].currentDisplayName == "Fast")
        #expect(decoded[3].effectiveCategory == .mode)
        #expect(decoded[3].currentDisplayName == "Build")
        #expect(decoded[4].effectiveCategory == .other)
    }

    @Test
    func bridge_syncs_and_switches_model_and_speed_over_socket() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let token = UUID()
        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-config",
            token: token,
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        defer { close(peerFD) }

        let helloLine = try await readLine(from: peerFD)
        let hello = try #require(JSONSerialization.jsonObject(with: Data(helloLine.utf8)) as? [String: Any])
        #expect(hello["type"] as? String == "hello")
        #expect((hello["token"] as? String)?.lowercased() == token.uuidString.lowercased())

        let initialConfig: [[String: Any]] = [
            [
                "id": "model",
                "name": "Model",
                "category": "model",
                "currentValue": "gemini-4-neon",
                "options": [
                    ["value": "gemini-4-neon", "name": "Gemini 4 Neon"],
                    ["value": "gemini-3.8-flash", "name": "Gemini 3.8 Flash"],
                ],
            ],
            [
                "id": "thought_level",
                "name": "Thinking Level",
                "category": "thought_level",
                "currentValue": "high",
                "options": [
                    ["value": "low", "name": "Low"],
                    ["value": "medium", "name": "Medium"],
                    ["value": "high", "name": "High"],
                ],
            ],
            [
                "id": "mode",
                "name": "Mode",
                "category": "mode",
                "currentValue": "default",
                "options": [
                    ["value": "default", "name": "Default"],
                    ["value": "plan", "name": "Plan"],
                ],
            ],
        ]
        try writeFrame(["type": "snapshot", "conversation": "conv-config"], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false, "configOptions": initialConfig], to: peerFD)

        try await waitUntil { bridge.isReady && bridge.modelOption?.currentValue == "gemini-4-neon" }
        #expect(bridge.modeOption?.id == "mode")
        #expect(bridge.modeOption?.currentValue == "default")
        #expect(bridge.speedOptions.count == 1)
        #expect(bridge.speedOptions[0].id == "thought_level")
        #expect(bridge.speedOptions[0].currentValue == "high")

        // Cycle mode advances to next option and wraps around.
        bridge.cycleMode(from: surface)
        #expect(bridge.pendingConfigID == "mode")
        let setModeLine = try await readLine(from: peerFD)
        let setMode = try #require(JSONSerialization.jsonObject(with: Data(setModeLine.utf8)) as? [String: Any])
        #expect(setMode["type"] as? String == "setConfig")
        #expect(setMode["configId"] as? String == "mode")
        #expect(setMode["value"] as? String == "plan")
        let modeReqID = try #require(setMode["id"] as? String)

        var modeUpdatedConfig = initialConfig
        modeUpdatedConfig[2]["currentValue"] = "plan"
        try writeFrame([
            "type": "configReply",
            "id": modeReqID,
            "accepted": true,
            "configOptions": modeUpdatedConfig,
        ], to: peerFD)
        try await waitUntil { bridge.pendingConfigID == nil && bridge.modeOption?.currentValue == "plan" }

        bridge.cycleMode(from: surface)
        let wrapModeLine = try await readLine(from: peerFD)
        let wrapMode = try #require(JSONSerialization.jsonObject(with: Data(wrapModeLine.utf8)) as? [String: Any])
        #expect(wrapMode["value"] as? String == "default")
        let wrapModeReqID = try #require(wrapMode["id"] as? String)
        try writeFrame([
            "type": "configReply",
            "id": wrapModeReqID,
            "accepted": true,
            "configOptions": initialConfig,
        ], to: peerFD)
        try await waitUntil { bridge.pendingConfigID == nil && bridge.modeOption?.currentValue == "default" }

        // Switch thinking level (speed)
        bridge.setConfig("thought_level", value: "low", from: surface)
        #expect(bridge.pendingConfigID == "thought_level")

        let setSpeedLine = try await readLine(from: peerFD)
        let setSpeed = try #require(JSONSerialization.jsonObject(with: Data(setSpeedLine.utf8)) as? [String: Any])
        #expect(setSpeed["type"] as? String == "setConfig")
        #expect(setSpeed["configId"] as? String == "thought_level")
        #expect(setSpeed["value"] as? String == "low")
        let speedReqID = try #require(setSpeed["id"] as? String)

        var updatedConfig = initialConfig
        updatedConfig[1]["currentValue"] = "low"
        try writeFrame([
            "type": "configReply",
            "id": speedReqID,
            "accepted": true,
            "configOptions": updatedConfig,
        ], to: peerFD)

        try await waitUntil { bridge.pendingConfigID == nil && bridge.speedOptions.first?.currentValue == "low" }
        #expect(!bridge.configRejected)

        // Rejected switch sets configRejected and preserves previous value
        bridge.setConfig("model", value: "gemini-3.8-flash", from: surface)
        let setModelLine = try await readLine(from: peerFD)
        let setModel = try #require(JSONSerialization.jsonObject(with: Data(setModelLine.utf8)) as? [String: Any])
        let modelReqID = try #require(setModel["id"] as? String)
        try writeFrame([
            "type": "configReply",
            "id": modelReqID,
            "accepted": false,
            "configOptions": updatedConfig,
        ], to: peerFD)

        try await waitUntil { bridge.pendingConfigID == nil && bridge.configRejected }
        #expect(bridge.modelOption?.currentValue == "gemini-4-neon")

        // Server-pushed config update syncs live (e.g. changed in terminal)
        updatedConfig[0]["currentValue"] = "gemini-3.8-flash"
        updatedConfig[1]["currentValue"] = "medium"
        try writeFrame(["type": "config", "configOptions": updatedConfig], to: peerFD)
        try await waitUntil {
            bridge.modelOption?.currentValue == "gemini-3.8-flash"
                && bridge.speedOptions.first?.currentValue == "medium"
        }
    }

    // MARK: - New conversation

    @Test
    func bridge_starts_new_conversation_and_handles_rejection_over_socket() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let token = UUID()
        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-1",
            token: token,
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        defer { close(peerFD) }
        _ = try await readLine(from: peerFD) // hello

        let initialConfig: [[String: Any]] = [
            [
                "id": "model",
                "name": "Model",
                "category": "model",
                "currentValue": "gemini-4-neon",
                "options": [
                    ["value": "gemini-4-neon", "name": "Gemini 4 Neon"],
                    ["value": "gemini-3.8-flash", "name": "Gemini 3.8 Flash"],
                ],
            ],
        ]
        try writeFrame(["type": "snapshot", "conversation": "conv-1"], to: peerFD)
        try writeFrame([
            "type": "row",
            "row": ["id": "u1", "kind": "user", "text": "Hello"],
        ], to: peerFD)
        try writeFrame([
            "type": "row",
            "row": ["id": "a1", "kind": "assistant", "text": "Hi there"],
        ], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false, "configOptions": initialConfig], to: peerFD)

        try await waitUntil { bridge.isReady && bridge.rows.count == 2 }
        #expect(bridge.sessionGeneration == 1)
        #expect(bridge.rowRevisions["a1"] == 1)
        bridge.draft = "Unsent prompt"

        // Accepted new conversation clears rows, updates conversation ID and config, and keeps unsent draft.
        bridge.newConversation(from: surface)
        #expect(bridge.pendingNewConversation != nil)

        let requestLine = try await readLine(from: peerFD)
        let request = try #require(JSONSerialization.jsonObject(with: Data(requestLine.utf8)) as? [String: Any])
        #expect(request["type"] as? String == "newConversation")
        let requestID = try #require(request["id"] as? String)

        var nextConfig = initialConfig
        nextConfig[0]["currentValue"] = "gemini-3.8-flash"
        try writeFrame([
            "type": "newConversationReply",
            "id": requestID,
            "accepted": true,
            "conversation": "conv-2",
            "configOptions": nextConfig,
            "busy": false,
            "waiting": false,
        ], to: peerFD)

        try await waitUntil { bridge.pendingNewConversation == nil && bridge.conversation == "conv-2" }
        #expect(!bridge.newConversationRejected)
        #expect(bridge.rows.isEmpty)
        #expect(bridge.draft == "Unsent prompt")
        #expect(bridge.modelOption?.currentValue == "gemini-3.8-flash")

        // New message arrives in conv-2, then a rejected newConversation preserves it.
        try writeFrame([
            "type": "row",
            "row": ["id": "u2", "kind": "user", "text": "Second chat"],
        ], to: peerFD)
        try await waitUntil { bridge.rows.count == 1 }

        bridge.newConversation(from: surface)
        let rejectLine = try await readLine(from: peerFD)
        let rejectReq = try #require(JSONSerialization.jsonObject(with: Data(rejectLine.utf8)) as? [String: Any])
        let rejectID = try #require(rejectReq["id"] as? String)
        try writeFrame([
            "type": "newConversationReply",
            "id": rejectID,
            "accepted": false,
            "busy": false,
            "waiting": false,
        ], to: peerFD)

        try await waitUntil { bridge.pendingNewConversation == nil && bridge.newConversationRejected }
        #expect(bridge.conversation == "conv-2")
        #expect(bridge.rows.count == 1)

        // Terminal-initiated /new pushes a snapshot with a new conversation ID after ready.
        let generation = bridge.sessionGeneration
        try writeFrame(["type": "snapshot", "conversation": "conv-3"], to: peerFD)
        try await waitUntil { bridge.isReceivingSnapshot }
        #expect(bridge.conversation == "conv-2")
        #expect(bridge.rows.count == 1)
        #expect(bridge.sessionGeneration == generation)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false, "configOptions": initialConfig], to: peerFD)
        try await waitUntil { bridge.conversation == "conv-3" && bridge.rows.isEmpty }
        #expect(bridge.sessionGeneration == generation + 1)
        #expect(!bridge.isReceivingSnapshot)
        #expect(bridge.modelOption?.currentValue == "gemini-4-neon")
    }

    // MARK: - Optimistic send

    @Test
    func submit_moves_message_to_display_rows_immediately_and_deduplicates_or_restores_on_reject() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-send",
            token: UUID(),
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        defer { close(peerFD) }
        _ = try await readLine(from: peerFD) // hello

        try writeFrame(["type": "snapshot", "conversation": "conv-send"], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { bridge.isReady }

        // 1. ACP order: optimistic bubble appears immediately, server sends user row then reply.
        bridge.draft = "Hello agent"
        bridge.submit(from: surface)
        #expect(bridge.draft.isEmpty)
        #expect(bridge.pendingSend != nil)
        #expect(bridge.displayRows.count == 1)
        #expect(bridge.displayRows[0].kind == .user)
        #expect(bridge.displayRows[0].text == "Hello agent")

        let sendLine1 = try await readLine(from: peerFD)
        let sendReq1 = try #require(JSONSerialization.jsonObject(with: Data(sendLine1.utf8)) as? [String: Any])
        let sendID1 = try #require(sendReq1["id"] as? String)

        try writeFrame(["type": "row", "row": ["id": "u1", "kind": "user", "text": "Hello agent"]], to: peerFD)
        try writeFrame(["type": "reply", "id": sendID1, "accepted": true, "busy": true, "waiting": false], to: peerFD)
        try await waitUntil { bridge.pendingSend == nil && bridge.isBusy && bridge.rows.count == 1 }
        #expect(bridge.displayRows.count == 1)
        #expect(bridge.displayRows[0].id == "u1")

        try writeFrame(["type": "status", "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { !bridge.isBusy }

        // 2. Pi order: reply(accepted: true, busy: true) arrives before echoed user row — no flicker.
        bridge.draft = "Second message"
        bridge.submit(from: surface)
        #expect(bridge.draft.isEmpty)
        #expect(bridge.displayRows.count == 2)

        let sendLine2 = try await readLine(from: peerFD)
        let sendReq2 = try #require(JSONSerialization.jsonObject(with: Data(sendLine2.utf8)) as? [String: Any])
        let sendID2 = try #require(sendReq2["id"] as? String)

        try writeFrame(["type": "reply", "id": sendID2, "accepted": true, "busy": true, "waiting": false], to: peerFD)
        try await waitUntil { bridge.pendingSend == nil && bridge.isBusy }
        #expect(bridge.displayRows.count == 2)
        #expect(bridge.displayRows[1].text == "Second message")

        try writeFrame(["type": "row", "row": ["id": "u2", "kind": "user", "text": "Second message"]], to: peerFD)
        try await waitUntil { bridge.rows.count == 2 }
        #expect(bridge.displayRows.count == 2)
        #expect(bridge.displayRows[1].id == "u2")

        try writeFrame(["type": "status", "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { !bridge.isBusy }

        // 3. Rejected send removes optimistic bubble and restores draft.
        bridge.draft = "Will be rejected"
        bridge.submit(from: surface)
        #expect(bridge.draft.isEmpty)
        #expect(bridge.displayRows.count == 3)

        let sendLine3 = try await readLine(from: peerFD)
        let sendReq3 = try #require(JSONSerialization.jsonObject(with: Data(sendLine3.utf8)) as? [String: Any])
        let sendID3 = try #require(sendReq3["id"] as? String)

        try writeFrame(["type": "reply", "id": sendID3, "accepted": false, "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { bridge.pendingSend == nil && bridge.sendRejected }
        #expect(bridge.displayRows.count == 2)
        #expect(bridge.draft == "Will be rejected")
    }

    // MARK: - Permissions

    @Test
    func bridge_syncs_and_resolves_permissions_over_socket() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-perm",
            token: UUID(),
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        defer { close(peerFD) }
        _ = try await readLine(from: peerFD) // hello

        let firstPermission: [String: Any] = [
            "id": "perm-1",
            "title": "Run command",
            "details": "{\n  \"command\": \"ls -la\"\n}",
            "options": [
                ["optionId": "allow-once", "name": "Allow", "kind": "allow_once"],
                ["optionId": "reject-once", "name": "Deny", "kind": "reject_once"],
            ],
        ]
        let secondPermission: [String: Any] = [
            "id": "perm-2",
            "title": "Write file",
            "options": [
                ["optionId": "allow-always", "name": "Always Allow", "kind": "allow_always"],
                ["optionId": "reject-once", "name": "Deny", "kind": "reject_once"],
            ],
        ]

        // Snapshot includes an already-pending permission queue.
        try writeFrame(["type": "snapshot", "conversation": "conv-perm"], to: peerFD)
        try writeFrame([
            "type": "snapshotEnd",
            "busy": true,
            "waiting": true,
            "permissions": [firstPermission, secondPermission],
        ], to: peerFD)

        try await waitUntil { bridge.isReady && bridge.pendingPermissions.count == 2 }
        #expect(bridge.pendingPermissions[0].id == "perm-1")
        #expect(bridge.pendingPermissions[0].title == "Run command")
        #expect(bridge.pendingPermissions[0].details == "{\n  \"command\": \"ls -la\"\n}")
        #expect(bridge.pendingPermissions[0].options.map(\.kind) == [.allowOnce, .rejectOnce])

        // Invalid option ID and read-only surface are ignored.
        bridge.respondToPermission("perm-1", optionID: "nonexistent", from: surface)
        #expect(bridge.pendingPermissionID == nil)
        surface.isReadOnly = true
        bridge.respondToPermission("perm-1", optionID: "allow-once", from: surface)
        #expect(bridge.pendingPermissionID == nil)
        surface.isReadOnly = false

        // Select an option for the first permission.
        bridge.respondToPermission("perm-1", optionID: "allow-once", from: surface)
        #expect(bridge.pendingPermissionID == "perm-1")

        let replyLine1 = try await readLine(from: peerFD)
        let replyCmd1 = try #require(JSONSerialization.jsonObject(with: Data(replyLine1.utf8)) as? [String: Any])
        #expect(replyCmd1["type"] as? String == "permissionReply")
        #expect(replyCmd1["permissionId"] as? String == "perm-1")
        #expect(replyCmd1["optionId"] as? String == "allow-once")
        let replyID1 = try #require(replyCmd1["id"] as? String)

        try writeFrame([
            "type": "permissionReply",
            "id": replyID1,
            "accepted": true,
            "busy": true,
            "waiting": true,
            "permissions": [secondPermission],
        ], to: peerFD)

        try await waitUntil { bridge.pendingPermissionID == nil && bridge.pendingPermissions.count == 1 }
        #expect(bridge.pendingPermissions[0].id == "perm-2")
        #expect(!bridge.permissionRejected)

        // Rejected reply while permission remains pending sets permissionRejected.
        bridge.respondToPermission("perm-2", optionID: nil, from: surface)
        let replyLine2 = try await readLine(from: peerFD)
        let replyCmd2 = try #require(JSONSerialization.jsonObject(with: Data(replyLine2.utf8)) as? [String: Any])
        #expect(replyCmd2["type"] as? String == "permissionReply")
        #expect(replyCmd2["permissionId"] as? String == "perm-2")
        #expect(replyCmd2["optionId"] == nil)
        let replyID2 = try #require(replyCmd2["id"] as? String)

        try writeFrame([
            "type": "permissionReply",
            "id": replyID2,
            "accepted": false,
            "busy": true,
            "waiting": true,
            "permissions": [secondPermission],
        ], to: peerFD)

        try await waitUntil { bridge.pendingPermissionID == nil && bridge.permissionRejected }
        #expect(bridge.pendingPermissions.count == 1)

        // Terminal resolving the permission clears pendingPermissions and permissionRejected.
        try writeFrame([
            "type": "status",
            "busy": false,
            "waiting": false,
            "permissions": [],
        ], to: peerFD)

        try await waitUntil { bridge.pendingPermissions.isEmpty && !bridge.isWaiting }
        #expect(!bridge.permissionRejected)
    }

    // MARK: - Attachments

    @Test
    func bridge_sends_attachments_without_text_and_restores_on_reject() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-attach",
            token: UUID(),
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        defer { close(peerFD) }
        _ = try await readLine(from: peerFD) // hello

        try writeFrame(["type": "snapshot", "conversation": "conv-attach"], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { bridge.isReady }

        let imageAttachment = AgentAttachment(
            id: "img-1",
            kind: .image,
            name: "mockup.png",
            mimeType: "image/png",
            data: Data("fakepng".utf8).base64EncodedString(),
            byteCount: 7
        )
        let textAttachment = AgentAttachment(
            id: "txt-1",
            kind: .text,
            name: "notes.txt",
            mimeType: "text/plain",
            text: "line 1\nline 2",
            byteCount: 13
        )

        // Attachment-only submission (empty draft text) succeeds and echoes attachments.
        bridge.appendDraftAttachments([imageAttachment, textAttachment], error: nil)
        #expect(bridge.hasDraftContent)
        bridge.submit(from: surface)
        #expect(bridge.draftAttachments.isEmpty)
        #expect(bridge.displayRows.count == 1)
        #expect(bridge.displayRows[0].resolvedAttachments == [imageAttachment, textAttachment])

        let sendLine = try await readLine(from: peerFD)
        let sendCmd = try #require(JSONSerialization.jsonObject(with: Data(sendLine.utf8)) as? [String: Any])
        let sendID = try #require(sendCmd["id"] as? String)
        let wireAttachments = try #require(sendCmd["attachments"] as? [[String: Any]])
        #expect(wireAttachments.count == 2)
        #expect(wireAttachments[0]["kind"] as? String == "image")
        #expect(wireAttachments[1]["kind"] as? String == "text")

        try writeFrame([
            "type": "row",
            "row": [
                "id": "u-att-1",
                "kind": "user",
                "text": "",
                "attachments": wireAttachments,
            ],
        ], to: peerFD)
        try writeFrame(["type": "reply", "id": sendID, "accepted": true, "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { bridge.pendingSend == nil && bridge.rows.count == 1 }
        #expect(bridge.rows[0].resolvedAttachments.count == 2)
        #expect(bridge.rows[0].resolvedAttachments[0].name == "mockup.png")
        #expect(bridge.rows[0].resolvedAttachments[1].text == "line 1\nline 2")

        // Rejected submission restores both draft text and draft attachments.
        bridge.draft = "Check this"
        bridge.appendDraftAttachments([imageAttachment], error: nil)
        bridge.submit(from: surface)
        #expect(bridge.draft.isEmpty)
        #expect(bridge.draftAttachments.isEmpty)

        let rejectLine = try await readLine(from: peerFD)
        let rejectCmd = try #require(JSONSerialization.jsonObject(with: Data(rejectLine.utf8)) as? [String: Any])
        let rejectID = try #require(rejectCmd["id"] as? String)
        try writeFrame(["type": "reply", "id": rejectID, "accepted": false, "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { bridge.pendingSend == nil && bridge.sendRejected }
        #expect(bridge.draft == "Check this")
        #expect(bridge.draftAttachments == [imageAttachment])
    }

    @Test
    func agent_app_commands_trigger_new_conversation_and_toggle_terminal_visibility() async throws {
        let (_, _, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        let originalGUIEnabled = AgentSettings.shared.guiEnabled
        let originalNewShortcut = HotkeyRegistry.selectedShortcutString(for: .agentNewConversation)
        let originalShowShortcut = HotkeyRegistry.selectedShortcutString(for: .agentShowTerminal)
        defer {
            AgentSettings.shared.guiEnabled = originalGUIEnabled
            HotkeyRegistry.setShortcutString(originalNewShortcut, for: .agentNewConversation)
            HotkeyRegistry.setShortcutString(originalShowShortcut, for: .agentShowTerminal)
            AgentRegistry.shared.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }
        AgentSettings.shared.guiEnabled = true

        let ctx = AppCommandContext(appState: appState, projectStore: projectStore)

        // No active agent bridge: both commands are unavailable.
        #expect(AppCommand.agentNewConversation.action(in: ctx) == nil)
        #expect(AppCommand.agentShowTerminal.action(in: ctx) == nil)

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-cmd",
            token: UUID(),
            windowID: windowID,
            registry: .shared
        )
        AgentRegistry.shared.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        defer { close(peerFD) }
        _ = try await readLine(from: peerFD) // hello

        try writeFrame(["type": "snapshot", "conversation": "conv-cmd"], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { bridge.isReady }

        #expect(bridge.showsGUI(in: windowID))

        // New Conversation command works while Agent GUI is shown and sends the bridge command.
        let newConvAction = try #require(AppCommand.agentNewConversation.action(in: ctx))
        newConvAction()
        let requestLine = try await readLine(from: peerFD)
        let request = try #require(JSONSerialization.jsonObject(with: Data(requestLine.utf8)) as? [String: Any])
        #expect(request["type"] as? String == "newConversation")
        let requestID = try #require(request["id"] as? String)
        try writeFrame([
            "type": "newConversationReply",
            "id": requestID,
            "accepted": true,
            "conversation": "conv-cmd-2",
            "busy": false,
            "waiting": false,
        ], to: peerFD)
        try await waitUntil { bridge.pendingNewConversation == nil && bridge.conversation == "conv-cmd-2" }

        // Read-only surface disables New Conversation while keeping Show Terminal available.
        surface.isReadOnly = true
        #expect(AppCommand.agentNewConversation.action(in: ctx) == nil)
        #expect(AppCommand.agentShowTerminal.action(in: ctx) != nil)
        surface.isReadOnly = false

        // Show Terminal hides Agent GUI; invoking it again returns to Agent GUI.
        let showTerminalAction = try #require(AppCommand.agentShowTerminal.action(in: ctx))
        showTerminalAction()
        #expect(!bridge.showsGUI(in: windowID))
        // New Conversation does not apply while viewing the terminal.
        #expect(AppCommand.agentNewConversation.action(in: ctx) == nil)

        let returnToGUIAction = try #require(AppCommand.agentShowTerminal.action(in: ctx))
        returnToGUIAction()
        #expect(bridge.showsGUI(in: windowID))

        // Disabling Agent GUI globally makes both commands unavailable.
        AgentSettings.shared.guiEnabled = false
        #expect(AppCommand.agentNewConversation.action(in: ctx) == nil)
        #expect(AppCommand.agentShowTerminal.action(in: ctx) == nil)
        AgentSettings.shared.guiEnabled = true

        // MainAppResponder dispatches bound chords for both actions.
        HotkeyRegistry.setShortcutString("cmd+opt+k", for: .agentShowTerminal)
        let responder = MainAppResponder(appState: appState, projectStore: projectStore)
        let keyEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .option],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "k",
            charactersIgnoringModifiers: "k",
            isARepeat: false,
            keyCode: 40
        ))
        #expect(responder.handle(keyEvent) == .handled)
        #expect(!bridge.showsGUI(in: windowID))
        #expect(responder.handle(keyEvent) == .handled)
        #expect(bridge.showsGUI(in: windowID))
    }

    @Test
    func bridge_exit_sends_exit_command_and_closes_when_peer_disconnects() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-exit",
            token: UUID(),
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        var peerClosed = false
        defer {
            if !peerClosed { close(peerFD) }
        }
        _ = try await readLine(from: peerFD) // hello

        try writeFrame(["type": "snapshot", "conversation": "conv-exit"], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": true, "waiting": false], to: peerFD)
        try await waitUntil { bridge.isReady && bridge.isBusy }

        // Read-only surface ignores exit requests.
        surface.isReadOnly = true
        bridge.exit(from: surface)
        #expect(!bridge.isExiting)
        surface.isReadOnly = false

        // Writable surface sends exit even while busy and blocks duplicate sends.
        bridge.exit(from: surface)
        #expect(bridge.isExiting)
        bridge.draft = "Ignored while exiting"
        bridge.submit(from: surface)
        #expect(bridge.pendingSend == nil)

        let exitLine = try await readLine(from: peerFD)
        let exitCmd = try #require(JSONSerialization.jsonObject(with: Data(exitLine.utf8)) as? [String: Any])
        #expect(exitCmd["type"] as? String == "exit")

        // Closing the peer socket finishes teardown and detaches the bridge from the pane.
        close(peerFD)
        peerClosed = true
        try await waitUntil { registry.bridge(for: pane) == nil && !bridge.isReady && !bridge.isExiting }
    }

    // MARK: - Side-channel completion

    @Test
    func bridge_complete_streams_isolated_response_and_handles_reject_timeout_and_cancel() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-complete",
            token: UUID(),
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        var peerClosed = false
        defer {
            if !peerClosed { close(peerFD) }
        }
        _ = try await readLine(from: peerFD) // hello

        try writeFrame(["type": "snapshot", "conversation": "conv-complete"], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false], to: peerFD)
        try await waitUntil { bridge.isReady }

        // 1. Successful streamed completion does not modify conversation rows.
        var partials: [String] = []
        let successTask = Task {
            await bridge.complete(
                instructions: "Write a commit message.",
                prompt: "File: Foo.swift\n+let x = 1",
                maximumResponseTokens: 160,
                onPartial: { partials.append($0) }
            )
        }
        let reqLine1 = try await readLine(from: peerFD)
        let req1 = try #require(JSONSerialization.jsonObject(with: Data(reqLine1.utf8)) as? [String: Any])
        #expect(req1["type"] as? String == "complete")
        #expect(req1["instructions"] as? String == "Write a commit message.")
        #expect(req1["prompt"] as? String == "File: Foo.swift\n+let x = 1")
        #expect(req1["maxTokens"] as? Int == 160)
        let reqID1 = try #require(req1["id"] as? String)

        try writeFrame(["type": "completeUpdate", "id": reqID1, "text": ""], to: peerFD)
        try writeFrame(["type": "completeUpdate", "id": reqID1, "text": "Add x"], to: peerFD)
        try writeFrame(["type": "completeReply", "id": reqID1, "accepted": true, "text": "Add x constant"], to: peerFD)

        let result1 = await successTask.value
        #expect(result1 == "Add x constant")
        #expect(partials == ["Add x"])
        #expect(bridge.rows.isEmpty)
        #expect(!bridge.isBusy)

        // 2. Rejected completion returns nil.
        let rejectTask = Task {
            await bridge.complete(instructions: "Rules", prompt: "Diff", onPartial: { _ in })
        }
        let reqLine2 = try await readLine(from: peerFD)
        let req2 = try #require(JSONSerialization.jsonObject(with: Data(reqLine2.utf8)) as? [String: Any])
        let reqID2 = try #require(req2["id"] as? String)
        try writeFrame(["type": "completeReply", "id": reqID2, "accepted": false, "error": "busy"], to: peerFD)
        #expect(await rejectTask.value == nil)

        // 3. Unacknowledged request times out quickly (legacy bridge) and sends cancelComplete.
        let timeoutTask = Task {
            await bridge.complete(
                instructions: "Rules",
                prompt: "Diff",
                ackTimeout: .milliseconds(100),
                responseTimeout: .seconds(5),
                onPartial: { _ in }
            )
        }
        let reqLine3 = try await readLine(from: peerFD)
        let req3 = try #require(JSONSerialization.jsonObject(with: Data(reqLine3.utf8)) as? [String: Any])
        let reqID3 = try #require(req3["id"] as? String)
        #expect(await timeoutTask.value == nil)

        let cancelLine3 = try await readLine(from: peerFD)
        let cancelCmd3 = try #require(JSONSerialization.jsonObject(with: Data(cancelLine3.utf8)) as? [String: Any])
        #expect(cancelCmd3["type"] as? String == "cancelComplete")
        #expect(cancelCmd3["id"] as? String == reqID3)

        // 4. Closing the socket wakes up an in-flight completion with nil.
        let disconnectTask = Task {
            await bridge.complete(instructions: "Rules", prompt: "Diff", onPartial: { _ in })
        }
        _ = try await readLine(from: peerFD)
        close(peerFD)
        peerClosed = true
        #expect(await disconnectTask.value == nil)
    }

    // MARK: - Session history & resume

    @Test
    func list_and_resume_sessions_loads_paginated_history_and_replaces_transcript() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let windowID = UUID()
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(windowID))
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }

        let (socketPath, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer { cleanup() }

        let token = UUID()
        let bridge = AgentBridge(
            provider: .antigravity,
            path: socketPath,
            conversation: "conv-1",
            token: token,
            windowID: windowID,
            registry: registry
        )
        registry.bind(bridge, toSession: pane.sessionName)

        let peerFD = try await acceptClient(on: serverFD)
        defer { close(peerFD) }
        _ = try await readLine(from: peerFD) // hello

        try writeFrame(["type": "snapshot", "conversation": "conv-1"], to: peerFD)
        try writeFrame([
            "type": "row",
            "row": ["id": "u1", "kind": "user", "text": "Current message"],
        ], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false, "canResume": true], to: peerFD)

        try await waitUntil { bridge.isReady && bridge.canResume && bridge.rows.count == 1 }

        // 1. Load initial page of sessions.
        bridge.loadSessions(from: surface)
        #expect(bridge.isLoadingSessions)

        let listLine1 = try await readLine(from: peerFD)
        let listReq1 = try #require(JSONSerialization.jsonObject(with: Data(listLine1.utf8)) as? [String: Any])
        #expect(listReq1["type"] as? String == "listSessions")
        #expect(listReq1["cursor"] == nil)
        let listID1 = try #require(listReq1["id"] as? String)

        try writeFrame([
            "type": "sessionsReply",
            "id": listID1,
            "accepted": true,
            "sessions": [
                ["id": "conv-1", "title": "Current chat", "updatedAt": "2026-11-25T07:10:09Z"],
                ["id": "conv-old", "title": "Previous chat", "updatedAt": "2026-11-24T09:00:00Z", "messageCount": 12],
            ],
            "nextCursor": "page-2",
        ], to: peerFD)

        try await waitUntil { !bridge.isLoadingSessions && bridge.sessions.count == 2 }
        #expect(bridge.nextSessionsCursor == "page-2")
        #expect(!bridge.sessionsLoadFailed)

        // 2. Load next page and deduplicate overlap.
        bridge.loadMoreSessions(from: surface)
        #expect(bridge.isLoadingMoreSessions)

        let listLine2 = try await readLine(from: peerFD)
        let listReq2 = try #require(JSONSerialization.jsonObject(with: Data(listLine2.utf8)) as? [String: Any])
        #expect(listReq2["type"] as? String == "listSessions")
        #expect(listReq2["cursor"] as? String == "page-2")
        let listID2 = try #require(listReq2["id"] as? String)

        try writeFrame([
            "type": "sessionsReply",
            "id": listID2,
            "accepted": true,
            "sessions": [
                ["id": "conv-old", "title": "Previous chat"],
                ["id": "conv-older", "title": "Older chat"],
            ],
        ], to: peerFD)

        try await waitUntil { !bridge.isLoadingMoreSessions && bridge.sessions.count == 3 }
        #expect(bridge.nextSessionsCursor == nil)

        // 3. Resuming the active conversation is a no-op.
        bridge.resumeSession("conv-1", from: surface)
        #expect(bridge.pendingResumeSession == nil)

        // 4. Resuming a previous conversation replaces rows via snapshot and clears pending state.
        bridge.resumeSession("conv-old", from: surface)
        #expect(bridge.pendingResumeSession != nil)

        let resumeLine = try await readLine(from: peerFD)
        let resumeReq = try #require(JSONSerialization.jsonObject(with: Data(resumeLine.utf8)) as? [String: Any])
        #expect(resumeReq["type"] as? String == "resumeSession")
        #expect(resumeReq["sessionId"] as? String == "conv-old")
        let resumeID = try #require(resumeReq["id"] as? String)

        try writeFrame(["type": "snapshot", "conversation": "conv-old"], to: peerFD)
        try writeFrame([
            "type": "row",
            "row": ["id": "h1", "kind": "user", "text": "Old question"],
        ], to: peerFD)
        try writeFrame([
            "type": "row",
            "row": ["id": "h2", "kind": "assistant", "text": "Old answer"],
        ], to: peerFD)
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false, "canResume": true], to: peerFD)
        try writeFrame([
            "type": "resumeSessionReply",
            "id": resumeID,
            "accepted": true,
            "conversation": "conv-old",
            "busy": false,
            "waiting": false,
        ], to: peerFD)

        try await waitUntil { bridge.pendingResumeSession == nil && bridge.conversation == "conv-old" }
        #expect(!bridge.resumeSessionRejected)
        #expect(bridge.rows.map(\.id) == ["h1", "h2"])

        // 5. Rejected resume keeps the active conversation intact.
        bridge.resumeSession("conv-older", from: surface)
        let rejectLine = try await readLine(from: peerFD)
        let rejectReq = try #require(JSONSerialization.jsonObject(with: Data(rejectLine.utf8)) as? [String: Any])
        let rejectID = try #require(rejectReq["id"] as? String)
        try writeFrame([
            "type": "resumeSessionReply",
            "id": rejectID,
            "accepted": false,
            "busy": false,
            "waiting": false,
        ], to: peerFD)

        try await waitUntil { bridge.pendingResumeSession == nil && bridge.resumeSessionRejected }
        #expect(bridge.conversation == "conv-old")
        #expect(bridge.rows.map(\.id) == ["h1", "h2"])
    }

    private func makeListeningBridgeSocket(prefix: String) throws -> (String, Int32, () -> Void) {
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6))
        let directory = "/tmp/macterm-\(prefix)-\(token)"
        try FileManager.default.createDirectory(
            atPath: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: mode_t(0o700))]
        )
        let path = "\(directory)/bridge.sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in bytes.enumerated() {
                raw[index] = byte
            }
            raw[bytes.count] = 0
        }
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bindResult == 0)
        try #require(listen(fd, 4) == 0)

        return (path, fd, {
            close(fd)
            try? FileManager.default.removeItem(atPath: directory)
        })
    }

    private func acceptClient(on serverFD: Int32) async throws -> Int32 {
        try await Task.detached {
            var pfd = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 5000)
            guard ready > 0 else { throw POSIXError(.ETIMEDOUT) }
            let client = accept(serverFD, nil, nil)
            guard client >= 0 else { throw POSIXError(.ECONNABORTED) }
            return client
        }.value
    }

    private func readLine(from fd: Int32) async throws -> String {
        try await Task.detached {
            var data = Data()
            var byte: UInt8 = 0
            while true {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, 5000)
                guard ready > 0 else { throw POSIXError(.ETIMEDOUT) }
                let count = read(fd, &byte, 1)
                guard count == 1 else { throw POSIXError(.ECONNRESET) }
                if byte == 0x0A { break }
                data.append(byte)
            }
            return String(decoding: data, as: UTF8.self)
        }.value
    }

    private func writeFrame(_ object: [String: Any], to fd: Int32) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = write(fd, base.advanced(by: offset), data.count - offset)
                guard written > 0 else { throw POSIXError(.EPIPE) }
                offset += written
            }
        }
    }

    private func sendUnixLine(_ payload: Data, to socketPath: String) async throws -> Data {
        try await Task.detached {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            defer { close(fd) }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(socketPath.utf8)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                for (index, byte) in bytes.enumerated() {
                    raw[index] = byte
                }
                raw[bytes.count] = 0
            }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }

            var line = payload
            line.append(0x0A)
            try line.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < line.count {
                    let written = write(fd, base.advanced(by: offset), line.count - offset)
                    guard written > 0 else { throw POSIXError(.EPIPE) }
                    offset += written
                }
            }
            shutdown(fd, SHUT_WR)

            var response = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 {
                    response.append(contentsOf: buffer[0 ..< n])
                } else {
                    break
                }
            }
            return response
        }.value
    }

    @Test
    func web_transcripts_keep_hosts_separate_and_revoke_old_attachments() async throws {
        let (_, registry, appState, projectStore) = makeHandler()
        let pane = try seedPane(appState, projectStore)
        let (path, serverFD, cleanup) = try makeListeningBridgeSocket(prefix: "agent")
        defer {
            registry.disconnect(pane: pane)
            SurfaceRegistry.shared.destroySurfaces(of: pane)
            cleanup()
        }
        let bridge = AgentBridge(provider: .pi, path: path, conversation: "web-1", token: UUID(), windowID: nil, registry: registry)
        registry.bind(bridge, toSession: pane.sessionName)
        let peer = try await acceptClient(on: serverFD)
        defer { close(peer) }
        _ = try await readLine(from: peer)
        try writeFrame(["type": "snapshot", "conversation": "web-1"], to: peer)
        for index in 0 ..< 70 {
            try writeFrame([
                "type": "row",
                "row": ["id": "row-\(index)", "kind": "assistant", "text": "Paragraph \(index)\n\n```swift\nlet count = \(index)\n```"],
            ], to: peer)
        }
        try writeFrame([
            "type": "row",
            "row": [
                "id": "image-row", "kind": "user", "text": "Image",
                "attachments": [["id": "image", "kind": "image", "name": "test.png", "mimeType": "image/png", "data": "aGVsbG8="]],
            ],
        ], to: peer)
        try writeFrame(["type": "snapshotEnd", "busy": true, "waiting": false], to: peer)
        try await waitUntil { bridge.isReady && bridge.rows.count == 71 }
        let input = AgentWebInput(bridge: bridge, appearance: .default)
        let firstSurface = SurfaceRegistry.shared.surface(for: pane, in: .window(UUID()))
        let secondSurface = SurfaceRegistry.shared.surface(for: pane, in: .window(UUID()))
        let first = firstSurface.agentTranscript(for: bridge)
        let second = secondSurface.agentTranscript(for: bridge)
        #expect(first === firstSurface.agentTranscript(for: bridge))
        #expect(first !== second)
        first.update(input)
        second.update(input)
        let a = first.makeWebView()
        let b = second.makeWebView()
        let windows = [a, b].map { web in
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 780),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = web
            return window
        }
        defer {
            first.detach()
            second.detach()
            windows.forEach { $0.close() }
        }
        first.setVisible(true)
        second.setVisible(true)
        try await waitUntil(timeout: .seconds(20)) {
            (a.alphaValue == 1 && b.alphaValue == 1) || first.usesNativeFallback || second.usesNativeFallback
        }
        try #require(!first.usesNativeFallback && !second.usesNativeFallback)
        let former = AgentTranscriptContainer()
        former.controller = first
        windows[0].contentView = former
        let replacement = AgentTranscriptContainer()
        replacement.controller = first
        windows[0].contentView = replacement
        AgentTranscriptWebView.dismantleNSView(former, coordinator: ())
        #expect(first.webView === a)
        #expect(a.superview === replacement)
        #expect(try await webString(a, "return String(document.querySelectorAll('article[data-row-id]').length)") == "30")
        #expect(try await webString(b, "return String(document.querySelectorAll('article[data-row-id]').length)") == "30")
        _ = try await webString(a, "document.querySelector('.history-control button').click(); return 'ok'")
        try await waitUntil { first.pagination.anchorStartID != nil }
        try await waitForWeb(a, "String(document.querySelectorAll('article[data-row-id]').length)", equals: "60")
        #expect(try await webString(b, "return String(document.querySelectorAll('article[data-row-id]').length)") == "30")
        #expect(second.pagination.anchorStartID == nil)
        for index in 0 ..< 2 {
            try writeFrame([
                "type": "row",
                "row": ["id": "tool-\(index)", "kind": "tool", "name": "Read", "status": "completed", "text": "Tool output"],
            ], to: peer)
        }
        try await waitUntil { bridge.rows.count == 73 }
        first.update(AgentWebInput(bridge: bridge, appearance: .default))
        second.update(AgentWebInput(bridge: bridge, appearance: .default))
        try await waitForWeb(a, "String(!!document.querySelector('.tool-group'))", equals: "true")
        try await waitForWeb(b, "String(!!document.querySelector('.tool-group'))", equals: "true")
        _ = try await webString(a, "document.querySelector('.tool-summary').click(); return 'ok'")
        try await waitUntil { first.viewState.expandedToolGroupIds.contains("tool-0") }
        #expect(try await webString(b, "return String(document.querySelector('.tool-group').open)") == "false")
        #expect(second.viewState.expandedToolGroupIds.isEmpty)

        let handler = AgentWebSchemeHandler(resourceRoot: nil)
        let token = handler.authorize(bridge, generation: bridge.sessionGeneration)
        let attachmentURL = try #require(URL(string: "macterm-agent://attachment/\(token)/image-row/image"))
        #expect(handler.resource(for: attachmentURL)?.data == Data("hello".utf8))
        let other = AgentWebSchemeHandler(resourceRoot: nil)
        _ = other.authorize(bridge, generation: bridge.sessionGeneration)
        #expect(other.resource(for: attachmentURL) == nil)
        var focusCount = 0
        first.onFocus = { focusCount += 1 }
        _ = try await webString(
            a,
            """
            window.webkit.messageHandlers.mactermAgent.postMessage({
                type: 'focusPane', instanceId: 'expired', sessionGeneration: 1
            });
            return 'ok';
            """
        )
        _ = try await webString(
            a,
            "document.querySelector('main').dispatchEvent(new PointerEvent('pointerdown',{bubbles:true})); return 'ok'"
        )
        try await waitUntil { focusCount == 1 }

        try writeFrame(["type": "snapshot", "conversation": "web-2"], to: peer)
        try await waitUntil { bridge.isReceivingSnapshot }
        #expect(handler.resource(for: attachmentURL) == nil)
        try writeFrame(
            ["type": "row", "row": [
                "id": "new",
                "kind": "assistant",
                "text": "<script>window.__xss=1</script>\n\n[bad](javascript:alert(1))",
            ]],
            to: peer
        )
        try writeFrame(["type": "snapshotEnd", "busy": false, "waiting": false], to: peer)
        try await waitUntil { bridge.conversation == "web-2" }
        first.update(AgentWebInput(bridge: bridge, appearance: .default))
        second.update(AgentWebInput(bridge: bridge, appearance: .default))
        try await waitForWeb(a, "String(document.querySelectorAll('article[data-row-id]').length)", equals: "1")
        #expect(try await webString(a, "return String(window.__xss === undefined && !document.querySelector('a[href^=javascript]'))") ==
            "true")
        #expect(first.pagination.anchorStartID == nil)
        #expect(handler.resource(for: attachmentURL) == nil)

        first.webViewWebContentProcessDidTerminate(a)
        first.webViewWebContentProcessDidTerminate(a)
        first.webViewWebContentProcessDidTerminate(a)
        #expect(first.usesNativeFallback)
        #expect(first.webView == nil)
        #expect(second.webView === b)
    }

    private func waitForWeb(_ web: WKWebView, _ expression: String, equals expected: String) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try await webString(web, "return \(expression)") != expected {
            if ContinuousClock.now >= deadline { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func webString(_ web: WKWebView, _ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case let .success(value): continuation.resume(returning: value as? String ?? "")
                case let .failure(error): continuation.resume(throwing: error)
                }
            }
        }
    }

    private func waitUntil(timeout: Duration = .seconds(3), condition: @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline {
                Issue.record("Timed out waiting for condition")
                throw POSIXError(.ETIMEDOUT)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
