import Foundation

/// Both the DMG installer and the ZIP's optional move use the same transaction.
public enum BundleInstall {
    public static func copy(
        from source: URL, to destination: URL,
        beforeReplace: @MainActor @Sendable () async throws -> Void
    ) async throws {
        let fm = FileManager.default
        let directory = destination.deletingLastPathComponent()
        let staging = directory.appendingPathComponent(".HoloDisc.installing.\(UUID().uuidString).app")
        defer { try? fm.removeItem(at: staging) }

        // Preserve the signature, symlinks, resource forks and Gatekeeper metadata.
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        copy.arguments = [source.path, staging.path]
        let errors = Pipe()
        copy.standardError = errors
        try copy.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        copy.waitUntilExit()
        guard copy.terminationStatus == 0 else {
            let details = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "org.holodisc.install", code: Int(copy.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "Could not install HoloDisc: \(details)"])
        }

        // A second launch, a new burn or a cancellation may have happened during the copy.
        try await beforeReplace()
        try Task.checkCancellation()
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging, backupItemName: nil,
                                     options: [.usingNewMetadataOnly])
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    // Pass the shell program as a single argument, outside AppleScript source.
    public static let administratorScript = """
    on run argv
        try
            do shell script (item 1 of argv) with administrator privileges with prompt "HoloDisc needs permission to install into Applications."
            return "installed"
        on error messageText number errorNumber
            if errorNumber is -128 then return "declined"
            if errorNumber is 75 then return "busy"
            if errorNumber is 76 then return "conflict"
            error messageText number errorNumber
        end try
    end run
    """

    /// Keep a private sibling directory throughout the elevated copy. The old
    /// app survives a failed move, including a failure to roll the move back.
    public static func administratorCommand(source: URL, destination: URL) -> String {
        precondition(destination.lastPathComponent == "HoloDisc.app")
        func quote(_ path: String) -> String {
            "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let template = destination.deletingLastPathComponent().appendingPathComponent(".HoloDisc.XXXXXX")
        return """
        set -eu
        target=\(quote(destination.path))
        stage=$(/usr/bin/mktemp -d \(quote(template.path)))
        trap 'if [ ! -e "$stage/Old.app" ] && [ ! -L "$stage/Old.app" ]; then /bin/rm -rf "$stage"; fi' EXIT
        /usr/bin/ditto \(quote(source.path)) "$stage/HoloDisc.app"
        if /usr/bin/pgrep -x HoloDisc >/dev/null; then exit 75; else [ "$?" -eq 1 ] || exit 1; fi
        if [ -e "$target" ] || [ -L "$target" ]; then /bin/mv "$target" "$stage/Old.app"; fi
        if ! /bin/mv -n "$stage/HoloDisc.app" \(quote(destination.deletingLastPathComponent().path)) || [ -e "$stage/HoloDisc.app" ]; then
            if [ -e "$target" ] || [ -L "$target" ]; then exit 76; fi
            if [ -e "$stage/Old.app" ] || [ -L "$stage/Old.app" ]; then /bin/mv -n "$stage/Old.app" "$target"; fi
            exit 1
        fi
        /bin/rm -rf "$stage/Old.app"
        """
    }
}
