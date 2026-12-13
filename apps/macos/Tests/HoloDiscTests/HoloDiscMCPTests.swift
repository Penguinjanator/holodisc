import Foundation
import Testing
@testable import HoloDiscCore

@Suite("HoloDisc Headless MCP Server & 1-Click Installer")
struct HoloDiscMCPTests {

    private func decode(_ line: String?) throws -> [String: Any] {
        let raw = try #require(line)
        let data = try #require(raw.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func makeSandbox() throws -> (root: URL, store: ProjectStore) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-mcp-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ProjectStore(baseDirectory: root)
        return (root, store)
    }

    @Test("MCP initialize, tools/list, resources/read (MCP App UI), and --read-only gating")
    func protocolHandshakeAndReadOnlyMode() async throws {
        let (root, store) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }

        let server = HoloDiscMCPServer(configuration: .init(readOnly: false, store: store))
        let initResp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#))
        let initResult = try #require(initResp["result"] as? [String: Any])
        #expect(initResult["protocolVersion"] as? String == "2025-06-18")
        let initCaps = try #require(initResult["capabilities"] as? [String: Any])
        let resCaps = try #require(initCaps["resources"] as? [String: Any])
        #expect(resCaps["subscribe"] as? Bool == true)

        // Notifications must produce no output line.
        let notifResp = await server.handleLine(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(notifResp == nil)

        // Full mode exposes all tools including mutating ones, with MCP App metadata on render_preview.
        let toolsResp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let toolsResult = try #require(toolsResp["result"] as? [String: Any])
        let tools = try #require(toolsResult["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names.contains("list_projects"))
        #expect(names.contains("edit_project"))
        #expect(names.contains("render_preview"))
        #expect(names.contains("drive_readiness"))
        #expect(names.contains("export_wishbox_gift"))
        #expect(names.contains("burn_disc"))

        let previewTool = try #require(tools.first { $0["name"] as? String == "render_preview" })
        let meta = try #require(previewTool["_meta"] as? [String: Any])
        let ui = try #require(meta["ui"] as? [String: Any])
        #expect(ui["resourceUri"] as? String == HoloDiscMCPAppUI.previewResourceURI)

        // MCP App HTML resource reads cleanly with CSP metadata.
        let resResp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"ui://holodisc/preview"}}"#))
        let resResult = try #require(resResp["result"] as? [String: Any])
        let contents = try #require(resResult["contents"] as? [[String: Any]])
        #expect(contents.first?["mimeType"] as? String == HoloDiscMCPAppUI.mimeType)
        #expect((contents.first?["text"] as? String)?.contains("ui/notifications/tool-result") == true)

        // Read-only mode omits and blocks mutating tools.
        let roServer = HoloDiscMCPServer(configuration: .init(readOnly: true, store: store))
        let roToolsResp = try decode(await roServer.handleLine(#"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#))
        let roTools = try #require((roToolsResp["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let roNames = Set(roTools.compactMap { $0["name"] as? String })
        #expect(roNames.contains("export_wishbox_gift"))
        #expect(!roNames.contains("burn_disc"))
        #expect(!roNames.contains("edit_project"))

        let blocked = try decode(await roServer.handleLine(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"create_project","arguments":{"title":"Blocked"}}}"#))
        let blockedResult = try #require(blocked["result"] as? [String: Any])
        #expect(blockedResult["isError"] as? Bool == true)
    }

    @Test("Headless E2E workflow: create -> edit -> inspect -> render_preview -> safe burn gate")
    func headlessWorkflowE2E() async throws {
        let (root, store) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }

        let server = HoloDiscMCPServer(configuration: .init(readOnly: false, store: store))

        // 1. Create project
        let createResp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"create_project","arguments":{"title":"MCP_TEST_DISC","template":"starter"}}}"#))
        let createResult = try #require(createResp["result"] as? [String: Any])
        #expect(createResult["isError"] as? Bool == false)
        let createStructured = try #require(createResult["structuredContent"] as? [String: Any])
        let projectPath = try #require(createStructured["path"] as? String)
        #expect(FileManager.default.fileExists(atPath: projectPath))

        // 2. Edit project with DiscDesignPlan
        let editPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 11,
            "method": "tools/call",
            "params": [
                "name": "edit_project",
                "arguments": [
                    "project_path": projectPath,
                    "plan": [
                        "summary": "Add top arc text",
                        "operations": [
                            [
                                "op": "addCurvedText",
                                "name": "Banner",
                                "text": "HEADLESS",
                                "radiusMm": 46,
                                "angleDeg": 90,
                            ]
                        ],
                    ],
                ],
            ],
        ]
        let editLine = String(decoding: try JSONSerialization.data(withJSONObject: editPayload), as: UTF8.self)
        let editResp = try decode(await server.handleLine(editLine))
        let editResult = try #require(editResp["result"] as? [String: Any])
        #expect(editResult["isError"] as? Bool == false)
        let editStructured = try #require(editResult["structuredContent"] as? [String: Any])
        #expect(editStructured["didChange"] as? Bool == true)

        // 3. Render optical diffraction preview (verifies images + structured telemetry)
        let renderPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 12,
            "method": "tools/call",
            "params": [
                "name": "render_preview",
                "arguments": [
                    "project_path": "MCP_TEST_DISC",
                    "panel_size": 256,
                ],
            ],
        ]
        let renderLine = String(decoding: try JSONSerialization.data(withJSONObject: renderPayload), as: UTF8.self)
        let renderResp = try decode(await server.handleLine(renderLine))
        let renderResult = try #require(renderResp["result"] as? [String: Any])
        #expect(renderResult["isError"] as? Bool == false)
        let contentItems = try #require(renderResult["content"] as? [[String: Any]])
        #expect(contentItems.filter { $0["type"] as? String == "image" }.count == 2)
        let renderStructured = try #require(renderResult["structuredContent"] as? [String: Any])
        #expect((renderStructured["opticalMultiAngleDataUrl"] as? String)?.hasPrefix("data:image/png;base64,") == true)

        // 4. Physical burn safety gate blocks unconfirmed physical writes
        let unsafeBurn: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 13,
            "method": "tools/call",
            "params": [
                "name": "burn_disc",
                "arguments": [
                    "project_path": projectPath,
                    "dry_run": false,
                ],
            ],
        ]
        let burnLine = String(decoding: try JSONSerialization.data(withJSONObject: unsafeBurn), as: UTF8.self)
        let burnResp = try decode(await server.handleLine(burnLine))
        let burnResult = try #require(burnResp["result"] as? [String: Any])
        #expect(burnResult["isError"] as? Bool == true)

        // 5. Export Wishbox HoloDisc gift manifest + preview PNG
        let giftDir = root.appending(path: "wishbox-export", directoryHint: .isDirectory)
        let exportPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 16,
            "method": "tools/call",
            "params": [
                "name": "export_wishbox_gift",
                "arguments": [
                    "project_path": projectPath,
                    "author_name": "Cosmo",
                    "author_kind": "human",
                    "note": "Burned in optical polycarbonate.",
                    "preset": "prismFoil",
                    "theme": "aurora",
                    "panel_size": 256,
                    "save_dir": giftDir.path,
                ],
            ],
        ]
        let exportLine = String(decoding: try JSONSerialization.data(withJSONObject: exportPayload), as: UTF8.self)
        let exportResp = try decode(await server.handleLine(exportLine))
        let exportResult = try #require(exportResp["result"] as? [String: Any])
        #expect(exportResult["isError"] as? Bool == false)
        let exportContent = try #require(exportResult["content"] as? [[String: Any]])
        #expect(exportContent.contains { $0["type"] as? String == "image" && $0["mimeType"] as? String == "image/png" })
        let exportStructured = try #require(exportResult["structuredContent"] as? [String: Any])
        let manifest = try #require(exportStructured["manifest"] as? [String: Any])
        #expect(manifest["format"] as? String == "hologift/0.2")
        #expect(manifest["kind"] as? String == "image")
        #expect(manifest["theme"] as? String == "aurora")
        #expect(manifest["note"] as? String == "Burned in optical polycarbonate.")
        let wrap = try #require(manifest["wrappingMaterial"] as? [String: Any])
        #expect(wrap["preset"] as? String == "prismFoil")
        #expect(wrap["package"] as? String == "holoDisc")
        #expect(FileManager.default.fileExists(atPath: giftDir.appending(path: "wishbox-gift.png").path))
        #expect(FileManager.default.fileExists(atPath: giftDir.appending(path: "wishbox-manifest.json").path))
    }

    @Test("1-Click MCP Installer merges JSON/TOML without disturbing existing servers and exports .mcpb")
    func oneClickInstallerJSONTOMLAndBundle() throws {
        let fakeHome = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-mcp-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let fakeBinary = fakeHome.appending(path: "holodisc-mcp")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: fakeBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        // Seed existing Claude Code JSON + Codex TOML with unrelated servers.
        let claudeURL = MCPClientTarget.claudeCode.configURL(homeDirectory: fakeHome)
        try Data(#"{"theme":"dark","mcpServers":{"other":{"command":"/bin/echo","args":[]}}}"#.utf8).write(to: claudeURL)

        let codexURL = MCPClientTarget.codex.configURL(homeDirectory: fakeHome)
        try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        model = "gpt-5"

        [mcp_servers.other]
        command = "/bin/echo"
        args = []
        """.utf8).write(to: codexURL)

        let installer = HoloDiscMCPInstaller(
            homeDirectory: fakeHome,
            applicationsDirectory: fakeHome.appending(path: "Applications", directoryHint: .isDirectory),
            executablePathOverride: fakeBinary.path
        )

        // Connect all detected (Claude Code & Codex CLI)
        let connected = try installer.connectAllDetected(readOnly: true)
        #expect(Set(connected) == Set([.claudeCode, .codex]))

        // Verify Claude JSON preserved "theme" and "other"
        let claudeData = try Data(contentsOf: claudeURL)
        let claudeObj = try #require(try JSONSerialization.jsonObject(with: claudeData) as? [String: Any])
        #expect(claudeObj["theme"] as? String == "dark")
        let claudeServers = try #require(claudeObj["mcpServers"] as? [String: Any])
        #expect(claudeServers["other"] != nil)
        let holoEntry = try #require(claudeServers["holodisc"] as? [String: Any])
        #expect(holoEntry["command"] as? String == fakeBinary.path)
        #expect(holoEntry["args"] as? [String] == ["--read-only"])

        // Verify Codex TOML preserved [mcp_servers.other] and added [mcp_servers.holodisc]
        let codexText = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(codexText.contains("[mcp_servers.other]"))
        #expect(codexText.contains("[mcp_servers.holodisc]"))
        #expect(codexText.contains("--read-only"))
        #expect(installer.status(for: .codex).isConnected)

        // Disconnect removes only holodisc
        try installer.disconnect(.claudeCode)
        try installer.disconnect(.codex)
        #expect(!installer.status(for: .claudeCode).isConnected)
        #expect(!installer.status(for: .codex).isConnected)
        let afterCodex = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(afterCodex.contains("[mcp_servers.other]"))
        #expect(!afterCodex.contains("[mcp_servers.holodisc]"))

        // Cursor deep link & .mcpb bundle export
        let deepLink = try #require(installer.cursorDeepLinkURL(readOnly: false))
        #expect(deepLink.scheme == "cursor")
        #expect(deepLink.absoluteString.contains("name=holodisc"))

        let bundleURL = fakeHome.appending(path: "HoloDisc.mcpb")
        try installer.exportMCPBundle(to: bundleURL)
        #expect(FileManager.default.fileExists(atPath: bundleURL.path))
    }

    @Test("MCP security guards enforce --read-only, path safety, overwrite checks, physical burn opt-in, and TOML hygiene")
    func securityGuardsAndTOMLHygiene() async throws {
        let (root, store) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }

        let server = HoloDiscMCPServer(configuration: .init(readOnly: false, allowPhysicalBurn: false, store: store))
        let roServer = HoloDiscMCPServer(configuration: .init(readOnly: true, allowPhysicalBurn: false, store: store))

        // Seed a project
        let createResp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"create_project","arguments":{"title":"SEC_TEST","template":"starter"}}}"#))
        let projectPath = try #require(((createResp["result"] as? [String: Any])?["structuredContent"] as? [String: Any])?["path"] as? String)

        // 1. Duplicate create_project without overwrite: true is refused
        let dupResp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"create_project","arguments":{"title":"SEC_TEST","template":"blank"}}}"#))
        #expect((dupResp["result"] as? [String: Any])?["isError"] as? Bool == true)

        // 2. render_preview with save_dir is blocked in --read-only mode
        let roSaveDir = root.appending(path: "ro-preview", directoryHint: .isDirectory).path
        let roPreviewPayload: [String: Any] = [
            "jsonrpc": "2.0", "id": 22, "method": "tools/call",
            "params": ["name": "render_preview", "arguments": ["project_path": projectPath, "save_dir": roSaveDir]],
        ]
        let roPreviewLine = String(decoding: try JSONSerialization.data(withJSONObject: roPreviewPayload), as: UTF8.self)
        let roPreviewResp = try decode(await roServer.handleLine(roPreviewLine))
        #expect((roPreviewResp["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(!FileManager.default.fileExists(atPath: roSaveDir))

        // export_wishbox_gift works without save_dir in --read-only, and blocks save_dir writes
        let roExportReadPayload: [String: Any] = [
            "jsonrpc": "2.0", "id": 220, "method": "tools/call",
            "params": ["name": "export_wishbox_gift", "arguments": ["project_path": projectPath, "panel_size": 256]],
        ]
        let roExportReadLine = String(decoding: try JSONSerialization.data(withJSONObject: roExportReadPayload), as: UTF8.self)
        let roExportReadResp = try decode(await roServer.handleLine(roExportReadLine))
        #expect((roExportReadResp["result"] as? [String: Any])?["isError"] as? Bool == false)

        let roGiftSaveDir = root.appending(path: "ro-gift-export", directoryHint: .isDirectory).path
        let roExportWritePayload: [String: Any] = [
            "jsonrpc": "2.0", "id": 221, "method": "tools/call",
            "params": ["name": "export_wishbox_gift", "arguments": ["project_path": projectPath, "panel_size": 256, "save_dir": roGiftSaveDir]],
        ]
        let roExportWriteLine = String(decoding: try JSONSerialization.data(withJSONObject: roExportWritePayload), as: UTF8.self)
        let roExportWriteResp = try decode(await roServer.handleLine(roExportWriteLine))
        #expect((roExportWriteResp["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(!FileManager.default.fileExists(atPath: roGiftSaveDir))

        // 3. export_iso rejects non-.iso paths and sensitive paths
        let badExtPayload: [String: Any] = [
            "jsonrpc": "2.0", "id": 23, "method": "tools/call",
            "params": ["name": "export_iso", "arguments": ["project_path": projectPath, "output_iso_path": root.appending(path: "pwn.zshrc").path]],
        ]
        let badExtResp = try decode(await server.handleLine(String(decoding: try JSONSerialization.data(withJSONObject: badExtPayload), as: UTF8.self)))
        #expect((badExtResp["result"] as? [String: Any])?["isError"] as? Bool == true)

        let sshPayload: [String: Any] = [
            "jsonrpc": "2.0", "id": 24, "method": "tools/call",
            "params": ["name": "export_iso", "arguments": ["project_path": projectPath, "output_iso_path": "~/.ssh/test.iso"]],
        ]
        let sshResp = try decode(await server.handleLine(String(decoding: try JSONSerialization.data(withJSONObject: sshPayload), as: UTF8.self)))
        #expect((sshResp["result"] as? [String: Any])?["isError"] as? Bool == true)

        // 4. Physical burn is blocked even with confirm_physical_burn: true unless allowPhysicalBurn is enabled
        let physPayload: [String: Any] = [
            "jsonrpc": "2.0", "id": 25, "method": "tools/call",
            "params": ["name": "burn_disc", "arguments": ["project_path": projectPath, "dry_run": false, "confirm_physical_burn": true]],
        ]
        let physResp = try decode(await server.handleLine(String(decoding: try JSONSerialization.data(withJSONObject: physPayload), as: UTF8.self)))
        #expect((physResp["result"] as? [String: Any])?["isError"] as? Bool == true)

        // 5. Installer preserves 0600 permissions, inline-commented TOML sections, and strips holodisc child sub-tables
        let fakeBinary = root.appending(path: "holodisc-mcp")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: fakeBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let codexURL = MCPClientTarget.codex.configURL(homeDirectory: root)
        try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        [mcp_servers.holodisc]
        command = "/old/holodisc-mcp"
        args = []

        [mcp_servers.holodisc.env]
        FOO = "bar"

        [mcp_servers.keep_me] # inline comment must stay intact
        command = "/bin/echo"
        args = []
        """.utf8).write(to: codexURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: codexURL.path)

        let installer = HoloDiscMCPInstaller(homeDirectory: root, executablePathOverride: fakeBinary.path)
        try installer.disconnect(.codex)
        let after = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(!after.contains("[mcp_servers.holodisc]"))
        #expect(!after.contains("[mcp_servers.holodisc.env]"))
        #expect(after.contains("[mcp_servers.keep_me] # inline comment must stay intact"))
        let mode = (try FileManager.default.attributesOfItem(atPath: codexURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
    }

    @Test("1-Click MCP Installer creates missing directories and brand-new JSON/TOML config files with 0600 permissions")
    func oneClickInstallerCreatesNewConfigFilesFromScratch() throws {
        let fakeHome = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-mcp-fresh-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let fakeBinary = fakeHome.appending(path: "holodisc-mcp")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: fakeBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let installer = HoloDiscMCPInstaller(
            homeDirectory: fakeHome,
            applicationsDirectory: fakeHome.appending(path: "Applications", directoryHint: .isDirectory),
            executablePathOverride: fakeBinary.path
        )

        for target in [MCPClientTarget.antigravity, .cursor, .claudeDesktop, .codex] {
            let url = target.configURL(homeDirectory: fakeHome)
            #expect(!FileManager.default.fileExists(atPath: url.path))

            try installer.connect(target, readOnly: false)
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(installer.status(for: target).isConnected)

            let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
            #expect(mode == 0o600)
        }
    }

    @Test("MCP resources/subscribe emits notifications/resources/updated when drive or spool status changes")
    func resourceSubscriptionsAndEvents() async throws {
        let (root, store) = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: root) }

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var lines: [String] = []
            func append(_ line: String) {
                lock.lock(); defer { lock.unlock() }
                lines.append(line)
            }
            func all() -> [String] {
                lock.lock(); defer { lock.unlock() }
                return lines
            }
        }

        struct StubDriveProvider: WishboxOpticalDriveProvider {
            let readiness: WishboxPrintSpooler.DriveReadiness
            func currentReadiness() async -> WishboxPrintSpooler.DriveReadiness { readiness }
            func physicalDriveForBurn() async -> OpticalDrive? { nil }
            func burn(writer: HybridISOWriter, drive: OpticalDrive, speed: BurnSpeed, simulatedMBs: Double?, onProgress: @escaping @Sendable (BurnProgress) async -> Void) async -> BurnProgress? { nil }
            func eject(drive: OpticalDrive) async {}
        }

        let collector = Collector()
        let stubProvider = StubDriveProvider(readiness: .init(
            driveAttached: true,
            driveName: "PIONEER BD-RW",
            mediaReady: true,
            mediaKind: "bdr25",
            mediaProfile: "BD-R SRM",
            mediaId: "CMCMAG BA5",
            freeBlocks: 12_219_392,
            notReadyReason: nil
        ))
        let server = HoloDiscMCPServer(configuration: .init(
            readOnly: true,
            store: store,
            driveProvider: stubProvider,
            onNotification: { collector.append($0) }
        ))

        // Subscribe to both live resources.
        _ = await server.handleLine(#"{"jsonrpc":"2.0","id":101,"method":"resources/subscribe","params":{"uri":"holodisc://drive/status"}}"#)
        _ = await server.handleLine(#"{"jsonrpc":"2.0","id":102,"method":"resources/subscribe","params":{"uri":"holodisc://spool/status"}}"#)

        // Calling drive_readiness populates state & fires notification.
        let readyResp = try decode(await server.handleLine(#"{"jsonrpc":"2.0","id":103,"method":"tools/call","params":{"name":"drive_readiness","arguments":{}}}"#))
        let readyStruct = try #require((readyResp["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        #expect(readyStruct["mediaReady"] as? Bool == true)
        #expect(readyStruct["mediaKind"] as? String == "bdr25")

        // Updating spool snapshot emits spool notification.
        await server.updateSpoolSnapshot(.init(
            online: true,
            printerName: "Studio Mini",
            driveAttached: true,
            driveName: "PIONEER BD-RW",
            mediaReady: false,
            mediaKind: "none",
            mediaProfile: nil,
            freeBlocks: nil,
            busy: true,
            scheduleEnabled: true,
            scheduleMinuteUTC: 420,
            pendingJobs: 1,
            activeJobId: "job-1",
            activeJobTitle: "Morning Star",
            activeStage: "Writing RUB clusters",
            activeProgress: 0.4,
            lastError: nil,
            updatedAt: Date()
        ))

        let notifiedURIs: [String] = try collector.all().compactMap { line in
            let obj = try decode(line)
            guard obj["method"] as? String == "notifications/resources/updated" else { return nil }
            return (obj["params"] as? [String: Any])?["uri"] as? String
        }
        #expect(notifiedURIs.contains("holodisc://drive/status"))
        #expect(notifiedURIs.contains("holodisc://spool/status"))

        // Unsubscribing stops further notifications for that URI.
        let beforeCount = collector.all().count
        _ = await server.handleLine(#"{"jsonrpc":"2.0","id":104,"method":"resources/unsubscribe","params":{"uri":"holodisc://spool/status"}}"#)
        await server.publishResourceUpdated(uri: "holodisc://spool/status")
        #expect(collector.all().count == beforeCount)
    }
}
