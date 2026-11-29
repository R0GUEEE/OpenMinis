//
//  LinuxKitInstaller.swift
//  MinisApp
//
//  Installs Linux images into the Shell Container.
//
//  The pipeline for every source is the same: fetch (or copy) the tarball,
//  verify it, unpack it into a fresh fakefs directory, apply the pre-boot
//  settings, write the record, clean up. What differs is where the bytes come
//  from — the bundled zip, a downloaded minirootfs, or a file the user picked.
//
//  The unpack itself runs inside the guest (see fakefs_import.py), because
//  ios-linuxkit's own `fakefsify` is a host binary and the fork does not
//  commit libish. That has one hard constraint worth stating plainly: the
//  kernel boots exactly once per app process. So an image can only be
//  installed before the container starts, or while it is running (where the
//  guest does the work), and activating a *different* image needs a relaunch.
//

import Foundation

actor LinuxKitInstaller {
    static let shared = LinuxKitInstaller()

    enum Stage: Equatable {
        case preparing
        case downloading
        case verifying
        case unpacking
        case configuring
        case finishing

        var title: String {
            switch self {
            case .preparing: return AppLocalized("Preparing")
            case .downloading: return AppLocalized("Downloading")
            case .verifying: return AppLocalized("Verifying")
            case .unpacking: return AppLocalized("Unpacking")
            case .configuring: return AppLocalized("Configuring")
            case .finishing: return AppLocalized("Finishing")
            }
        }
    }

    struct Progress: Equatable {
        var stage: Stage = .preparing
        var fraction: Double = 0
        var detail: String = ""
    }

    // MARK: - Listing

    /// Every image on disk, newest first, plus the legacy bundled one.
    nonisolated func listInstalled() -> [LinuxKitInstalled] {
        let fm = FileManager.default
        var results: [LinuxKitInstalled] = []

        func inspect(_ directory: URL, legacy: Bool) -> LinuxKitInstalled? {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return nil
            }
            let name = legacy ? LinuxKitSelection.legacyName : directory.lastPathComponent
            let record = LinuxKitRecord.read(from: directory)
            return LinuxKitInstalled(name: name, directory: directory, record: record,
                                     sizeBytes: Self.directorySize(directory))
        }

        if let legacy = inspect(LinuxKitLocations.legacyRoot, legacy: true) {
            results.append(legacy)
        }
        let names = (try? fm.contentsOfDirectory(atPath: LinuxKitLocations.imagesRoot.path)) ?? []
        for name in names.sorted() {
            guard !name.hasPrefix(".") else { continue }
            if let image = inspect(LinuxKitLocations.imagesRoot.appendingPathComponent(name), legacy: false) {
                results.append(image)
            }
        }
        return results.sorted { ($0.record?.installedAt ?? .distantPast) > ($1.record?.installedAt ?? .distantPast) }
    }

    nonisolated static func directorySize(_ directory: URL) -> Int64 {
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Removal

    /// Deletes an installed image. The active image and the legacy image are
    /// refused: the kernel is either booted from them right now or will look
    /// for them at the next launch.
    func remove(_ image: LinuxKitInstalled) throws {
        guard !image.isLegacy else {
            throw LinuxKitError.importFailed(AppLocalized("The bundled image cannot be removed."))
        }
        guard !image.isActive() else {
            throw LinuxKitError.importFailed(AppLocalized("Switch to another image before removing this one."))
        }
        guard !RootfsManager.shared.isLiveRootfs(image.directory) else {
            throw LinuxKitError.importFailed(AppLocalized("This image is still mounted by the running container. Quit and reopen the app before removing it."))
        }
        try FileManager.default.removeItem(at: image.directory)
    }

    /// Points the kernel at a different image. Safe while the container is
    /// not running; while it is, the change only lands on the next launch.
    nonisolated func activate(_ image: LinuxKitInstalled) {
        LinuxKitSelection.activeName = image.name
    }

    // MARK: - Install: bundled

    /// Unpacks the Alpine image shipped in the app bundle into `linuxkit/` and
    /// records it, so every install path afterwards looks the same.
    func installBundled(into name: String, settings: LinuxKitConfiguration,
                        report: @Sendable @escaping (Progress) -> Void) async throws -> LinuxKitInstalled {
        guard let zip = Bundle.main.url(forResource: "alpine-rootfs", withExtension: "zip") else {
            throw LinuxKitError.importFailed(AppLocalized("The bundled image is missing from this build."))
        }
        let fm = FileManager.default
        let destination = LinuxKitLocations.imagesRoot.appendingPathComponent(name)
        // Installing the same name again is a repair, not a wipe: an existing
        // tree is left alone so /root and anything the user added survive.
        // Removing an image is an explicit action on the images screen.
        if fm.fileExists(atPath: destination.appendingPathComponent("meta.db").path) {
            let record = LinuxKitRecord.read(from: destination)
            report(Progress(stage: .finishing, fraction: 1, detail: ""))
            return LinuxKitInstalled(name: name, directory: destination, record: record,
                                     sizeBytes: Self.directorySize(destination))
        }
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        report(Progress(stage: .unpacking, fraction: 0, detail: ""))

        // The zip is small and self-contained; the reader is the same one a
        // fresh install has always used, so nothing about the first boot
        // changes for users who never open this screen.
        try RootfsManager.shared.extractBundledRootfs(zip, to: destination)
        try writeArchTag(in: destination)

        var record = LinuxKitRecord(name: name, distribution: "Alpine Linux", release: "",
                                    origin: .bundled, sourceURL: nil, sha256: nil, archiveBytes: nil,
                                    installedAt: Date(), configuration: settings)
        record.release = Self.releaseFromImage(destination) ?? ""
        try record.write(to: destination)
        try createSharedDirectories(in: destination)
        report(Progress(stage: .finishing, fraction: 1, detail: ""))
        return LinuxKitInstalled(name: name, directory: destination, record: record,
                                 sizeBytes: Self.directorySize(destination))
    }

    // MARK: - Install: download

    func install(_ image: LinuxKitImage, settings: LinuxKitConfiguration,
                 progress: @Sendable @escaping (Progress) -> Void) async throws -> LinuxKitInstalled {
        let staging = try makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }

        let archive = staging.appendingPathComponent("image.tar.gz")
        progress(Progress(stage: .downloading, fraction: 0, detail: image.displayName))
        try await Downloader.fetch(image.url, to: archive, progress: { received, expected, rate in
            let total = Double(expected ?? image.sizeBytes ?? 0)
            progress(Progress(stage: .downloading,
                              fraction: total > 0 ? min(0.99, Double(received) / total) : 0,
                              detail: [LinuxKitFormat.bytes(received), LinuxKitFormat.rate(rate)]
                                  .filter { !$0.isEmpty }.joined(separator: " · ")))
        })

        progress(Progress(stage: .verifying, fraction: 0, detail: ""))
        if let expected = image.sha256 {
            let actual = try SHA256File.digest(of: archive)
            guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
                throw LinuxKitError.checksumMismatch(expected: expected, actual: actual)
            }
        }

        let destination = try prepareDestination(named: image.name, report: progress)
        let size = try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int64
        try await unpack(archive, into: destination, name: image.name, settings: settings, progress: progress)

        let record = LinuxKitRecord(name: image.name, distribution: image.distribution,
                                    release: image.release, origin: .download,
                                    sourceURL: image.url, sha256: image.sha256,
                                    archiveBytes: size, installedAt: Date(), configuration: settings)
        try record.write(to: destination)
        progress(Progress(stage: .finishing, fraction: 1, detail: ""))
        return LinuxKitInstalled(name: image.name, directory: destination, record: record,
                                 sizeBytes: Self.directorySize(destination))
    }

    // MARK: - Install: a file the user picked

    func installArchive(at url: URL, name: String, settings: LinuxKitConfiguration,
                        progress: @Sendable @escaping (Progress) -> Void) async throws -> LinuxKitInstalled {
        let staging = try makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }

        let archive = staging.appendingPathComponent("image.tar.gz")
        if url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            try FileManager.default.copyItem(at: url, to: archive)
        } else {
            try FileManager.default.copyItem(at: url, to: archive)
        }

        let digest = try SHA256File.digest(of: archive)
        let destination = try prepareDestination(named: name, report: progress)
        let image = LinuxKitImage(name: name, displayName: name,
                                  distribution: Self.distributionGuess(for: url.lastPathComponent),
                                  release: "", url: url.lastPathComponent,
                                  sha256: digest, sizeBytes: try? FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int64)
        try await unpack(archive, into: destination, name: image.name, settings: settings, progress: progress)
        let record = LinuxKitRecord(name: name, distribution: image.distribution, release: "",
                                    origin: .userImport, sourceURL: url.lastPathComponent, sha256: digest,
                                    archiveBytes: image.sizeBytes, installedAt: Date(),
                                    configuration: settings)
        try record.write(to: destination)
        progress(Progress(stage: .finishing, fraction: 1, detail: ""))
        return LinuxKitInstalled(name: name, directory: destination, record: record,
                                 sizeBytes: Self.directorySize(destination))
    }

    // MARK: - Shared steps

    private func makeStagingDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: LinuxKitLocations.downloadStagingRoot, withIntermediateDirectories: true)
        let directory = LinuxKitLocations.downloadStagingRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Creates `linuxkit/<name>/` for a download or import. The image directory
    /// itself is only walked by the picker once it has a `linuxkit.json`, so a
    /// half-written tree is never offered for boot.
    private func prepareDestination(named name: String, report: @Sendable (Progress) -> Void) throws -> URL {
        report(Progress(stage: .preparing, fraction: 0, detail: ""))
        let fm = FileManager.default
        try fm.createDirectory(at: LinuxKitLocations.imagesRoot, withIntermediateDirectories: true)
        let final = LinuxKitLocations.imagesRoot.appendingPathComponent(name)
        guard !fm.fileExists(atPath: final.path) else {
            throw LinuxKitError.importFailed(AppLocalized("An image named \(name) already exists. Choose a different name."))
        }
        return final
    }

    private func unpack(_ archive: URL, into destination: URL, name: String,
                        settings: LinuxKitConfiguration,
                        progress: @Sendable @escaping (Progress) -> Void) async throws {
        progress(Progress(stage: .unpacking, fraction: 0, detail: ""))
        do {
            try await LinuxKitGuestImporter.shared.importArchive(archive, name: name,
                                                                settings: settings) { fraction, detail in
                progress(Progress(stage: .unpacking, fraction: fraction, detail: detail))
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        progress(Progress(stage: .configuring, fraction: 0, detail: ""))
        // The guest unpacks into the mounted session workspace; promote that
        // tree to `linuxkit/<name>` only after it is complete, so a failed
        // import never looks bootable in the installed-image picker.
        let staged = try await LinuxKitGuestImporter.shared.promoteStagedImage(named: name, to: destination)
        _ = staged
        try writeArchTag(in: destination)
        guard FileManager.default.fileExists(atPath: destination.appendingPathComponent("meta.db").path) else {
            throw LinuxKitError.importFailed(AppLocalized("The image was unpacked but is missing its database."))
        }
    }

    private func writeArchTag(in directory: URL) throws {
        try LinuxKitLocations.archTag.write(to: directory.appendingPathComponent(".arch"),
                                            atomically: true, encoding: .utf8)
    }

    /// Creates `/var/minis/*` in a freshly unpacked image.
    ///
    /// meta.db rows are already present (the importer inserts them), so this
    /// only makes the host directories. Nothing here writes to meta.db: the
    /// kernel may have an image mounted when a second one is being built, and
    /// the boot path registers /var/minis bind mounts anyway.
    private func createSharedDirectories(in directory: URL) throws {
        let dataDirectory = directory.appendingPathComponent("data")
        for guestPath in LinuxKitLocations.guestSharedDirectories {
            try? FileManager.default.createDirectory(at: dataDirectory.appendingPathComponent(guestPath),
                                                     withIntermediateDirectories: true)
        }
    }

    private static func releaseFromImage(_ directory: URL) -> String? {
        let release = directory.appendingPathComponent("data/etc/alpine-release")
        return (try? String(contentsOf: release, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func distributionGuess(for filename: String) -> String {
        let lower = filename.lowercased()
        for (needle, name) in [("alpine", "Alpine Linux"), ("debian", "Debian"), ("ubuntu", "Ubuntu"),
                               ("devuan", "Devuan"), ("archlinux", "Arch Linux"), ("fedora", "Fedora"),
                               ("void", "Void Linux"), ("opensuse", "openSUSE"), ("gentoo", "Gentoo"),
                               ("kali", "Kali Linux")] where lower.contains(needle) {
            return name
        }
        return AppLocalized("Imported image")
    }
}

// MARK: - Download with progress

enum Downloader {
    /// Resumable download: partial data is kept in the staging file and a
    /// retry continues with a Range request. Minirootfs downloads on a poor
    /// connection are exactly the case the CI script's `curl -C -` existed for.
    static func fetch(_ urlString: String, to destination: URL,
                      progress: @escaping (Int64, Int64?, Double) -> Void,
                      attempts: Int = 3) async throws {
        guard let url = URL(string: urlString) else { throw LinuxKitError.downloadFailed("bad URL") }
        var lastError: Error = LinuxKitError.downloadFailed(AppLocalized("unknown error"))

        for attempt in 1...max(1, attempts) {
            do {
                try await attemptDownload(url, to: destination, progress: progress)
                return
            } catch {
                lastError = error
                if attempt == attempts { break }
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            }
        }
        throw lastError
    }

    private static func attemptDownload(_ url: URL, to destination: URL,
                                        progress: @escaping (Int64, Int64?, Double) -> Void) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let existing = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
        if existing > 0 {
            request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
        }

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LinuxKitError.downloadFailed(AppLocalized("no HTTP response"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LinuxKitError.downloadFailed("HTTP \(http.statusCode)")
        }

        let resuming = http.statusCode == 206
        if !resuming && FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        let expected: Int64? = HTTPURLLength(http) ?? {
            let fromHeader = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
            return fromHeader.map { resuming ? $0 + existing : $0 }
        }()

        if !FileManager.default.fileExists(atPath: destination.path) {
            FileManager.default.createFile(atPath: destination.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        if resuming { try handle.seekToEnd() }

        var received = resuming ? existing : 0
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var lastSample = Date()
        var lastBytes = received

        for try await byte in bytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= 1 << 16 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                let now = Date()
                let elapsed = now.timeIntervalSince(lastSample)
                if elapsed >= 0.5 {
                    progress(received, expected, Double(received - lastBytes) / elapsed)
                    lastSample = now
                    lastBytes = received
                }
                if Task.isCancelled { throw LinuxKitError.cancelled }
            }
        }
        if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
        progress(received, expected ?? received, 0)

        if let expected, expected > 0, received < expected {
            throw LinuxKitError.downloadFailed(AppLocalized("connection closed after \(LinuxKitFormat.bytes(received)) of \(LinuxKitFormat.bytes(expected))"))
        }
    }

    private static func HTTPURLLength(_ response: HTTPURLResponse) -> Int64? {
        // expectedContentLength is -1 when unknown.
        response.expectedContentLength > 0 ? Int64(response.expectedContentLength) : nil
    }
}

// MARK: - SHA-256

enum SHA256File {
    static func digest(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var context = SHA256Context()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            context.update(chunk)
        }
        return context.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Minimal SHA-256, so the installer does not pull CryptoKit into a target
    /// that only ever hashes multi-megabyte archives.
    struct SHA256Context {
        private var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                   0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        private var buffer = [UInt8]()
        private var length: UInt64 = 0

        private static let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]

        mutating func update(_ data: Data) {
            length &+= UInt64(data.count) &* 8
            buffer.append(contentsOf: data)
            var offset = 0
            while buffer.count - offset >= 64 {
                compress(Array(buffer[offset..<(offset + 64)]))
                offset += 64
            }
            if offset > 0 { buffer.removeFirst(offset) }
        }

        mutating func finalize() -> [UInt8] {
            var tail: [UInt8] = [0x80]
            let padding = (56 - ((buffer.count + 1) % 64) + 64) % 64
            tail += [UInt8](repeating: 0, count: padding)
            let bits = length.bigEndian
            withUnsafeBytes(of: bits) { tail += Array($0) }
            buffer.append(contentsOf: tail)
            var offset = 0
            while buffer.count - offset >= 64 {
                compress(Array(buffer[offset..<(offset + 64)]))
                offset += 64
            }
            buffer.removeAll()
            var out = [UInt8]()
            for word in h {
                let be = word.bigEndian
                withUnsafeBytes(of: be) { out += Array($0) }
            }
            return out
        }

        private mutating func compress(_ block: [UInt8]) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let base = i * 4
                w[i] = (UInt32(block[base]) << 24) | (UInt32(block[base + 1]) << 16)
                    | (UInt32(block[base + 2]) << 8) | UInt32(block[base + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ Self.k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1
                d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        private func rotr(_ value: UInt32, _ count: UInt32) -> UInt32 {
            (value >> count) | (value << (32 - count))
        }
    }
}
