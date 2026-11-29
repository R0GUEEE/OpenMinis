//
//  LinuxKitGuestImporter.swift
//  MinisApp
//
//  Runs the unpack inside the Shell Container.
//
//  The archive is handed to the guest through the bound workspace, the importer
//  script is written next to it, and the fakefs is built in place: the guest
//  writes the archive and script under the session workspace mount, and
//  unpacks there. The app then promotes the completed tree into its Documents
//  image store; the guest never reaches outside a directory it was given.
//
//  Progress comes back as `LKPROG` lines the executor streams to us one at a
//  time. Nothing here needs a freshly booted kernel, so an import can run while
//  the terminal is in use; the new image simply becomes available at the next
//  launch (the kernel mounts one root and cannot switch in-process).
//

import Foundation

actor LinuxKitGuestImporter {
    static let shared = LinuxKitGuestImporter()

    private static let interpreter = "python3"

    func importArchive(_ archive: URL, name: String, settings: LinuxKitConfiguration,
                       progress: @escaping @Sendable (Double, String) -> Void) async throws {
        guard ISHKernel.shared.isBooted else { throw LinuxKitError.containerNotReady }
        guard let expectedSession = UserDefaults.standard.string(forKey: "linuxkit.stagingSession"),
              !expectedSession.isEmpty,
              ISHExecutionCoordinator.mountedSessionIdSnapshot == expectedSession else {
            throw LinuxKitError.importFailed(AppLocalized("The active Shell Container workspace changed. Reopen Linux Images from the current chat and try again."))
        }
        let fileManager = FileManager.default

        // 1. Stage the archive where the guest can read it.
        guard let hostStaging = LinuxKitGuest.hostStaging else {
            throw LinuxKitError.importFailed(AppLocalized("Open this installer from a chat so the Shell Container workspace is available."))
        }
        try fileManager.createDirectory(at: hostStaging, withIntermediateDirectories: true)
        let hostArchive = hostStaging.appendingPathComponent(archive.lastPathComponent)
        if hostArchive.standardized.path != archive.standardized.path {
            try? fileManager.removeItem(at: hostArchive)
            try fileManager.copyItem(at: archive, to: hostArchive)
        }
        let guestArchive = LinuxKitGuest.staging + "/" + archive.lastPathComponent
        let guestScript = LinuxKitGuest.staging + "/fakefs_import.py"

        try writeImporter()
        try ensurePythonInRunningGuest()
        let mkdir = ISHShellExecutor.executeCommandSync("mkdir -p \(Self.shellQuote(LinuxKitGuest.staging))", timeout: 30, lineCallback: nil)
        guard mkdir.exitCode == 0 else {
            throw LinuxKitError.importFailed(AppLocalized("Could not create the image staging directory in the Shell Container."))
        }

        // 2. Size the archive first, so the bar means something.
        var total = 0
        let listing = ISHShellExecutor.executeCommandSync(
            Self.listCommand(archive: guestArchive), timeout: 60, lineCallback: nil)
        for line in listing.output.split(separator: "\n") where line.hasPrefix("LKPROG count ") {
            total = Int(line.split(separator: " ").last ?? "") ?? 0
        }

        // 3. Unpack into the session workspace. The app promotes it to the
        //    image store after the command succeeds, so a failed import never
        //    looks bootable.
        let guestDestination = LinuxKitGuest.stagedImage(named: name)
        if let stagingRoot = LinuxKitGuest.hostStaging {
            try? fileManager.removeItem(at: stagingRoot.appendingPathComponent(name))
        }
        let command = Self.runCommand(guestScript: guestScript, archive: guestArchive,
                                      destination: guestDestination, settings: settings)
        let result: ISHShellExecutionResult = try await withCheckedThrowingContinuation { continuation in
            var finished = false
            let pid = ISHShellExecutor.executeCommand(command, lineCallback: { line, isStdErr in
                guard !isStdErr else { return }
                if let update = Self.parse(line, estimatedTotal: total) {
                    progress(update.fraction, update.detail)
                }
            }, completion: { result in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            })
            if pid < 0 && !finished {
                finished = true
                continuation.resume(throwing: LinuxKitError.importFailed(
                    AppLocalized("could not start the importer (\(pid))")))
            }
        }

        try? fileManager.removeItem(at: hostArchive)

        guard result.error == ISHShellExecutorErrorNone, result.exitCode == 0 else {
            if let staging = LinuxKitGuest.hostStaging {
                try? fileManager.removeItem(at: staging.appendingPathComponent(name))
            }
            let detail = result.errorOutput.split(separator: "\n").suffix(3).joined(separator: "\n")
            throw LinuxKitError.importFailed(detail.isEmpty ? "exit \(result.exitCode)" : detail)
        }
    }

    /// Moves a finished staging image into `linuxkit/<name>`, on the host.
    @discardableResult
    func promoteStagedImage(named name: String, to destination: URL) throws -> URL {
        guard let workspace = LinuxKitGuest.hostStaging else {
            throw LinuxKitError.importFailed(AppLocalized("The Shell Container workspace is not available."))
        }
        let staged = workspace.appendingPathComponent(name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: staged.appendingPathComponent("meta.db").path) else {
            throw LinuxKitError.importFailed(AppLocalized("The image was unpacked but could not be found afterwards."))
        }
        try fm.createDirectory(at: LinuxKitLocations.imagesRoot, withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: destination.path) else {
            throw LinuxKitError.importFailed(AppLocalized("An image named \(name) already exists. Choose a different name."))
        }
        try fm.moveItem(at: staged, to: destination)
        return destination
    }

    /// The legacy Alpine minirootfs is intentionally tiny and does not carry
    /// Python. Install Python into the *currently running* container using its
    /// package manager once; the downloaded image is still unpacked untouched.
    /// The user sees the package manager's output if this bootstrap fails.
    private func ensurePythonInRunningGuest() throws {
        let command = """
        if command -v python3 >/dev/null 2>&1; then exit 0; fi
        if command -v apk >/dev/null 2>&1; then
          apk add --no-cache python3
        elif command -v apt-get >/dev/null 2>&1; then
          apt-get update && apt-get install -y python3
        elif command -v dnf >/dev/null 2>&1; then
          dnf install -y python3
        elif command -v yum >/dev/null 2>&1; then
          yum install -y python3
        else
          echo "No supported package manager can install python3" >&2
          exit 127
        fi
        """
        let result = ISHShellExecutor.executeCommandSync(command, timeout: 600, lineCallback: nil)
        guard result.exitCode == 0 else {
            let detail = result.output.split(separator: "\n").suffix(4).joined(separator: "\n")
            throw LinuxKitError.importFailed(detail.isEmpty
                ? AppLocalized("Could not install the Python runtime required by the image importer.")
                : detail)
        }
    }

    private func writeImporter() throws {
        guard let directory = LinuxKitGuest.hostStaging else {
            throw LinuxKitError.importFailed(AppLocalized("The Shell Container workspace is not available."))
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try LinuxKitImporterScript.source
            .write(to: directory.appendingPathComponent("fakefs_import.py"),
                   atomically: true, encoding: .utf8)
    }

    static func listCommand(archive: String) -> String {
        "\(interpreter) \(shellQuote(LinuxKitGuest.staging + "/fakefs_import.py")) --tar \(shellQuote(archive)) --dest /tmp --list"
    }

    static func runCommand(guestScript: String, archive: String, destination: String,
                           settings: LinuxKitConfiguration) -> String {
        var parts = [
            "export PATH=/usr/local/bin:/usr/bin:/bin:$PATH",
            "\(interpreter) \(shellQuote(guestScript))",
            "--tar \(shellQuote(archive))",
            "--dest \(shellQuote(destination))",
            "--arch-tag \(LinuxKitLocations.archTag)",
            "--shared \(LinuxKitLocations.guestSharedDirectories.joined(separator: ","))",
        ]
        if !settings.hostname.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append("--hostname \(shellQuote(settings.hostname))")
        }
        if !settings.timezone.isEmpty {
            parts.append("--timezone \(shellQuote(settings.timezone))")
        }
        if !settings.dnsServers.isEmpty {
            parts.append("--dns \(shellQuote(settings.dnsArgument))")
        }
        if !settings.apkRepositories.isEmpty {
            parts.append("--repositories \(shellQuote(settings.repositoriesArgument))")
        }
        return parts.joined(separator: " ")
    }

    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `LKPROG <phase> <done> <total>` → a weighted fraction and a label.
    ///
    /// Unpacking is the long phase; it reports an entry count rather than a
    /// fraction because archives do not carry a progress total. With the
    /// archive's member count known from `--list` the bar is real.
    static func parse(_ line: String, estimatedTotal: Int) -> (fraction: Double, detail: String)? {
        guard line.hasPrefix("LKPROG ") else { return nil }
        let fields = line.dropFirst(6).split(separator: " ")
        guard fields.count >= 3, let done = Int(fields[1]) else { return nil }
        switch String(fields[0]) {
        case "unpacking":
            if estimatedTotal > 0 {
                return (min(0.85, 0.85 * Double(done) / Double(estimatedTotal)),
                        "\(done)/\(estimatedTotal)")
            }
            return (0.85 * (1 - 1 / (1 + Double(done) / 900)), "\(done) entries")
        case "metadata":
            return (0.9, "\(done) entries")
        case "shared":
            return (0.95, "")
        case "finish":
            return (1, "")
        default:
            return (0, "")
        }
    }
}

/// The importer source. `scripts/embed_linuxkit_importer.py` regenerates this
/// file from `fakefs_import.py` so the guest always runs the script that is in
/// the repository.
enum LinuxKitImporterScript {
    static let source = EmbeddedLinuxKitImporter.source
}
