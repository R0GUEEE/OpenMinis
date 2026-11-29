//
//  LinuxKitPaths.swift
//  MinisApp
//
//  Where a Linux image lives on disk, which one the container boots, and the
//  settings applied to an image before its first boot.
//
//  Two rules keep this file honest. Images live under `Documents/linuxkit/`
//  and are self-describing (`linuxkit.json` beside each one). The bundled
//  image installed by earlier versions stays at `Documents/alpine-rootfs`
//  and remains the default, so an app update never moves a running user's
//  filesystem.
//

import Foundation

enum LinuxKitLocations {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Every installed image: `<documents>/linuxkit/<name>/{data,meta.db}`.
    static var imagesRoot: URL { documents.appendingPathComponent("linuxkit") }

    /// The image installed before this tool existed.
    static var legacyRoot: URL { documents.appendingPathComponent("alpine-rootfs") }

    /// Partial download files are disposable; keep them in the system temp
    /// directory rather than the installed image store.
    static var downloadStagingRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("linuxkit-downloads")
    }

    static let archTag = "aarch64"

    /// `/var/minis` tree the agent and skills expect inside the container.
    static let guestSharedDirectories = [
        "var/minis/attachments",
        "var/minis/offloads",
        "var/minis/workspace",
        "var/minis/skills",
        "var/minis/shared",
    ]
}

// MARK: - What the guest sees

/// Paths handed to the guest.
///
/// The app and the guest share exactly one directory: the session workspace,
/// mounted as `/var/minis/workspace`. The importer script, archive, and staging
/// image live under that mount; the completed tree is moved into Documents by
/// the app after the guest reports success.
enum LinuxKitGuest {
    /// The app's workspace bind mount is the guest/app handoff. It is owned by
    /// the session; do not use paths outside this mount from the guest.
    static let staging = "/var/minis/workspace/linuxkit-staging"

    static func stagedImage(named name: String) -> String { staging + "/" + name }

    /// Host side of the same handoff, inside the session workspace. A session
    /// is required because the guest sees only a mounted session workspace.
    static var hostStaging: URL? {
        guard let sid = UserDefaults.standard.string(forKey: "linuxkit.stagingSession"), !sid.isEmpty else {
            return nil
        }
        return AIChatViewModel.minisWorkspacePersistentDir(for: sid)
            .appendingPathComponent("linuxkit-staging")
    }

    static func guestScript() -> String { staging + "/fakefs_import.py" }
}

// MARK: - Selection

enum LinuxKitSelection {
    static let defaultsKey = "linuxkit.activeImage"
    static let legacyName = "alpine-rootfs"

    static var activeName: String {
        get { UserDefaults.standard.string(forKey: defaultsKey) ?? legacyName }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}

// MARK: - Configuration

struct LinuxKitConfiguration: Codable, Equatable {
    var hostname: String = "minis"
    var timezone: String = ""
    var dnsServers: [String] = []
    var apkRepositories: [String] = []

    var isDefault: Bool {
        hostname == "minis" && timezone.isEmpty && dnsServers.isEmpty && apkRepositories.isEmpty
    }

    var dnsArgument: String { dnsServers.joined(separator: ",") }
    var repositoriesArgument: String { apkRepositories.joined(separator: "\n") }

    var summary: [String] {
        var lines = ["Hostname: \(hostname.isEmpty ? "(unchanged)" : hostname)"]
        if !timezone.isEmpty { lines.append("Timezone: \(timezone)") }
        if !dnsServers.isEmpty { lines.append("DNS: \(dnsServers.joined(separator: ", "))") }
        if !apkRepositories.isEmpty { lines.append("apk repositories: \(apkRepositories.count)") }
        return lines
    }

    static func validate(_ configuration: LinuxKitConfiguration) -> [String] {
        var problems: [String] = []
        let hostname = configuration.hostname.trimmingCharacters(in: .whitespaces)
        if !hostname.isEmpty {
            let valid = hostname.count <= 63
                && (hostname.first?.isLetter ?? false || hostname.first?.isNumber ?? false)
                && hostname.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
            if !valid {
                problems.append(AppLocalized("Hostnames may use letters, digits, dots and hyphens, and must start with a letter or digit."))
            }
        }
        for entry in configuration.dnsServers where !isIPAddress(entry) {
            problems.append(AppLocalized("Not an IP address: \(entry)"))
        }
        for entry in configuration.apkRepositories
        where !(entry.hasPrefix("http://") || entry.hasPrefix("https://") || entry.hasPrefix("/")) {
            problems.append(AppLocalized("apk repositories must be http(s) URLs or absolute paths: \(entry)"))
        }
        return problems
    }

