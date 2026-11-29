//
//  LinuxKitCatalog.swift
//  MinisApp
//
//  The images the installer offers, and the checksums it verifies them with.
//
//  Two rules shaped this file. First, a version is never hardcoded: the
//  "newest Alpine" entry is resolved from the mirror index at request time, the
//  way the CI script's `prepare_alpine_rootfs.sh 3.21` could not. Second, no
//  entry is offered without a checksum — the index publishes SHA256SUMS next
//  to every image, so there is no reason to trust an archive without one.
//

import Foundation

enum LinuxKitCatalog {
    struct Entry: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let notes: String
        let systemImage: String
        /// Resolved lazily: returns the archive URL and the checksum published
        /// for it. Throwing here means "this entry is not installable today".
        let resolve: () async throws -> LinuxKitImage

        func hash(into hasher: inout Hasher) { hasher.combine(id) }
        static func == (lhs: Entry, rhs: Entry) -> Bool { lhs.id == rhs.id }
    }

    static let alpineMirror = "https://dl-cdn.alpinelinux.org/alpine"

    static var entries: [Entry] {
        [
            Entry(
                id: "alpine-latest",
                title: AppLocalized("Alpine Linux"),
                subtitle: AppLocalized("Newest stable release"),
                notes: AppLocalized("~4 MB minirootfs. The base image Minis ships with, at the current release."),
                systemImage: "mountain.2.fill",
                resolve: { try await newestAlpine() }
            ),
            Entry(
                id: "alpine-edge",
                title: AppLocalized("Alpine Linux edge"),
                subtitle: AppLocalized("Rolling development tree"),
                notes: AppLocalized("Newest packages, no stability promise. Useful for testing a toolchain the release branch does not have."),
                systemImage: "mountain.2",
                resolve: { try await alpine(branch: "edge") }
            ),
            Entry(
                id: "alpine-flat",
                title: AppLocalized("Alpine Linux 3.20"),
                subtitle: AppLocalized("Previous stable release"),
                notes: AppLocalized("Kept for images that need the older musl and apk versions."),
                systemImage: "mountain.2",
                resolve: { try await alpine(branch: "v3.20") }
            ),
            Entry(
                id: "lxc-debian-bookworm",
                title: AppLocalized("Debian 12 (Bookworm)"),
                subtitle: AppLocalized("Linux Containers · ARM64"),
                notes: AppLocalized("Minimal rootfs from Linux Containers. SHA256SUMS is verified before unpack."),
                systemImage: "shippingbox.fill",
                resolve: { try await latestLXC(distribution: "debian", release: "bookworm") }
            ),
            Entry(
                id: "lxc-ubuntu-noble",
                title: AppLocalized("Ubuntu 24.04 (Noble)"),
                subtitle: AppLocalized("Linux Containers · ARM64"),
                notes: AppLocalized("Minimal rootfs from Linux Containers. SHA256SUMS is verified before unpack."),
                systemImage: "shippingbox.fill",
                resolve: { try await latestLXC(distribution: "ubuntu", release: "noble") }
            ),
            Entry(
                id: "catalogue",
                title: AppLocalized("More images…"),
                subtitle: AppLocalized("Catalogue URL"),
                notes: "",
                systemImage: "list.bullet.rectangle",
                resolve: { throw LinuxKitError.invalidArchive }
            ),
        ]
    }

    // MARK: - Alpine

    /// Walks branches downwards from the highest published `vX.Y` that has a
    /// minirootfs. (v3.25 exists on the mirror but publishes none — the same
    /// trap the shell installer hit, so it must not be assumed.)
    static func newestAlpine() async throws -> LinuxKitImage {
        let branches = (try? await alpineBranches()) ?? []
        var lastError: Error = LinuxKitError.downloadFailed(AppLocalized("no Alpine release found"))
        for branch in branches where branch.hasPrefix("v") {
            do { return try await alpine(branch: branch) } catch { lastError = error }
        }
        throw lastError
    }

    static func alpineBranches() async throws -> [String] {
        // The official Apache index has uppercase HREF; normalize the HTML
        // before parsing links (not the branch itself, although it is also
        // lowercase by convention).
        let html = try await fetchText(alpineMirror + "/", limit: 512 * 1024).lowercased()
        var branches = Set<String>()
        for token in html.components(separatedBy: "href=\"") {
            let value = token.prefix(while: { $0 != "\"" })
            guard value.hasPrefix("v"), value.count >= 3 else { continue }
            let name = value.hasSuffix("/") ? String(value.dropLast()) : String(value)
            branches.insert(name)
        }
        return branches.sorted { lhs, rhs in
            lhs.compare(rhs, options: .numeric) == .orderedDescending
        }
    }

    static func alpine(branch: String) async throws -> LinuxKitImage {
        let directory = "\(alpineMirror)/\(branch)/releases/aarch64/"
        let html = try await fetchText(directory, limit: 1024 * 1024).lowercased()
        let files = hrefNames(in: html)
        let archives = files.filter { $0.hasPrefix("alpine-minirootfs-") && $0.hasSuffix(".tar.gz") }
        guard let archive = archives.sorted(by: {
            $0.compare($1, options: .numeric) == .orderedAscending
        }).last,
              let checksums = files.first(where: { $0 == archive + ".sha256" })
                ?? files.first(where: { $0 == "SHA256SUMS" }) else {
            throw LinuxKitError.downloadFailed("\(branch): no minirootfs published")
        }
        let sums = try await fetchText(directory + checksums, limit: 64 * 1024)
        guard let digest = checksum(in: sums, for: archive) else {
            throw LinuxKitError.downloadFailed("\(branch): no checksum for \(archive)")
        }
        let version = archive
            .replacingOccurrences(of: "alpine-minirootfs-", with: "")
            .replacingOccurrences(of: "-aarch64.tar.gz", with: "")
        return LinuxKitImage(
            name: "alpine-\(branch.hasPrefix("v") ? String(branch.dropFirst()) : branch)",
            displayName: "Alpine Linux \(version)",
            distribution: "Alpine Linux",
            release: version,
            url: directory + archive,
            sha256: digest,
            sizeBytes: nil
        )
    }

    // MARK: - Linux Containers (LXC)

    /// Resolves the newest published rootfs for a named distro and release.
    /// The mirror's index is date-named; SHA256SUMS lives next to the archive.
    static func latestLXC(distribution: String, release: String) async throws -> LinuxKitImage {
        let base = "https://images.linuxcontainers.org/images/\(distribution)/\(release)/arm64/default/"
        let html = try await fetchText(base, limit: 512 * 1024)
        let dates = directoryNames(in: html).sorted(by: >)
        guard let latest = dates.first else {
            throw LinuxKitError.downloadFailed("\(distribution)/\(release): no ARM64 images published")
        }
        guard let directory = URL(string: base + latest + "/") else {
            throw LinuxKitError.downloadFailed("invalid Linux Containers image URL")
        }
        let sums = try await fetchText(directory.appendingPathComponent("SHA256SUMS").absoluteString,
                                       limit: 64 * 1024)
        guard let digest = checksum(in: sums, for: "rootfs.tar.xz") else {
            throw LinuxKitError.downloadFailed("\(distribution)/\(release): SHA256SUMS has no rootfs.tar.xz")
        }
        let display = "\(distribution.capitalized) \(release)"
        return LinuxKitImage(name: "\(distribution)-\(release)",
                             displayName: display,
                             distribution: distribution.capitalized,
                             release: release,
                             url: directory.appendingPathComponent("rootfs.tar.xz").absoluteString,
                             sha256: digest,
                             sizeBytes: nil)
    }

    static func directoryNames(in html: String) -> [String] {
        html.components(separatedBy: "href=\"").dropFirst().compactMap { token in
            let href = String(token.prefix(while: { $0 != "\"" }))
            guard href.hasSuffix("/"), !href.hasPrefix("../"), href != "./" else { return nil }
            return String(href.dropLast())
        }
    }

    // MARK: - Catalogue documents

    static func loadCatalogue(from urlString: String) async throws -> [LinuxKitImage] {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)),
              url.scheme == "https" || url.scheme == "http" else {
            throw LinuxKitCatalogueError.notHTTP
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LinuxKitCatalogueError.http(http.statusCode)
        }
        guard data.count <= 1024 * 1024 else { throw LinuxKitCatalogueError.tooLarge(data.count) }
        struct Document: Decodable {
            struct Item: Decodable {
                var name: String
                var url: String
                var sha256: String?
                var distribution: String?
                var release: String?
                var size: Int64?
                var displayName: String?
            }
            var images: [Item]
        }
        do {
            let document = try JSONDecoder().decode(Document.self, from: data)
            guard !document.images.isEmpty else { throw LinuxKitCatalogueError.empty }
            return document.images.compactMap { item in
                guard let archiveURL = URL(string: item.url),
                      archiveURL.scheme == "https" || archiveURL.scheme == "http" else { return nil }
                return LinuxKitImage(name: item.name,
                                     displayName: item.displayName ?? item.name,
                                     distribution: item.distribution ?? item.name,
                                     release: item.release ?? "",
                                     url: item.url,
                                     sha256: item.sha256,
                                     sizeBytes: item.size)
            }
        } catch let error as DecodingError {
            throw LinuxKitCatalogueError.malformed(String(describing: error))
        }
    }

    // MARK: - Helpers

    static func hrefNames(in html: String) -> [String] {
        html.components(separatedBy: "href=\"")
            .dropFirst()
            .compactMap { token -> String? in
                let value = String(token.prefix(while: { $0 != "\"" }))
                guard !value.hasPrefix("../"), !value.hasPrefix("/"), !value.hasPrefix("?") else { return nil }
                return value.hasSuffix("/") ? nil : value
            }
    }

    /// `SHA256SUMS` lines are `<digest>  <name>`; a `.sha256` sidecar is the
    /// same or a bare digest.
    static func checksum(in text: String, for filename: String) -> String? {
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let first = fields.first, first.count == 64 else { continue }
            if fields.count == 1 { return String(first).lowercased() }
            let name = fields.last.map(String.init) ?? ""
            if name.hasSuffix(filename) || name == filename || name.hasSuffix("*" + filename) {
                return String(first).lowercased()
            }
        }
        return nil
    }

    static func fetchText(_ urlString: String, limit: Int) async throws -> String {
        guard let url = URL(string: urlString) else { throw LinuxKitCatalogueError.notHTTP }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LinuxKitCatalogueError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard data.count <= limit else { throw LinuxKitCatalogueError.tooLarge(data.count) }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
