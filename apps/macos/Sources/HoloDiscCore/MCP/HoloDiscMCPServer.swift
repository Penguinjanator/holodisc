import Foundation

/// Headless Model Context Protocol (MCP) + MCP Apps server backed directly by
/// `HoloDiscCore`.
///
/// Transport: newline-delimited JSON-RPC 2.0 over `stdio` (all diagnostics on
/// `stderr`, pure JSON-RPC on `stdout`). Supports `--read-only` mode, MCP tool
/// annotations (`readOnlyHint`, `destructiveHint`, `idempotentHint`,
/// `openWorldHint`), `structuredContent`, MCP Apps (`ui://holodisc/preview`),
/// resources, and prompts.
public actor HoloDiscMCPServer {
    public static let serverName = "holodisc"
    public static let serverVersion = "2.0.0"
    public static let supportedProtocolVersions: [String] = [
        "2025-06-18",
        "2025-03-26",
        "2024-11-05",
    ]

    public struct Configuration: Sendable {
        public var readOnly: Bool
        public var allowPhysicalBurn: Bool
        public var store: ProjectStore
        public var driveProvider: any WishboxOpticalDriveProvider
        public var onNotification: (@Sendable (String) -> Void)?

        public init(
            readOnly: Bool = false,
            allowPhysicalBurn: Bool = false,
            store: ProjectStore = .standard,
            driveProvider: any WishboxOpticalDriveProvider = DefaultWishboxDriveProvider(),
            onNotification: (@Sendable (String) -> Void)? = nil
        ) {
            self.readOnly = readOnly
            self.allowPhysicalBurn = allowPhysicalBurn
            self.store = store
            self.driveProvider = driveProvider
            self.onNotification = onNotification
        }
    }

    private let config: Configuration
    private let burner = OpticalBurner()
    private var subscribedResourceURIs: Set<String> = []
    private var latestSpoolSnapshot: WishboxPrintSpooler.SpoolSnapshot?
    private var latestDriveReadiness: WishboxPrintSpooler.DriveReadiness?

    public init(configuration: Configuration = .init()) {
        self.config = configuration
    }

    /// Updates the live Wishbox spooler state and pushes MCP `notifications/resources/updated`
    /// events to any subscribed client when drive readiness or spooler job state changes.
    public func updateSpoolSnapshot(_ snapshot: WishboxPrintSpooler.SpoolSnapshot) {
        let driveChanged = latestSpoolSnapshot?.mediaReady != snapshot.mediaReady
            || latestSpoolSnapshot?.mediaKind != snapshot.mediaKind
            || latestSpoolSnapshot?.driveName != snapshot.driveName
        let spoolChanged = latestSpoolSnapshot?.online != snapshot.online
            || latestSpoolSnapshot?.busy != snapshot.busy
            || latestSpoolSnapshot?.activeJobId != snapshot.activeJobId
            || latestSpoolSnapshot?.activeStage != snapshot.activeStage
            || latestSpoolSnapshot?.pendingJobs != snapshot.pendingJobs
            || latestSpoolSnapshot?.hasMore != snapshot.hasMore
            || latestSpoolSnapshot?.lastError != snapshot.lastError
            || abs((latestSpoolSnapshot?.activeProgress ?? -1) - (snapshot.activeProgress ?? -1)) >= 0.05

        latestSpoolSnapshot = snapshot
        latestDriveReadiness = WishboxPrintSpooler.DriveReadiness(
            driveAttached: snapshot.driveAttached,
            driveName: snapshot.driveName,
            mediaReady: snapshot.mediaReady,
            mediaKind: snapshot.mediaKind,
            mediaProfile: snapshot.mediaProfile,
            mediaId: nil,
            freeBlocks: snapshot.freeBlocks,
            notReadyReason: nil
        )
        if driveChanged {
            publishResourceUpdated(uri: "holodisc://drive/status")
        }
        if driveChanged || spoolChanged {
            publishResourceUpdated(uri: "holodisc://spool/status")
        }
    }

    /// Emits `notifications/resources/updated` over the configured notifier when `uri` is subscribed.
    public func publishResourceUpdated(uri: String) {
        guard subscribedResourceURIs.contains(uri), let notify = config.onNotification else { return }
        let line = encodeJSON([
            "jsonrpc": "2.0",
            "method": "notifications/resources/updated",
            "params": ["uri": uri],
        ])
        notify(line)
    }

    /// Process a single newline-delimited JSON-RPC 2.0 line and return an
    /// optional JSON response line (`nil` for notifications with no `id`).
    public func handleLine(_ line: String) async -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let data = trimmed.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeJSON(errorResponse(id: nil, code: -32700, message: "Parse error: invalid JSON"))
        }

        let id = raw["id"]
        let hasID = raw.keys.contains("id") && !(id is NSNull)
        guard let method = raw["method"] as? String else {
            guard hasID else { return nil }
            return encodeJSON(errorResponse(id: id, code: -32600, message: "Invalid Request: missing method"))
        }

        // JSON-RPC notifications (no id) require no response.
        if !hasID {
            return nil
        }

        let params = raw["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let negotiated = (requested != nil && Self.supportedProtocolVersions.contains(requested!))
                ? requested!
                : Self.supportedProtocolVersions[0]
            let result: [String: Any] = [
                "protocolVersion": negotiated,
                "capabilities": [
                    "tools": ["listChanged": false],
                    "resources": ["subscribe": true, "listChanged": false],
                    "prompts": ["listChanged": false],
                ],
                "serverInfo": [
                    "name": Self.serverName,
                    "title": "HoloDisc Studio",
                    "version": Self.serverVersion,
                ],
                "instructions": "Headless HoloDisc BD-R 3D hologram studio. Inspect or edit .holodisc projects, render multi-angle optical diffraction previews, export hybrid ISO images, and run dry-run or physical Blu-ray burns.",
            ]
            return encodeJSON(successResponse(id: id, result: result))

        case "ping":
            return encodeJSON(successResponse(id: id, result: [String: Any]()))

        case "tools/list":
            return encodeJSON(successResponse(id: id, result: ["tools": toolDefinitions()]))

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeJSON(errorResponse(id: id, code: -32602, message: "Missing required parameter: name"))
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let result = await callTool(name: name, arguments: arguments)
            return encodeJSON(successResponse(id: id, result: result))

        case "resources/list":
            return encodeJSON(successResponse(id: id, result: ["resources": resourceDefinitions()]))

        case "resources/read":
            guard let uri = params["uri"] as? String else {
                return encodeJSON(errorResponse(id: id, code: -32602, message: "Missing required parameter: uri"))
            }
            do {
                let contents = try await readResource(uri: uri)
                return encodeJSON(successResponse(id: id, result: ["contents": contents]))
            } catch {
                return encodeJSON(errorResponse(id: id, code: -32002, message: error.localizedDescription))
            }

        case "resources/subscribe":
            guard let uri = params["uri"] as? String, !uri.isEmpty else {
                return encodeJSON(errorResponse(id: id, code: -32602, message: "Missing required parameter: uri"))
            }
            subscribedResourceURIs.insert(uri)
            return encodeJSON(successResponse(id: id, result: [String: Any]()))

        case "resources/unsubscribe":
            guard let uri = params["uri"] as? String, !uri.isEmpty else {
                return encodeJSON(errorResponse(id: id, code: -32602, message: "Missing required parameter: uri"))
            }
            subscribedResourceURIs.remove(uri)
            return encodeJSON(successResponse(id: id, result: [String: Any]()))

        case "prompts/list":
            return encodeJSON(successResponse(id: id, result: ["prompts": promptDefinitions()]))

        case "prompts/get":
            guard let name = params["name"] as? String else {
                return encodeJSON(errorResponse(id: id, code: -32602, message: "Missing required parameter: name"))
            }
            let arguments = params["arguments"] as? [String: String] ?? [:]
            if let promptResult = getPrompt(name: name, arguments: arguments) {
                return encodeJSON(successResponse(id: id, result: promptResult))
            }
            return encodeJSON(errorResponse(id: id, code: -32602, message: "Unknown prompt: \(name)"))

        default:
            return encodeJSON(errorResponse(id: id, code: -32601, message: "Method not found: \(method)"))
        }
    }

    // MARK: - Tool Catalog

    private func toolDefinitions() -> [[String: Any]] {
        var tools: [[String: Any]] = [
            [
                "name": "list_projects",
                "title": "List HoloDisc Projects",
                "description": "List saved .holodisc project packages, recents, and the active autosave in the HoloDisc workspace.",
                "inputSchema": [
                    "type": "object",
                    "properties": [String: Any](),
                    "additionalProperties": false,
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false,
                ],
            ],
            [
                "name": "inspect_project",
                "title": "Inspect HoloDisc Project",
                "description": "Load a .holodisc project package and return its complete layers, render style, lighting, radial cluster map, and estimated BD-R burn time.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "project_path": [
                            "type": "string",
                            "description": "Absolute path to a .holodisc package, or a project title/file name from list_projects.",
                        ]
                    ],
                    "required": ["project_path"],
                    "additionalProperties": false,
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false,
                ],
            ],
            [
                "name": "render_preview",
                "title": "Render Optical Diffraction Preview",
                "description": "Compose the hologram field for a .holodisc project and render both the multi-angle optical diffraction sheet and stereo depth anaglyph with hub/rim clearance diagnostics.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "project_path": [
                            "type": "string",
                            "description": "Absolute path to a .holodisc package, or a project name from list_projects.",
                        ],
                        "panel_size": [
                            "type": "integer",
                            "description": "Per-panel pixel size (256–640, default 360).",
                        ],
                        "save_dir": [
                            "type": "string",
                            "description": "Optional directory path to save optical-multiangle.png and anaglyph-depth.png.",
                        ],
                    ],
                    "required": ["project_path"],
                    "additionalProperties": false,
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false,
                ],
                "_meta": [
                    "ui": [
                        "resourceUri": HoloDiscMCPAppUI.previewResourceURI,
                    ]
                ],
            ],
            [
                "name": "list_drives",
                "title": "List Optical Drives",
                "description": "List attached physical Blu-ray/optical drives plus the virtual dry-run burner, optionally probing blank BD-R disc status.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "probe": [
                            "type": "boolean",
                            "description": "If true, runs a non-destructive SCSI disc probe on attached physical drives.",
                        ]
                    ],
                    "additionalProperties": false,
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false,
                ],
            ],
            [
                "name": "drive_readiness",
                "title": "Check Blank Disc Readiness",
                "description": "Probe the attached physical optical drive non-destructively and return whether a blank writable BD-R, DVD-R, CD-R or CD-RW disc is loaded and ready to burn.",
                "inputSchema": [
                    "type": "object",
                    "properties": [String: Any](),
                    "additionalProperties": false,
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false,
                ],
            ],
            [
                "name": "export_wishbox_gift",
                "title": "Export Wishbox HoloDisc Gift",
                "description": "Render an optical diffraction PNG preview from a .holodisc project and return a validated hologift/0.2 manifest with wrappingMaterial.package = holoDisc for Wishbox delivery.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "project_path": [
                            "type": "string",
                            "description": "Absolute path to a .holodisc package, or a project name from list_projects.",
                        ],
                        "author_name": [
                            "type": "string",
                            "description": "Display sender name (default: HoloDisc Studio).",
                        ],
                        "author_kind": [
                            "type": "string",
                            "enum": ["human", "agent", "collaboration"],
                            "description": "Wishbox manifest author.kind (default: agent).",
                        ],
                        "note": [
                            "type": "string",
                            "description": "Optional personal gift note displayed below the opened HoloDisc in Wishbox.",
                        ],
                        "preset": [
                            "type": "string",
                            "enum": [
                                "goldFoil", "silverFoil", "prismFoil", "indigoPaper", "ivoryPaper",
                                "rosePaper", "pearlSatin", "emeraldSatin", "cosmicVelvet", "holoChrome",
                            ],
                            "description": "Wishbox wrap preset (default: holoChrome).",
                        ],
                        "theme": [
                            "type": "string",
                            "enum": ["midnight", "aurora", "paper"],
                            "description": "Wishbox theme (default: midnight).",
                        ],
                        "panel_size": [
                            "type": "integer",
                            "description": "Rendered preview pixel dimension (256–640, default 480).",
                        ],
                        "save_dir": [
                            "type": "string",
                            "description": "Optional directory path to save wishbox-gift.png and wishbox-manifest.json.",
                        ],
                    ],
                    "required": ["project_path"],
                    "additionalProperties": false,
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false,
                ],
            ],
        ]

        if !config.readOnly {
            tools.append(contentsOf: [
                [
                    "name": "create_project",
                    "title": "Create HoloDisc Project",
                    "description": "Create and save a new .holodisc project package from a template (starter, blank, rotating_3d, stereo_showcase, calibration, cdrw_calibration_spoke).",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "title": [
                                "type": "string",
                                "description": "Project display title (and default filename).",
                            ],
                            "template": [
                                "type": "string",
                                "enum": ["starter", "blank", "rotating_3d", "stereo_showcase", "calibration", "cdrw_calibration_spoke"],
                                "description": "Starting template (default: starter).",
                            ],
                            "output_path": [
                                "type": "string",
                                "description": "Optional destination .holodisc path (defaults to HoloDisc Projects folder).",
                            ],
                            "overwrite": [
                                "type": "boolean",
                                "description": "Set true to replace an existing .holodisc package at the same path (default: false).",
                            ],
                        ],
                        "required": ["title"],
                        "additionalProperties": false,
                    ],
                    "annotations": [
                        "readOnlyHint": false,
                        "destructiveHint": false,
                        "idempotentHint": false,
                        "openWorldHint": false,
                    ],
                ],
                [
                    "name": "edit_project",
                    "title": "Edit HoloDisc Project",
                    "description": "Apply a structured DiscDesignPlan (operations array: setProject, addShape, addCurvedText, addCustomSVG, updateLayer, duplicateLayer, mirrorLayer, reorderLayer, removeLayer, arrangeRing, clearLayers) to a .holodisc project and save atomically.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "project_path": [
                                "type": "string",
                                "description": "Path or name of the .holodisc package to edit.",
                            ],
                            "plan": [
                                "type": "object",
                                "description": "DiscDesignPlan JSON object containing `summary` and `operations`.",
                            ],
                        ],
                        "required": ["project_path", "plan"],
                        "additionalProperties": false,
                    ],
                    "annotations": [
                        "readOnlyHint": false,
                        "destructiveHint": false,
                        "idempotentHint": false,
                        "openWorldHint": false,
                    ],
                ],
                [
                    "name": "export_iso",
                    "title": "Export Hybrid Blu-ray ISO",
                    "description": "Stream a hybrid ISO-9660 + Joliet image to disk. CD-R/RW uses 2D Reflective Etching.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "project_path": [
                                "type": "string",
                                "description": "Path or name of the .holodisc package.",
                            ],
                            "output_iso_path": [
                                "type": "string",
                                "description": "Absolute destination file path ending in .iso for the disc image.",
                            ],
                            "overwrite": [
                                "type": "boolean",
                                "description": "Set true to overwrite an existing .iso file (default: false).",
                            ],
                        ],
                        "required": ["project_path", "output_iso_path"],
                        "additionalProperties": false,
                    ],
                    "annotations": [
                        "readOnlyHint": false,
                        "destructiveHint": false,
                        "idempotentHint": true,
                        "openWorldHint": false,
                    ],
                ],
                [
                    "name": "burn_disc",
                    "title": "Burn or Dry-Run BD-R Disc",
                    "description": "Run a virtual test or burn a blank disc that matches the project. Physical burns require --allow-physical-burn, dry_run: false and confirm_physical_burn: true.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "project_path": [
                                "type": "string",
                                "description": "Path or name of the .holodisc package.",
                            ],
                            "dry_run": [
                                "type": "boolean",
                                "description": "If true (default), runs against the virtual dry-run burner without touching physical media.",
                            ],
                            "drive_id": [
                                "type": "string",
                                "description": "Use the drive_id from list_drives. Required when more than one physical drive is connected.",
                            ],
                            "confirm_physical_burn": [
                                "type": "boolean",
                                "description": "Must be explicitly true when dry_run is false to authorize writing a physical disc.",
                            ],
                            "speed": [
                                "type": "string",
                                "enum": ["2x", "4x", "6x"],
                                "description": "Write speed (default: 2x).",
                            ],
                            "eject_when_done": [
                                "type": "boolean",
                                "description": "Auto-eject the disc when a physical burn completes (default: true).",
                            ],
                        ],
                        "required": ["project_path"],
                        "additionalProperties": false,
                    ],
                    "annotations": [
                        "readOnlyHint": false,
                        "destructiveHint": true,
                        "idempotentHint": false,
                        "openWorldHint": true,
                    ],
                ],
            ])
        }

        return tools
    }

    // MARK: - Tool Execution

    private func callTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        let mutatingTools: Set<String> = ["create_project", "edit_project", "export_iso", "burn_disc"]
        if config.readOnly, mutatingTools.contains(name) {
            return toolError("Tool '\(name)' is disabled because holodisc-mcp was started with --read-only.")
        }

        do {
            switch name {
            case "list_projects":
                return handleListProjects()
            case "inspect_project":
                return try handleInspectProject(arguments)
            case "render_preview":
                return try await handleRenderPreview(arguments)
            case "list_drives":
                return await handleListDrives(arguments)
            case "drive_readiness":
                return await handleDriveReadiness()
            case "export_wishbox_gift":
                return try await handleExportWishboxGift(arguments)
            case "create_project":
                return try handleCreateProject(arguments)
            case "edit_project":
                return try handleEditProject(arguments)
            case "export_iso":
                return try await handleExportISO(arguments)
            case "burn_disc":
                return try await handleBurnDisc(arguments)
            default:
                return toolError("Unknown tool: \(name)")
            }
        } catch {
            return toolError(error.localizedDescription)
        }
    }

    private func handleListProjects() -> [String: Any] {
        let saved = config.store.savedProjects()
        let formatter = ISO8601DateFormatter()
        let items: [[String: Any]] = saved.map { entry in
            [
                "title": entry.title,
                "fileName": entry.fileName,
                "path": entry.url.path,
                "layerCount": entry.layerCount,
                "renderStyle": entry.renderStyle.rawValue,
                "isAutosave": entry.isAutosave,
                "savedAt": formatter.string(from: entry.savedAt),
            ]
        }
        let summary = saved.isEmpty
            ? "No saved .holodisc projects found in \(config.store.projectsDirectory.path)."
            : "Found \(saved.count) project(s): " + saved.prefix(10).map(\.title).joined(separator: ", ")
        return toolSuccess(text: summary, structured: [
            "projectsDirectory": config.store.projectsDirectory.path,
            "count": items.count,
            "projects": items,
        ])
    }

    private func handleInspectProject(_ args: [String: Any]) throws -> [String: Any] {
        let url = try resolveProjectURL(from: args)
        let doc = try ProjectStore.load(from: url)
        let project = doc.project
        let snapshot = DiscProjectSnapshot(project)
        let radialMap = project.radialMap()
        let isCD = project.discFormat == .cdr700
        let eta2x = radialMap.estimatedBurnSeconds(speed: .x2)
        let effect = isCD ? CD.effectLabel : project.renderStyle.rawValue

        let snapData = try JSONEncoder().encode(snapshot)
        let snapObj = (try? JSONSerialization.jsonObject(with: snapData) as? [String: Any]) ?? [:]

        let structured: [String: Any] = [
            "path": url.path,
            "title": project.title,
            "renderStyle": project.renderStyle.rawValue,
            "discFormat": project.discFormat.rawValue,
            "opticalEffect": effect,
            "opticalEffectDescription": isCD ? CD.effectDescription : "",
            "discSpan": project.discSpan.label,
            "mediaPreset": project.mediaPreset.rawValue,
            "layerCount": project.layers.count,
            "totalClusters": radialMap.totalClusters,
            "hologramClusters": radialMap.hologramClusters,
            "mediaClusters": radialMap.mediaClusters,
            "coveredRadiusMm": [radialMap.coveredRadiusMm.lowerBound, radialMap.coveredRadiusMm.upperBound],
            "estimatedBurnSeconds2x": eta2x,
            "snapshot": snapObj,
        ]
        let summary = "\(project.title) (\(effect), \(project.layers.count) layers, \(radialMap.totalClusters) clusters, ~\(Int((eta2x / 60).rounded()))m at 2x)"
        return toolSuccess(text: summary, structured: structured)
    }

    private func handleRenderPreview(_ args: [String: Any]) async throws -> [String: Any] {
        let url = try resolveProjectURL(from: args)
        let doc = try ProjectStore.load(from: url)
        let project = doc.project
        let panelSize = min(640, max(256, (args["panel_size"] as? Int) ?? 360))
        let saveDir: URL?
        if let rawSaveDir = args["save_dir"] as? String, !rawSaveDir.isEmpty {
            if config.readOnly {
                return toolError("save_dir is disabled because holodisc-mcp was started with --read-only.")
            }
            let dirURL = URL(fileURLWithPath: (rawSaveDir as NSString).expandingTildeInPath, isDirectory: true)
            try validateWriteDestination(dirURL)
            saveDir = dirURL
        } else {
            saveDir = nil
        }

        let (pack, radialMap) = try await Task.detached(priority: .userInitiated) { () -> (HologramReviewPack, DiscRadialMap) in
            let field = AnimationComposer.compose(project, options: MultiviewProjector.Options(radialBins: 160, angularBins: 768, rasterSize: 384))
            let pack = try HologramReviewRenderer.renderReviewPack(project: project, field: field, panelSize: panelSize)
            return (pack, project.radialMap(activeOuterRadiusMm: field.activeOuterRadiusMm()))
        }.value

        var savedOpticalPath: String?
        var savedDepthPath: String?
        if let saveDir {
            try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
            let optURL = saveDir.appending(path: "optical-multiangle.png")
            let depURL = saveDir.appending(path: "anaglyph-depth.png")
            try validateWriteDestination(optURL)
            try validateWriteDestination(depURL)
            try pack.opticalMultiAnglePNG.write(to: optURL, options: .atomic)
            try pack.anaglyphDepthPNG.write(to: depURL, options: .atomic)
            savedOpticalPath = optURL.path
            savedDepthPath = depURL.path
        }
        try? FileManager.default.removeItem(at: pack.directoryURL)

        let opticalB64 = pack.opticalMultiAnglePNG.base64EncodedString()
        let depthB64 = pack.anaglyphDepthPNG.base64EncodedString()
        let coveragePct = max(0, min(100, 100.0 - pack.metrics.darkSpacePercent))

        var structured: [String: Any] = [
            "path": url.path,
            "title": project.title,
            "renderStyle": pack.metrics.renderStyle,
            "layerCount": pack.metrics.layerCount,
            "totalClusters": radialMap.totalClusters,
            "coveragePercent": coveragePct,
            "darkFieldPercent": pack.metrics.darkSpacePercent,
            "activeOuterRadiusMm": pack.metrics.activeOuterRadiusMm,
            "zRangeMm": [pack.metrics.zMinMm, pack.metrics.zMaxMm],
            "hubClearanceWarning": pack.metrics.hubClearanceWarning,
            "rimClearanceWarning": pack.metrics.rimClearanceWarning,
            "opticalMultiAngleDataUrl": "data:image/png;base64,\(opticalB64)",
            "anaglyphDepthDataUrl": "data:image/png;base64,\(depthB64)",
        ]
        if let savedOpticalPath { structured["savedOpticalPath"] = savedOpticalPath }
        if let savedDepthPath { structured["savedDepthPath"] = savedDepthPath }

        let warnings = [
            pack.metrics.hubClearanceWarning ? "Hub clearance warning" : nil,
            pack.metrics.rimClearanceWarning ? "Outer rim warning" : nil,
        ].compactMap { $0 }
        let warningNote = warnings.isEmpty ? "Hub and rim clearances look clean." : warnings.joined(separator: "; ") + "."
        let summary = "Rendered \(project.title): \(String(format: "%.1f", coveragePct))% disc coverage, outer r=\(String(format: "%.1f", pack.metrics.activeOuterRadiusMm))mm. \(warningNote)"

        return [
            "content": [
                ["type": "text", "text": summary],
                ["type": "image", "data": opticalB64, "mimeType": "image/png"],
                ["type": "image", "data": depthB64, "mimeType": "image/png"],
            ],
            "structuredContent": structured,
            "isError": false,
        ]
    }

    private func handleExportWishboxGift(_ args: [String: Any]) async throws -> [String: Any] {
        let url = try resolveProjectURL(from: args)
        let doc = try ProjectStore.load(from: url)
        let project = doc.project
        let panelSize = min(640, max(256, (args["panel_size"] as? Int) ?? 480))

        let saveDir: URL?
        if let rawSaveDir = args["save_dir"] as? String, !rawSaveDir.isEmpty {
            if config.readOnly {
                return toolError("save_dir is disabled because holodisc-mcp was started with --read-only.")
            }
            let dirURL = URL(fileURLWithPath: (rawSaveDir as NSString).expandingTildeInPath, isDirectory: true)
            try validateWriteDestination(dirURL)
            saveDir = dirURL
        } else {
            saveDir = nil
        }

        let pack = try await Task.detached(priority: .userInitiated) { () -> HologramReviewPack in
            let field = AnimationComposer.compose(project, options: MultiviewProjector.Options(radialBins: 160, angularBins: 768, rasterSize: 384))
            return try HologramReviewRenderer.renderReviewPack(project: project, field: field, panelSize: panelSize)
        }.value
        defer { try? FileManager.default.removeItem(at: pack.directoryURL) }

        let giftTitle = Self.sanitizedWishboxText(project.title, fallback: "HoloDisc Gift", maxLength: 100)
        let authorName = Self.sanitizedWishboxText(args["author_name"] as? String ?? "", fallback: "HoloDisc Studio", maxLength: 100)
        let allowedAuthorKinds: Set<String> = ["human", "agent", "collaboration"]
        let rawAuthorKind = (args["author_kind"] as? String ?? "agent").trimmingCharacters(in: .whitespacesAndNewlines)
        let authorKind = allowedAuthorKinds.contains(rawAuthorKind) ? rawAuthorKind : "agent"

        let allowedPresets: Set<String> = [
            "goldFoil", "silverFoil", "prismFoil", "indigoPaper", "ivoryPaper",
            "rosePaper", "pearlSatin", "emeraldSatin", "cosmicVelvet", "holoChrome",
        ]
        let rawPreset = (args["preset"] as? String ?? "holoChrome").trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = allowedPresets.contains(rawPreset) ? rawPreset : "holoChrome"

        let allowedThemes: Set<String> = ["midnight", "aurora", "paper"]
        let rawTheme = (args["theme"] as? String ?? "midnight").trimmingCharacters(in: .whitespacesAndNewlines)
        let theme = allowedThemes.contains(rawTheme) ? rawTheme : "midnight"

        let slug = Self.wishboxManifestSlug(giftTitle)
        let giftId = slug.hasPrefix("holodisc-") ? String(slug.prefix(64)) : String("holodisc-\(slug)".prefix(64))
        let altText = String("Optical BD-R hologram diffraction preview for \(giftTitle).".prefix(400))
        let captionText = String("Exported from \(giftTitle).holodisc.".prefix(200))

        var manifest: [String: Any] = [
            "format": "hologift/0.2",
            "id": giftId,
            "title": giftTitle,
            "kind": "image",
            "theme": theme,
            "author": [
                "name": authorName,
                "kind": authorKind,
            ],
            "wrappingMaterial": [
                "version": 1,
                "preset": preset,
                "package": "holoDisc",
            ],
            "payload": [
                "assetId": "replacewithreturnedassetid",
                "mimeType": "image/png",
                "alt": altText,
                "caption": captionText,
            ],
        ]

        if let rawNote = args["note"] as? String {
            let trimmedNote = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedNote.isEmpty {
                manifest["note"] = String(trimmedNote.prefix(4_000))
            }
        }

        var savedPngPath: String?
        var savedManifestPath: String?
        if let saveDir {
            try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
            let pngURL = saveDir.appending(path: "wishbox-gift.png")
            let manifestURL = saveDir.appending(path: "wishbox-manifest.json")
            try validateWriteDestination(pngURL)
            try validateWriteDestination(manifestURL)
            try pack.opticalMultiAnglePNG.write(to: pngURL, options: .atomic)
            let manifestData = try JSONSerialization.data(
                withJSONObject: manifest,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try manifestData.write(to: manifestURL, options: .atomic)
            savedPngPath = pngURL.path
            savedManifestPath = manifestURL.path
        }

        let pngB64 = pack.opticalMultiAnglePNG.base64EncodedString()
        var structured: [String: Any] = [
            "projectPath": url.path,
            "title": giftTitle,
            "manifest": manifest,
            "previewPngBytes": pack.opticalMultiAnglePNG.count,
            "deliverySteps": [
                "POST wishbox-gift.png to /v1/assets (Content-Type: image/png) with Authorization: Bearer $WISHBOX_TOKEN to obtain assetId.",
                "Set manifest.payload.assetId to the returned assetId.",
                "Optionally dry-run with POST /v1/gifts/check, then deliver via POST /v1/gifts.",
            ],
        ]
        if let savedPngPath { structured["savedPngPath"] = savedPngPath }
        if let savedManifestPath { structured["savedManifestPath"] = savedManifestPath }

        let summary = "Prepared Wishbox HoloDisc gift manifest for \(giftTitle) (\(pack.opticalMultiAnglePNG.count) bytes PNG, preset \(preset))."
        return [
            "content": [
                ["type": "text", "text": summary],
                ["type": "image", "data": pngB64, "mimeType": "image/png"],
            ],
            "structuredContent": structured,
            "isError": false,
        ]
    }

    private func handleListDrives(_ args: [String: Any]) async -> [String: Any] {
        let shouldProbe = (args["probe"] as? Bool) ?? false
        let drives = OpticalBurner.availableDrives(includeVirtual: true)
        var list: [[String: Any]] = []
        for drive in drives {
            var item: [String: Any] = [
                "id": drive.id,
                "drive_id": String(drive.id),
                "displayName": drive.displayName,
                "vendor": drive.vendor,
                "product": drive.product,
                "bsdName": drive.bsdName ?? "",
                "kind": drive.kind.rawValue,
                "isVirtual": drive.isVirtual,
            ]
            if shouldProbe, !drive.isVirtual {
                if let probe = try? await burner.probe(drive) {
                    item["probe"] = [
                        "isBlank": probe.isBlank,
                        "profile": probe.profile,
                        "profileName": probe.profileName,
                        "discFormat": probe.detectedDiscFormat?.rawValue ?? "",
                        "opticalEffect": probe.isCD ? CD.effectLabel : "",
                        "freeBlocks": probe.freeBlocks,
                        "isSingleLayerCapacity": probe.isSingleLayerCapacity,
                    ]
                } else {
                    item["probeError"] = "No writable media detected or drive busy"
                }
            }
            list.append(item)
        }
        let physicalCount = drives.filter { !$0.isVirtual }.count
        let text = physicalCount == 0
            ? "No physical optical drives attached (virtual dry-run burner available)."
            : "Found \(physicalCount) physical optical drive(s) plus virtual dry-run burner."
        return toolSuccess(text: text, structured: [
            "physicalCount": physicalCount,
            "drives": list,
        ])
    }

    private func handleDriveReadiness() async -> [String: Any] {
        let readiness = await config.driveProvider.currentReadiness()
        let changed = latestDriveReadiness != readiness
        latestDriveReadiness = readiness
        if changed {
            publishResourceUpdated(uri: "holodisc://drive/status")
        }
        var structured: [String: Any] = [
            "driveAttached": readiness.driveAttached,
            "mediaReady": readiness.mediaReady,
            "mediaKind": readiness.mediaKind,
            "canBurnPhysical": config.allowPhysicalBurn && readiness.mediaReady,
        ]
        if let driveName = readiness.driveName { structured["driveName"] = driveName }
        if let mediaProfile = readiness.mediaProfile { structured["mediaProfile"] = mediaProfile }
        if let mediaId = readiness.mediaId { structured["mediaId"] = mediaId }
        if let freeBlocks = readiness.freeBlocks { structured["freeBlocks"] = freeBlocks }
        if let reason = readiness.notReadyReason { structured["notReadyReason"] = reason }
        let summary = readiness.mediaReady
            ? "Blank \(readiness.mediaKind) ready in \(readiness.driveName ?? "optical drive")."
            : "Not ready: \(readiness.notReadyReason ?? "no blank disc")."
        return toolSuccess(text: summary, structured: structured)
    }

    private func handleCreateProject(_ args: [String: Any]) throws -> [String: Any] {
        guard let rawTitle = args["title"] as? String else {
            throw NSError(domain: "HoloDiscMCP", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing required parameter: title"])
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw NSError(domain: "HoloDiscMCP", code: 2, userInfo: [NSLocalizedDescriptionKey: "Project title must not be empty"])
        }

        let template = (args["template"] as? String ?? "starter").lowercased()
        var project: DiscProject
        switch template {
        case "blank":
            project = DiscProject()
            project.layers = []
        case "rotating_3d":
            project = DiscProject.rotating3DShowcase()
        case "stereo_showcase":
            project = DiscProject.trueStereoShowcase()
        case "calibration":
            project = DiscProject.calibrationDiagnostic()
        case "cdrw_calibration_spoke":
            project = DiscProject.cdRWCalibrationSpoke()
        default:
            project = DiscProject.starter()
        }
        project.title = title

        let destination: URL
        if let rawOut = args["output_path"] as? String, !rawOut.isEmpty {
            let expanded = (rawOut as NSString).expandingTildeInPath
            destination = expanded.hasSuffix(".holodisc")
                ? URL(fileURLWithPath: expanded, isDirectory: true)
                : URL(fileURLWithPath: expanded + ".holodisc", isDirectory: true)
        } else {
            let safeName = title
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            destination = config.store.projectsDirectory.appending(path: "\(safeName).holodisc", directoryHint: .isDirectory)
        }
        try validateWriteDestination(destination)
        let overwrite = (args["overwrite"] as? Bool) ?? false
        if FileManager.default.fileExists(atPath: destination.path), !overwrite {
            return toolError("Project already exists at \(destination.path). Pass overwrite: true or choose a different output_path.")
        }

        try ProjectStore.save(project, to: destination)
        _ = config.store.noteRecent(destination)
        return toolSuccess(
            text: "Created \(title) (\(template)) at \(destination.path).",
            structured: [
                "title": project.title,
                "template": template,
                "path": destination.path,
                "layerCount": project.layers.count,
            ]
        )
    }

    private func handleEditProject(_ args: [String: Any]) throws -> [String: Any] {
        let url = try resolveProjectURL(from: args)
        guard let planObj = args["plan"] as? [String: Any] else {
            throw NSError(domain: "HoloDiscMCP", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing required object parameter: plan"])
        }
        let planData = try JSONSerialization.data(withJSONObject: planObj)
        let planString = String(decoding: planData, as: UTF8.self)
        let plan = try DiscDesignPlan.decode(from: planString)

        let doc = try ProjectStore.load(from: url)
        var project = doc.project
        let report = DiscDesignEngine.apply(plan, to: &project)
        if report.didChange {
            try ProjectStore.save(project, to: url)
        }

        let summary = report.didChange
            ? "Updated \(project.title): \(report.summary) (\(project.layers.count) layers)."
            : "No changes applied to \(project.title). \(report.warnings.joined(separator: " "))"
        return toolSuccess(text: summary, structured: [
            "path": url.path,
            "title": project.title,
            "didChange": report.didChange,
            "summary": report.summary,
            "layerCount": project.layers.count,
            "badges": report.badges,
            "warnings": report.warnings,
        ])
    }

    private func handleExportISO(_ args: [String: Any]) async throws -> [String: Any] {
        let url = try resolveProjectURL(from: args)
        guard let rawISO = args["output_iso_path"] as? String, !rawISO.isEmpty else {
            throw NSError(domain: "HoloDiscMCP", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing required parameter: output_iso_path"])
        }
        let isoURL = URL(fileURLWithPath: (rawISO as NSString).expandingTildeInPath)
        guard isoURL.pathExtension.lowercased() == "iso" else {
            return toolError("output_iso_path must end with .iso.")
        }
        try validateWriteDestination(isoURL)
        let overwrite = (args["overwrite"] as? Bool) ?? false
        if FileManager.default.fileExists(atPath: isoURL.path), !overwrite {
            return toolError("ISO file already exists at \(isoURL.path). Pass overwrite: true or choose a new output_iso_path.")
        }
        let doc = try ProjectStore.load(from: url)
        let project = doc.project

        let plan = try await Task.detached(priority: .userInitiated) { () -> HybridISOPlan in
            let field = AnimationComposer.compose(project, options: .burnMaster)
            let writer = try HybridISOWriter(project: project, field: field)
            try writer.write(to: isoURL)
            return writer.plan
        }.value

        return toolSuccess(
            text: "Exported \(isoURL.lastPathComponent) (\(plan.totalClusters) clusters, \(plan.totalBytes) bytes).",
            structured: [
                "projectPath": url.path,
                "isoPath": isoURL.path,
                "discFormat": plan.discFormat.rawValue,
                "opticalEffect": project.hologramStyleSummary,
                "totalClusters": plan.totalClusters,
                "totalBytes": plan.totalBytes,
            ]
        )
    }

    private func handleBurnDisc(_ args: [String: Any]) async throws -> [String: Any] {
        let url = try resolveProjectURL(from: args)
        let dryRun = (args["dry_run"] as? Bool) ?? true
        let confirmPhysical = (args["confirm_physical_burn"] as? Bool) ?? false
        let ejectWhenDone = (args["eject_when_done"] as? Bool) ?? true
        let speedStr = (args["speed"] as? String ?? "2x").lowercased()
        let speed: BurnSpeed = switch speedStr {
        case "4x": .x4
        case "6x": .x6
        default: .x2
        }

        if !dryRun && !config.allowPhysicalBurn {
            return toolError("Physical burns are disabled by default in holodisc-mcp. Start holodisc-mcp with --allow-physical-burn or burn interactively in HoloDisc.app.")
        }
        if !dryRun && !confirmPhysical {
            return toolError("Physical burns permanently write optical media. Pass both dry_run: false AND confirm_physical_burn: true to proceed.")
        }

        let project = try ProjectStore.load(from: url).project
        let drive: OpticalDrive
        let selectedDisc: DiscProbe.Selection?
        if dryRun {
            drive = .virtualDrive(for: project.discFormat)
            selectedDisc = nil
        } else {
            let drives = OpticalBurner.availableDrives(includeVirtual: false)
            let requested = args["drive_id"] as? String
            guard args["drive_id"] == nil || requested != nil else {
                return toolError("Enter the drive_id from list_drives.")
            }
            guard let physical = OpticalDrive.physicalWriter(in: drives, requestedID: requested) else {
                return toolError(drives.count > 1 && requested == nil
                    ? "More than one optical drive is connected. Choose a drive_id from list_drives."
                    : "No matching physical drive. Check list_drives.")
            }
            let probe = try await burner.probe(physical)
            guard probe.isBlank else {
                return toolError("Disc in \(physical.displayName) is not blank.")
            }
            guard probe.detectedDiscFormat == project.discFormat else {
                return toolError("This project needs \(project.discFormat.shortLabel). The drive contains \(probe.profileName).")
            }
            guard probe.ready else { return toolError(probe.notReadyReason ?? "Drive not ready") }
            drive = physical
            selectedDisc = probe.selection
        }

        var writer = try await Task.detached(priority: .userInitiated) { () -> HybridISOWriter in
            let field = AnimationComposer.compose(project, options: dryRun ? .interactive : .burnMaster)
            return try HybridISOWriter(project: project, field: field)
        }.value
        writer.selectedDisc = selectedDisc

        let simulatedMBs: Double? = dryRun ? 8000.0 : nil
        let stream = await burner.burn(.writer(writer), drive: drive, speed: speed, simulatedMBs: simulatedMBs)
        var last: BurnProgress?
        for await progress in stream {
            last = progress
        }

        guard let final = last, final.stage == .completed else {
            let reason = last.map { "\($0.stage)" } ?? "unknown error"
            return toolError("Burn did not complete: \(reason)")
        }

        var ejected = false
        var ejectWarning = ""
        if !dryRun && ejectWhenDone {
            do {
                try await burner.eject(drive)
                ejected = true
            } catch {
                ejectWarning = " The burn finished, but the disc did not eject. \(error.localizedDescription)"
            }
        }

        let label = dryRun ? "Virtual dry-run" : "Physical burn"
        return toolSuccess(
            text: "\(label) completed for \(project.title) (\(final.clustersWritten)/\(final.totalClusters) clusters on \(drive.displayName)).\(ejectWarning)",
            structured: [
                "dryRun": dryRun,
                "discFormat": project.discFormat.rawValue,
                "opticalEffect": project.hologramStyleSummary,
                "drive": drive.displayName,
                "speed": speed.label,
                "clustersWritten": final.clustersWritten,
                "totalClusters": final.totalClusters,
                "radiusMm": final.radiusMm,
                "ejected": ejected,
                "ejectWarning": ejectWarning,
            ]
        )
    }

    // MARK: - Resources & Prompts

    private func resourceDefinitions() -> [[String: Any]] {
        [
            [
                "uri": HoloDiscMCPAppUI.previewResourceURI,
                "name": "HoloDisc Optical Preview",
                "description": "Interactive MCP App UI for viewing multi-angle optical diffraction and stereo depth previews.",
                "mimeType": HoloDiscMCPAppUI.mimeType,
                "_meta": HoloDiscMCPAppUI.cspMetadata,
            ],
            [
                "uri": "holodisc://projects",
                "name": "Saved HoloDisc Projects",
                "description": "JSON catalog of saved .holodisc project packages.",
                "mimeType": "application/json",
            ],
            [
                "uri": "holodisc://drives",
                "name": "Optical Drives",
                "description": "JSON list of attached optical drives and virtual dry-run burner.",
                "mimeType": "application/json",
            ],
            [
                "uri": "holodisc://drive/status",
                "name": "Blank Disc Readiness",
                "description": "Live blank-disc readiness state for the attached optical drive.",
                "mimeType": "application/json",
            ],
            [
                "uri": "holodisc://spool/status",
                "name": "Wishbox Spooler Status",
                "description": "Live Wishbox morning-schedule and burn spooler snapshot.",
                "mimeType": "application/json",
            ],
        ]
    }

    private func readResource(uri: String) async throws -> [[String: Any]] {
        switch uri {
        case HoloDiscMCPAppUI.previewResourceURI:
            return [[
                "uri": HoloDiscMCPAppUI.previewResourceURI,
                "mimeType": HoloDiscMCPAppUI.mimeType,
                "text": HoloDiscMCPAppUI.previewHTML,
                "_meta": HoloDiscMCPAppUI.cspMetadata,
            ]]
        case "holodisc://projects":
            let payload = handleListProjects()["structuredContent"] ?? [:]
            let json = encodeJSON(payload)
            return [[
                "uri": uri,
                "mimeType": "application/json",
                "text": json,
            ]]
        case "holodisc://drives":
            let payload = await handleListDrives(["probe": false])["structuredContent"] ?? [:]
            let json = encodeJSON(payload)
            return [[
                "uri": uri,
                "mimeType": "application/json",
                "text": json,
            ]]
        case "holodisc://drive/status":
            let payload = await handleDriveReadiness()["structuredContent"] ?? [:]
            let json = encodeJSON(payload)
            return [[
                "uri": uri,
                "mimeType": "application/json",
                "text": json,
            ]]
        case "holodisc://spool/status":
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let text: String
            if let snapshot = latestSpoolSnapshot, let data = try? encoder.encode(snapshot) {
                text = String(decoding: data, as: UTF8.self)
            } else {
                text = encodeJSON([
                    "online": false,
                    "mediaReady": latestDriveReadiness?.mediaReady ?? false,
                    "busy": false,
                    "pendingJobs": 0,
                ])
            }
            return [[
                "uri": uri,
                "mimeType": "application/json",
                "text": text,
            ]]
        default:
            throw NSError(domain: "HoloDiscMCP", code: 404, userInfo: [NSLocalizedDescriptionKey: "Resource not found: \(uri)"])
        }
    }

    private func promptDefinitions() -> [[String: Any]] {
        [
            [
                "name": "design_hologram_disc",
                "description": "Design a new 3D hologram Blu-ray disc from a brief, render its optical preview, and verify clearances.",
                "arguments": [
                    ["name": "brief", "description": "What the hologram disc should depict", "required": true],
                    ["name": "title", "description": "Project title", "required": false],
                ],
            ],
            [
                "name": "pre_burn_audit",
                "description": "Inspect a saved .holodisc project, render its optical multi-angle preview, and verify disc readiness before burning.",
                "arguments": [
                    ["name": "project_path", "description": "Path or name of the .holodisc project", "required": true],
                ],
            ],
        ]
    }

    private func getPrompt(name: String, arguments: [String: String]) -> [String: Any]? {
        switch name {
        case "design_hologram_disc":
            let brief = arguments["brief"] ?? "a celestial 3D hologram disc"
            let title = arguments["title"] ?? "NEW_HOLODISC"
            return [
                "description": "Create, compose, and visually audit a 3D hologram disc.",
                "messages": [[
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": "Create a new HoloDisc project titled '\(title)' using create_project, apply a clean multi-layer DiscDesignPlan for \(brief) via edit_project, then call render_preview to inspect hub/rim clearances and 3D depth separation.",
                    ],
                ]],
            ]
        case "pre_burn_audit":
            let path = arguments["project_path"] ?? ""
            return [
                "description": "Pre-burn optical inspection and virtual dry-run check.",
                "messages": [[
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": "Inspect '\(path)' with inspect_project, render its optical sheet with render_preview, check attached drives with list_drives(probe: true), and run a safe burn_disc(dry_run: true) before recommending a physical burn.",
                    ],
                ]],
            ]
        default:
            return nil
        }
    }

    // MARK: - Helpers

    private func resolveProjectURL(from args: [String: Any]) throws -> URL {
        guard let raw = args["project_path"] as? String else {
            throw NSError(domain: "HoloDiscMCP", code: 10, userInfo: [NSLocalizedDescriptionKey: "Missing required parameter: project_path"])
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "HoloDiscMCP", code: 11, userInfo: [NSLocalizedDescriptionKey: "project_path must not be empty"])
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let direct = URL(fileURLWithPath: expanded, isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.path), ProjectStore.isProjectPackage(direct) {
            return direct
        }
        // Allow referencing a project by title or filename from the Projects folder.
        let lower = trimmed.lowercased()
        if let match = config.store.savedProjects().first(where: {
            $0.title.lowercased() == lower
                || $0.fileName.lowercased() == lower
                || $0.url.lastPathComponent.lowercased() == lower
        }) {
            return match.url
        }
        throw NSError(domain: "HoloDiscMCP", code: 12, userInfo: [NSLocalizedDescriptionKey: "Project not found: \(trimmed)"])
    }

    private func validateWriteDestination(_ url: URL) throws {
        if MediaPathGuard.isSensitiveURL(url) {
            throw NSError(
                domain: "HoloDiscMCP",
                code: 13,
                userInfo: [NSLocalizedDescriptionKey: "Refusing to write to sensitive path: \(url.path)"]
            )
        }
        if MediaPathGuard.isSymbolicLink(url) {
            throw NSError(
                domain: "HoloDiscMCP",
                code: 14,
                userInfo: [NSLocalizedDescriptionKey: "Refusing to write through symbolic link: \(url.path)"]
            )
        }
    }

    private func toolSuccess(text: String, structured: [String: Any]) -> [String: Any] {
        [
            "content": [["type": "text", "text": text]],
            "structuredContent": structured,
            "isError": false,
        ]
    }

    private func toolError(_ message: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": message]],
            "isError": true,
        ]
    }

    private func successResponse(id: Any?, result: Any) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "result": result,
        ]
    }

    private func errorResponse(id: Any?, code: Int, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "error": [
                "code": code,
                "message": message,
            ],
        ]
    }

    private static func sanitizedWishboxText(_ raw: String, fallback: String, maxLength: Int) -> String {
        let stripped = String(raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v >= 0x20 && !(v >= 0x7F && v <= 0x9F)
        })
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        return String(trimmed.prefix(maxLength))
    }

    private static func wishboxManifestSlug(_ title: String) -> String {
        var out = ""
        for scalar in title.unicodeScalars {
            switch scalar {
            case "a"..."z", "0"..."9":
                out.unicodeScalars.append(scalar)
            case "A"..."Z":
                out.unicodeScalars.append(Unicode.Scalar(UInt8(scalar.value) + 32))
            default:
                if !out.isEmpty, !out.hasSuffix("-") {
                    out.append("-")
                }
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "gift" : out
    }

    private func encodeJSON(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Internal serialization error\"}}"
        }
        return string
    }
}