    static func isIPAddress(_ text: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 { return true }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 { return true }
        return false
    }
}

// MARK: - Records

/// `linuxkit.json` beside every installed image.
struct LinuxKitRecord: Codable {
    enum Origin: String, Codable {
        case bundled
        case download
        case userImport = "import"
        case repair
    }

    var schema = 1
    var name: String
    var distribution: String
    var release: String
    var origin: Origin
    var sourceURL: String?
    var sha256: String?
    var archiveBytes: Int64?
    var installedAt: Date
    var configuration: LinuxKitConfiguration?

    static func read(from directory: URL) -> LinuxKitRecord? {
        let url = directory.appendingPathComponent("linuxkit.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LinuxKitRecord.self, from: data)
    }

    func write(to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: directory.appendingPathComponent("linuxkit.json"), options: .atomic)
    }
}

// MARK: - Value types

/// A downloadable image, after its checksum and URL are known.
struct LinuxKitImage: Identifiable, Hashable {
    let name: String
    let displayName: String
    let distribution: String
    let release: String
    let url: String
    var sha256: String?
    var sizeBytes: Int64?

    var id: String { name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }
    static func == (lhs: LinuxKitImage, rhs: LinuxKitImage) -> Bool { lhs.name == rhs.name }
}

/// An image found on disk.
struct LinuxKitInstalled: Identifiable, Hashable {
    let name: String
    let directory: URL
    var record: LinuxKitRecord?
    var sizeBytes: Int64

    var id: String { name }

    func hash(into hasher: inout Hasher) { hasher.combine(name) }
    static func == (lhs: LinuxKitInstalled, rhs: LinuxKitInstalled) -> Bool {
        lhs.name == rhs.name && lhs.sizeBytes == rhs.sizeBytes
    }

    var title: String {
        if let record, !record.distribution.isEmpty {
            return record.release.isEmpty ? record.distribution : "\(record.distribution) \(record.release)"
        }
        return name
    }

    var isLegacy: Bool { name == LinuxKitSelection.legacyName }
    func isActive() -> Bool { LinuxKitSelection.activeName == name }

    var dataDirectory: URL { directory.appendingPathComponent("data") }
    var databaseFile: URL { directory.appendingPathComponent("meta.db") }

    /// A bootable image needs the fakefs pair plus the arch tag the kernel
    /// checks before it will mount.
    var isBootable: Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dataDirectory.path),
              fm.fileExists(atPath: databaseFile.path) else { return false }
        let tag = (try? String(contentsOf: directory.appendingPathComponent(".arch"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return tag == LinuxKitLocations.archTag
    }
}

// MARK: - Formatting

enum LinuxKitFormat {
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: value)
    }

    /// Transfer rate, for the download row.
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        return bytesPerSecond > 1024 * 1024
            ? String(format: "%.1f MB/s", bytesPerSecond / 1024 / 1024)
            : String(format: "%.0f KB/s", bytesPerSecond / 1024)
    }
}

/// Failures specific to a catalogue document, kept apart from download errors
/// so the screen can say which URL to fix.
enum LinuxKitCatalogueError: LocalizedError {
    case notHTTP
    case http(Int)
    case tooLarge(Int)
    case empty
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .notHTTP:
            return AppLocalized("Catalogue URLs must be http(s).")
        case .http(let code):
            return AppLocalized("The catalogue request failed (HTTP \(code)).")
        case .tooLarge(let bytes):
            return AppLocalized("The catalogue is \(LinuxKitFormat.bytes(Int64(bytes))) — larger than the 1 MB limit.")
        case .empty:
            return AppLocalized("The catalogue lists no images.")
        case .malformed(let detail):
            return AppLocalized("The catalogue is not valid JSON: \(detail)")
        }
    }
}

enum LinuxKitError: LocalizedError {
    case containerNotReady
    case importerMissing
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case importFailed(String)
    case invalidArchive
    case cancelled

    var errorDescription: String? {
        switch self {
        case .containerNotReady:
            return AppLocalized("The Shell Container is not running yet. Open the terminal once, then try again.")
        case .importerMissing:
            return AppLocalized("The importer script could not be written to the container.")
        case .downloadFailed(let detail):
            return AppLocalized("Download failed: \(detail)")
        case .checksumMismatch(let expected, let actual):
            return AppLocalized("Checksum mismatch — expected \(expected.prefix(12))…, got \(actual.prefix(12))….")
        case .importFailed(let detail):
            return AppLocalized("Import failed: \(detail)")
        case .invalidArchive:
            return AppLocalized("That file is not a tar archive.")
        case .cancelled:
            return AppLocalized("Cancelled.")
        }
    }
}
