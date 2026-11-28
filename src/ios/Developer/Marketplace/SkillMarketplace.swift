//
//  SkillMarketplace.swift
//  MinisApp
//
//  [T-skill-marketplace] A skills catalogue, built the same way as the plugin
//  marketplace so the two behave identically from the user's point of view:
//
//    • a "source" is an https URL that serves a JSON catalogue;
//    • any number of sources can be added, and the merged list is what the UI
//      shows, so the catalogue is expandable without shipping an app update;
//    • a catalogue entry points at a SKILL.md on GitHub (a blob URL, a raw
//      URL, or a repo/tree URL), which is downloaded and imported through
//      SkillStore's existing, already-tested import path — the marketplace
//      never writes skill files itself.
//
//  Catalogue format (extra keys are ignored, and both `skills` and `entries`
//  are accepted as the array name so a hand-written catalogue is hard to get
//  wrong):
//
//      {
//        "skills": [
//          {
//            "id": "pdf-tools",
//            "name": "PDF Tools",
//            "description": "Extract, merge and OCR PDFs.",
//            "author": "OpenMinis",
//            "url": "https://github.com/OpenMinis/MinisSkills/blob/main/skills/pdf/SKILL.md",
//            "version": "1.2.0",
//            "tags": ["documents"]
//          }
//        ]
//      }
//
//  Everything in a catalogue is untrusted input: an entry cannot make the app
//  install anything except a SKILL.md that the normal importer would also
//  accept, and only https URLs are followed.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Entry

struct SkillMarketplaceEntry: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var version: String?
    var description: String?
    var author: String?
    var homepage: String?
    /// Where SKILL.md lives. GitHub blob / raw / tree URLs are all accepted by
    /// `SkillStore.importFromGitHub`.
    var skillURL: URL
    var tags: [String]?
    var minAppVersion: String?

    var host: String { skillURL.host ?? "" }

    init(id: String, name: String, version: String? = nil, description: String? = nil,
         author: String? = nil, homepage: String? = nil, skillURL: URL, tags: [String]? = nil,
         minAppVersion: String? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.homepage = homepage
        self.skillURL = skillURL
        self.tags = tags
        self.minAppVersion = minAppVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, author, homepage, tags, minAppVersion
        case url, skillURL, skill_url, downloadURL, download_url
    }

    /// Tolerant by design: catalogues are hand-written JSON and a strict
    /// decoder turns a harmless key-name variation into "no skills found".
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = try c.decodeIfPresent(String.self, forKey: .name)
        // Key-name variants are tried one at a time on purpose: a single `??`
        // chain of five `try?` calls made this initializer expensive enough for
        // the type checker to give up ("unable to type-check in reasonable
        // time"), which is a build failure, not a warning.
        var urlString: String?
        for key in [CodingKeys.url, .skillURL, .skill_url, .downloadURL, .download_url] {
            if let value = try? c.decodeIfPresent(String.self, forKey: key) {
                urlString = value
                break
            }
        }
        guard let urlString, let url = URL(string: urlString), url.host != nil else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: c,
                                                   debugDescription: "An entry has no usable url.")
        }
        self.skillURL = url
        self.name = (rawName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.deletingLastPathComponent().lastPathComponent
        let rawID = try c.decodeIfPresent(String.self, forKey: .id)
        self.id = (rawID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.slug(from: name)
        self.version = try c.decodeIfPresent(String.self, forKey: .version)
        self.description = try c.decodeIfPresent(String.self, forKey: .description)
        self.author = try c.decodeIfPresent(String.self, forKey: .author)
        self.homepage = try c.decodeIfPresent(String.self, forKey: .homepage)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags)
        self.minAppVersion = try c.decodeIfPresent(String.self, forKey: .minAppVersion)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(version, forKey: .version)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encodeIfPresent(homepage, forKey: .homepage)
        try c.encode(skillURL.absoluteString, forKey: .url)
        try c.encodeIfPresent(tags, forKey: .tags)
        try c.encodeIfPresent(minAppVersion, forKey: .minAppVersion)
    }

    static func slug(from raw: String) -> String {
        let allowed = raw.lowercased().map { ch -> Character in
            (ch.isLetter || ch.isNumber) ? ch : "-"
        }
        var slug = String(allowed)
        while slug.contains("--") { slug = slug.replacingOccurrences(of: "--", with: "-") }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.isEmpty { slug = "skill-\(abs(raw.hashValue))" }
        return String(slug.prefix(64))
    }
}

// MARK: - Catalogue

struct SkillMarketplaceCatalog: Decodable {
    var skills: [SkillMarketplaceEntry]

    private enum CodingKeys: String, CodingKey {
        case skills, entries, items
    }

    /// Wrapper that turns "this one entry is malformed" into nil instead of
    /// failing the whole catalogue. Catalogues are hand-written and served by
    /// third parties; one bad row must not hide the other forty.
    private struct LossyEntry: Decodable {
        let value: SkillMarketplaceEntry?
        init(from decoder: Decoder) throws {
            value = try? SkillMarketplaceEntry(from: decoder)
        }
    }

