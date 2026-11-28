//
//  GitHubRepoSource.swift
//  MinisApp
//
//  [T-plugin-marketplace-github] A GitHub repository as a marketplace source.
//
//  Before this, a source had to be a JSON catalogue URL, and a repository could
//  only be installed one plugin at a time through "Install from URL". Pointing
//  the source list at `github.com/<owner>/<repo>` now works too, resolved in
//  three tiers, cheapest first:
//
//    1. the URL names a catalogue file (`/blob/<branch>/…/plugins.json` or a
//       raw.githubusercontent.com URL) — use it directly;
//    2. the repository contains a catalogue under one of the conventional names
//       (`plugins.json`, `marketplace.json`, `catalog.json`, …) at the root or
//       at the `/tree/<branch>/<path>` the URL points at;
//    3. otherwise the repository's git tree is read once and every directory
//       containing a `plugin.json` becomes an entry. The archive is the
//       repository zip; `subdirectory` tells the installer which folder inside
//       it is the plugin.
//
//  Tier 3 is what makes a multi-plugin repository usable: one request lists the
//  whole tree, instead of a request per candidate directory.
//
//  GitHub's unauthenticated API allows 60 requests an hour per IP, so results
//  are cached in memory for ten minutes and the 403 case says what happened
//  instead of looking like a broken catalogue.
//

import Foundation

// MARK: - URL shapes

/// The parts of a github.com URL that matter here.
struct GitHubRepoRef: Equatable {
    var owner: String
    var repo: String
    /// Branch from `/tree/<branch>/…` or `/blob/<branch>/…`; nil means "ask the
    /// API for the default branch".
    var branch: String?
    /// Directory below the repository root that the URL pointed at.
    var path: String?
    /// Set when the URL named a file (a catalogue), already resolved to raw.
    var fileURL: URL?

    var slug: String { "\(owner)/\(repo)" }

    /// Parse the forms a person actually pastes:
    ///   github.com/o/r
    ///   github.com/o/r.git
    ///   github.com/o/r/tree/main/plugins
    ///   github.com/o/r/blob/main/plugins.json
    ///   raw.githubusercontent.com/o/r/main/plugins.json
    static func parse(_ raw: String) -> GitHubRepoRef? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init).filter { !$0.isEmpty }

        if host == "raw.githubusercontent.com" {
            // /<owner>/<repo>/<branch>/<path…>
            guard parts.count >= 4 else { return nil }
            var ref = GitHubRepoRef(owner: parts[0], repo: stripGit(parts[1]),
                                    branch: parts[2], path: nil, fileURL: nil)
            let filePath = parts.dropFirst(3).joined(separator: "/")
            ref.fileURL = URL(string: "https://raw.githubusercontent.com/\(ref.slug)/\(parts[2])/\(filePath)")
            return ref
        }

        guard host == "github.com" else { return nil }
        guard parts.count >= 2 else { return nil }
        var ref = GitHubRepoRef(owner: parts[0], repo: stripGit(parts[1]),
                                branch: nil, path: nil, fileURL: nil)

        if parts.count >= 4, parts[2] == "tree" || parts[2] == "blob" {
            let kind = parts[2]
            ref.branch = parts[3]
            let rest = parts.dropFirst(4).joined(separator: "/")
            if kind == "blob" {
                guard rest.lowercased().hasSuffix(".json") else { return nil }
                ref.fileURL = URL(string: "https://raw.githubusercontent.com/\(ref.slug)/\(ref.branch ?? "")/\(rest)")
            } else {
                ref.path = rest.isEmpty ? nil : rest
            }
        } else if parts.count == 3, parts[2] == "tree" || parts[2] == "blob" {
            return nil    // /tree without a branch is not a usable source
        }
        return ref
    }

    private static func stripGit(_ value: String) -> String {
        value.hasSuffix(".git") ? String(value.dropLast(4)) : value
    }
}

// MARK: - Resolver

enum GitHubSourceError: LocalizedError, Equatable {
    case notARepo
    case notFound(String)
    case rateLimited
    case httpStatus(Int)
    case noPlugins(String)
    case badTree

    var errorDescription: String? {
        switch self {
        case .notARepo:
            return "That isn't a GitHub repository address."
        case .notFound(let what):
            return "GitHub couldn't find \(what)."
        case .rateLimited:
            return "GitHub is rate-limiting this device (60 API requests an hour without a token). Try again later, or add the repository's catalogue JSON URL directly."
        case .httpStatus(let code):
            return "GitHub answered HTTP \(code)."
        case .noPlugins(let slug):
            return "\(slug) has no plugin.json and no catalogue file, so there is nothing to list."
        case .badTree:
            return "GitHub returned a repository tree this build could not read."
        }
    }
}

/// What a repository resolved to: catalogue URLs to fetch, and/or entries read
/// straight from the repository's tree.
struct GitHubResolvedSource {
    var slug: String
    var branch: String
    var catalogueURLs: [URL] = []
    var entries: [PluginMarketplaceEntry] = []
    var note: String?
}

enum GitHubSourceResolver {
    /// Conventional catalogue names, tried in this order.
    static let catalogueNames = [
        "plugins.json", "plugin-marketplace.json", "marketplace.json",
        "catalog.json", "catalogue.json", "index.json", "plugins/index.json",
    ]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    // MARK: Cache

    private struct CacheEntry {
        let resolved: GitHubResolvedSource
        let at: Date
    }

    private static let cacheTTL: TimeInterval = 600
    private static var cache: [String: CacheEntry] = [:]

    static func cached(_ raw: String) -> GitHubResolvedSource? {
        guard let hit = cache[raw], Date().timeIntervalSince(hit.at) < cacheTTL else { return nil }
        return hit.resolved
    }

