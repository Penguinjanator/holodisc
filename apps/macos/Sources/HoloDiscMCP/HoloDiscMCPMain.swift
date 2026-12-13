import Darwin
import Foundation
import HoloDiscCore
import os

private final class LockedStdoutWriter: Sendable {
    private let lock = OSAllocatedUnfairLock<Void>(initialState: ())

    func writeLine(_ line: String) {
        lock.withLock {
            var out = line + "\n"
            out.withUTF8 { buf in
                guard let base = buf.baseAddress else { return }
                var remaining = buf.count
                var offset = 0
                while remaining > 0 {
                    let written = Darwin.write(STDOUT_FILENO, base.advanced(by: offset), remaining)
                    if written < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    if written == 0 { break }
                    offset += written
                    remaining -= written
                }
            }
        }
    }
}

@main
struct HoloDiscMCPMain {
    static func main() async {
        setbuf(stdout, nil)
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--version") || args.contains("-v") {
            fputs("holodisc-mcp \(HoloDiscMCPServer.serverVersion)\n", stdout)
            return
        }
        if args.contains("--help") || args.contains("-h") {
            fputs("""
            holodisc-mcp \(HoloDiscMCPServer.serverVersion) — Headless HoloDisc MCP + MCP Apps server (stdio)

            Usage:
              holodisc-mcp [--read-only] [--allow-physical-burn] [--watch-wishbox] [--spool-daemon] [--version] [--help]

            Options:
              --read-only            Expose only non-mutating inspection, preview, and drive-listing tools.
              --allow-physical-burn  Allow burn_disc and spooler burns to write physical BD-R / DVD-R media.
              --watch-wishbox        Poll Wishbox spool alongside stdio MCP and push notifications/resources/updated.
              --spool-daemon         Run headless Wishbox blank-disc print spooler without stdio MCP (for launchd).
              --version              Print server version and exit.
              --help                 Show this help message.

            Environment (for --watch-wishbox / --spool-daemon):
              WISHBOX_CONVEX_SITE_URL  Wishbox HTTP actions origin (e.g. https://<deployment>.convex.site)
              WISHBOX_AGENT_TOKEN      Wishbox daily gift agent bearer token
              WISHBOX_PRINTER_NAME     Optional display name for this burner
            \n
            """, stderr)
            return
        }

        let readOnly = args.contains("--read-only")
        let allowPhysicalBurn = args.contains("--allow-physical-burn") && !readOnly
        let watchWishbox = args.contains("--watch-wishbox") && !readOnly
        let spoolDaemon = args.contains("--spool-daemon") && !readOnly

        if spoolDaemon {
            guard let config = spoolConfigFromEnv(allowPhysicalBurn: allowPhysicalBurn) else {
                fputs("holodisc-mcp --spool-daemon requires WISHBOX_CONVEX_SITE_URL and WISHBOX_AGENT_TOKEN.\n", stderr)
                Foundation.exit(2)
            }
            fputs("holodisc-mcp starting headless Wishbox spooler (\(config.printerName), physicalBurn=\(allowPhysicalBurn))\n", stderr)
            let spooler = WishboxPrintSpooler(configuration: config)
            await spooler.runLoop()
            return
        }

        let writer = LockedStdoutWriter()
        let server = HoloDiscMCPServer(configuration: .init(
            readOnly: readOnly,
            allowPhysicalBurn: allowPhysicalBurn,
            onNotification: { line in writer.writeLine(line) }
        ))

        var watcherTask: Task<Void, Never>?
        if watchWishbox {
            guard let baseConfig = spoolConfigFromEnv(allowPhysicalBurn: allowPhysicalBurn) else {
                fputs("holodisc-mcp --watch-wishbox requires WISHBOX_CONVEX_SITE_URL and WISHBOX_AGENT_TOKEN.\n", stderr)
                Foundation.exit(2)
            }
            let watchConfig = WishboxPrintSpooler.Configuration(
                siteURL: baseConfig.siteURL,
                agentToken: baseConfig.agentToken,
                printerName: baseConfig.printerName,
                allowPhysicalBurn: baseConfig.allowPhysicalBurn,
                pollIntervalSeconds: baseConfig.pollIntervalSeconds,
                simulatedDryRunMBs: baseConfig.simulatedDryRunMBs,
                httpClient: baseConfig.httpClient,
                driveProvider: baseConfig.driveProvider,
                onStateChange: { snapshot in
                    await server.updateSpoolSnapshot(snapshot)
                }
            )
            let spooler = WishboxPrintSpooler(configuration: watchConfig)
            watcherTask = Task {
                await spooler.runLoop()
            }
        }

        defer { watcherTask?.cancel() }

        while let line = readLine(strippingNewline: true) {
            if let response = await server.handleLine(line) {
                writer.writeLine(response)
            }
        }
    }

    private static func spoolConfigFromEnv(allowPhysicalBurn: Bool) -> WishboxPrintSpooler.Configuration? {
        let env = ProcessInfo.processInfo.environment
        guard let rawSite = env["WISHBOX_CONVEX_SITE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let siteURL = URL(string: rawSite),
              let token = env["WISHBOX_AGENT_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }
        let name = env["WISHBOX_PRINTER_NAME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WishboxPrintSpooler.Configuration(
            siteURL: siteURL,
            agentToken: token,
            printerName: (name?.isEmpty == false) ? name! : (Host.current().localizedName ?? "Mac HoloDisc Burner"),
            allowPhysicalBurn: allowPhysicalBurn
        )
    }
}