    init(skills: [SkillMarketplaceEntry]) {
        self.skills = skills
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decoded: [LossyEntry] = (try? c.decodeIfPresent([LossyEntry].self, forKey: .skills)).flatMap { $0 }
            ?? (try? c.decodeIfPresent([LossyEntry].self, forKey: .entries)).flatMap { $0 }
            ?? (try? c.decodeIfPresent([LossyEntry].self, forKey: .items)).flatMap { $0 }
            ?? []
        self.skills = decoded.compactMap(\.value).filter { $0.skillURL.host != nil }
    }
}

// MARK: - Store

@MainActor
final class SkillMarketplace: ObservableObject {
    static let shared = SkillMarketplace()

    enum MarketError: LocalizedError {
        case badSourceURL
        case notHTTPS
        case httpStatus(Int)
        case emptyCatalogue(URL)
        case entryRequiresNewerApp(String)
        case offline(String)

        var errorDescription: String? {
            switch self {
            case .badSourceURL: return "That doesn't look like a web address."
            case .notHTTPS: return "A catalogue source must use https."
            case .httpStatus(let code): return "The server answered HTTP \(code)."
            case .emptyCatalogue(let url):
                return "\(url.host ?? "The source") answered, but the catalogue had no skills in it."
            case .entryRequiresNewerApp(let v): return "This skill needs Minis \(v) or later."
            case .offline(let detail): return "Couldn't reach the catalogue: \(detail)"
            }
        }
    }

    private static let sourcesKey = "minis.skills.marketplaceSources"

    /// Catalogue URLs the user added. Persisted, https-only, order preserved
    /// (earlier sources win on an id collision, so the user's own priority
    /// order is meaningful).
    @Published private(set) var sources: [URL] = []
    @Published private(set) var entries: [SkillMarketplaceEntry] = []
    @Published private(set) var isLoading = false
    @Published private(set) var installing: Set<String> = []
    @Published private(set) var lastError: String?
    @Published private(set) var sourceErrors: [URL: String] = [:]
    /// Ids of skills that are already in SkillStore, so the list can show
    /// "Installed" instead of a button that silently overwrites.
    @Published private(set) var installedIDs: Set<String> = []

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }()

    private init() {
        sources = Self.loadSources()
    }

    // MARK: Sources

    private static func loadSources() -> [URL] {
        let raw = UserDefaults.standard.stringArray(forKey: Self.sourcesKey) ?? []
        return raw.compactMap { URL(string: $0) }.filter { $0.scheme?.lowercased() == "https" }
    }

    private func persistSources() {
        UserDefaults.standard.set(sources.map(\.absoluteString), forKey: Self.sourcesKey)
    }

    @discardableResult
    func addSource(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.host != nil else {
            lastError = MarketError.badSourceURL.errorDescription
            return false
        }
        guard url.scheme?.lowercased() == "https" else {
            lastError = MarketError.notHTTPS.errorDescription
            return false
        }
        guard !sources.contains(url) else { return true }
        sources.append(url)
        persistSources()
        lastError = nil
        return true
    }

    func removeSource(_ url: URL) {
        sources.removeAll { $0 == url }
        sourceErrors[url] = nil
        persistSources()
    }

    // MARK: Fetch

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        lastError = nil
        sourceErrors = [:]
        defer { isLoading = false }

        var merged: [SkillMarketplaceEntry] = []
        var indexByID: [String: Int] = [:]
        for source in sources {
            do {
                let catalog = try await fetchCatalog(from: source)
                for entry in catalog.skills {
                    if let existing = indexByID[entry.id] {
                        // Same id twice: keep the higher version, so a newer
                        // entry in a lower-priority source still wins.
                        let incumbent = merged[existing]
                        if let new = entry.version, let old = incumbent.version,
                           PluginVersion.compare(new, old) == .orderedDescending {
                            merged[existing] = entry
                        }
                    } else {
                        indexByID[entry.id] = merged.count
                        merged.append(entry)
                    }
                }
            } catch {
                sourceErrors[source] = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
        entries = merged.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if merged.isEmpty, !sources.isEmpty, let first = sourceErrors.values.first,
           sourceErrors.count == sources.count {
            lastError = first
        }
        refreshInstalledIDs()
    }

    private func fetchCatalog(from url: URL) async throws -> SkillMarketplaceCatalog {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(MinisUserAgent.default, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw MarketError.offline(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw MarketError.httpStatus(http.statusCode)
        }
        let catalog = try JSONDecoder().decode(SkillMarketplaceCatalog.self, from: data)
        guard !catalog.skills.isEmpty else { throw MarketError.emptyCatalogue(url) }
        return catalog
    }

    // MARK: Install

    func refreshInstalledIDs() {
        installedIDs = Set(SkillStore.shared.skills.map(\.id))
    }

    /// Import one catalogue entry. Throws with a user-readable message on
    /// failure; the store is reloaded on success so the skills screen shows it
    /// immediately.
    @discardableResult
    func install(_ entry: SkillMarketplaceEntry) async throws -> Skill {
        if let minimum = entry.minAppVersion,
           !PluginVersion.satisfies(current: PluginStore.appVersion, minimum: minimum) {
            throw MarketError.entryRequiresNewerApp(minimum)
        }
        installing.insert(entry.id)
        defer { installing.remove(entry.id) }

        let skill = try await SkillStore.shared.importFromGitHub(urlString: entry.skillURL.absoluteString)
        SkillStore.shared.reload()
        refreshInstalledIDs()
        return skill
    }
}