    static func remember(_ raw: String, _ resolved: GitHubResolvedSource) {
        cache[raw] = CacheEntry(resolved: resolved, at: Date())
    }

    static func forget(_ raw: String) {
        cache[raw] = nil
    }

    // MARK: Resolve

    static func resolve(_ raw: String) async throws -> GitHubResolvedSource {
        if let hit = cached(raw) { return hit }

        guard let ref = GitHubRepoRef.parse(raw) else { throw GitHubSourceError.notARepo }

        // 1. The URL already names a catalogue file.
        if let fileURL = ref.fileURL {
            let resolved = GitHubResolvedSource(slug: ref.slug, branch: ref.branch ?? "",
                                                catalogueURLs: [fileURL])
            remember(raw, resolved)
            return resolved
        }

        // `??`'s right-hand side is an autoclosure: it cannot be async or
        // throwing, so the branch is resolved explicitly.
        let branch: String
        if let explicit = ref.branch {
            branch = explicit
        } else {
            branch = try await defaultBranch(slug: ref.slug)
        }

        // 2. A catalogue under a conventional name at the URL's directory.
        let prefix = ref.path.map { $0.hasSuffix("/") ? $0 : $0 + "/" } ?? ""
        for name in catalogueNames {
            let candidate = "https://raw.githubusercontent.com/\(ref.slug)/\(branch)/\(prefix)\(name)"
            if let url = URL(string: candidate), await exists(url) {
                let resolved = GitHubResolvedSource(slug: ref.slug, branch: branch, catalogueURLs: [url])
                remember(raw, resolved)
                return resolved
            }
        }

        // 3. Read the tree once and treat every plugin.json as an entry.
        let entries = try await entriesFromTree(ref: ref, branch: branch)
        guard !entries.isEmpty else { throw GitHubSourceError.noPlugins(ref.slug) }
        let resolved = GitHubResolvedSource(
            slug: ref.slug, branch: branch, entries: entries,
            note: "Discovered \(entries.count) plugin(s) in \(ref.slug)@\(branch).")
        remember(raw, resolved)
        return resolved
    }

    // MARK: Steps

    private static func defaultBranch(slug: String) async throws -> String {
        let url = URL(string: "https://api.github.com/repos/\(slug)")!
        let (status, data) = try await get(url)
        if status == 403 || status == 429 { throw GitHubSourceError.rateLimited }
        if status == 404 { throw GitHubSourceError.notFound(slug) }
        guard (200..<300).contains(status) else { throw GitHubSourceError.httpStatus(status) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let branch = object["default_branch"] as? String, !branch.isEmpty else {
            throw GitHubSourceError.badTree
        }
        return branch
    }

    private static func entriesFromTree(ref: GitHubRepoRef, branch: String) async throws -> [PluginMarketplaceEntry] {
        let url = URL(string: "https://api.github.com/repos/\(ref.slug)/git/trees/\(branch)?recursive=1")!
        let (status, data) = try await get(url)
        if status == 403 || status == 429 { throw GitHubSourceError.rateLimited }
        if status == 404 { throw GitHubSourceError.notFound("\(ref.slug)@\(branch)") }
        guard (200..<300).contains(status) else { throw GitHubSourceError.httpStatus(status) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tree = object["tree"] as? [[String: Any]] else {
            throw GitHubSourceError.badTree
        }

        let prefix = ref.path.map { $0.hasSuffix("/") ? $0 : $0 + "/" } ?? ""
        let archive = "https://codeload.github.com/\(ref.slug)/zip/refs/heads/\(branch)"
        guard let archiveURL = URL(string: archive) else { throw GitHubSourceError.badTree }

        var seen = Set<String>()
        var entries: [PluginMarketplaceEntry] = []
        for node in tree {
            guard let path = node["path"] as? String,
                  node["type"] as? String == "blob",
                  path == "plugin.json" || path.hasSuffix("/plugin.json") else { continue }
            guard path.hasPrefix(prefix) else { continue }
            let directory = path == "plugin.json"
                ? ""
                : String(path.dropLast("/plugin.json".count))
            let name = directory.isEmpty
                ? ref.repo
                : (directory as NSString).lastPathComponent
            guard seen.insert(name).inserted else { continue }
            entries.append(PluginMarketplaceEntry(
                id: name,
                name: name,
                version: "",
                description: nil,
                author: ref.owner,
                homepage: "https://github.com/\(ref.slug)\(directory.isEmpty ? "" : "/tree/\(branch)/\(directory)")",
                downloadURL: archiveURL,
                sha256: nil,
                minAppVersion: nil,
                tags: ["github"],
                subdirectory: directory.isEmpty ? nil : directory
            ))
        }
        return entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: HTTP

    private static func get(_ url: URL) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(MinisUserAgent.default, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw GitHubSourceError.httpStatus(-1)
            }
            return (http.statusCode, data)
        } catch let error as GitHubSourceError {
            throw error
        } catch {
            throw GitHubSourceError.notFound(url.absoluteString)
        }
    }

    /// Does this file exist? HEAD is the cheap answer, but raw.githubusercontent
    /// drops HEAD connections often enough to matter, so a failed HEAD is
    /// retried as a one-byte GET before concluding "no".
    private static func exists(_ url: URL) async -> Bool {
        if let status = await status(url, method: "HEAD"), (200..<300).contains(status) {
            return true
        }
        if let status = await status(url, method: "GET", ranged: true) {
            return (200..<300).contains(status)
        }
        return false
    }

    private static func status(_ url: URL, method: String, ranged: Bool = false) async -> Int? {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 12
        request.setValue(MinisUserAgent.default, forHTTPHeaderField: "User-Agent")
        if ranged { request.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return http.statusCode
    }
}
