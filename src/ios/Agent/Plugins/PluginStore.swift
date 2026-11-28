//
//  PluginStore.swift
//  MinisApp
//
//  [T-agent-plugins] Discovery, installation and enablement for agent plugins.
//
//  Plugins live in the app-group `plugins/` directory, bind-mounted into the
//  Shell Container at /var/minis/plugins, so a plugin's own scripts are
//  visible to the guest and the model's tools can run them. One directory per
//  plugin, one plugin.json per directory — see PluginManifest.swift.
//

import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers

/// One installed plugin as the UI and the tool layer see it.
struct InstalledPlugin: Identifiable, Equatable {
    var id: String { manifest.id }
    var manifest: PluginManifest
    /// Host directory holding plugin.json and the plugin's files.
    var directory: URL
    /// Guest path mirror of `directory` (bind-mounted).
    var linuxDirectory: String { "\(PluginStore.linuxRoot)/\(manifest.id)" }
    var isEnabled: Bool
    var installedAt: Date
    /// Set when the directory exists but could not be loaded; such a plugin is
    /// shown with the error and never exposed as a tool.
    var loadError: String?
}

@MainActor
final class PluginStore: ObservableObject {
    static let shared = PluginStore()

    /// Guest directory the plugin directory is mounted at.
    nonisolated static let linuxRoot = "/var/minis/plugins"

    /// Host directory, inside the app group so the FileProvider can reach it
    /// and the shell sees the same files through the bind mount.
    nonisolated static var rootDirectory: URL {
        AIChatViewModel.minisPluginsPersistentDir
    }

    @Published private(set) var plugins: [InstalledPlugin] = []
    /// Bumped whenever the set of enabled tools changes, so a chat view can
    /// rebuild its tool list without polling.
    @Published private(set) var revision: Int = 0

    private let fm = FileManager.default
    nonisolated private static let enabledKeyPrefix = "minis.plugins.enabled."

    private init() {
        ensureRoot()
        reload()
    }

    // MARK: - Loading

    private func ensureRoot() {
        try? fm.createDirectory(at: Self.rootDirectory, withIntermediateDirectories: true)
    }

    /// Re-scan the plugins directory. Safe to call at any time; every state
    /// except the enablement flag is read from disk.
    func reload() {
        ensureRoot()
        var found: [InstalledPlugin] = []
        let entries = (try? fm.contentsOfDirectory(
            at: Self.rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let manifestURL = entry.appendingPathComponent("plugin.json")
            guard fm.fileExists(atPath: manifestURL.path) else { continue }

            let created = (try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            do {
                let data = try Data(contentsOf: manifestURL)
                let manifest = try PluginManifest.parse(jsonData: data)
                if manifest.id != entry.lastPathComponent {
                    throw PluginManifest.ManifestError.invalidField(
                        "id", "must match the folder name “\(entry.lastPathComponent)”")
                }
                if let minimum = manifest.minAppVersion,
                   !PluginVersion.satisfies(current: Self.appVersion, minimum: minimum) {
                    throw PluginManifest.ManifestError.invalidField(
                        "minAppVersion", "this plugin needs Minis \(minimum) or later (this build is \(Self.appVersion))")
                }
                found.append(InstalledPlugin(
                    manifest: manifest,
                    directory: entry,
                    isEnabled: isEnabledOnDisk(manifest.id),
                    installedAt: created,
                    loadError: nil
                ))
            } catch {
                // Keep a broken plugin visible so the user can read the error
                // and delete it, instead of it vanishing without explanation.
                found.append(InstalledPlugin(
                    manifest: Self.placeholderManifest(id: entry.lastPathComponent, name: entry.lastPathComponent),
                    directory: entry,
                    isEnabled: false,
                    installedAt: created,
                    loadError: Self.describe(error)
                ))
            }
        }

        plugins = found.sorted {
            if ($0.loadError == nil) != ($1.loadError == nil) { return $0.loadError == nil }
            return $0.manifest.name.localizedCaseInsensitiveCompare($1.manifest.name) == .orderedAscending
        }
        revision &+= 1
    }

    private static func placeholderManifest(id: String, name: String) -> PluginManifest {
        PluginManifest(
            schemaVersion: 1, id: id, name: name, version: "?", description: "",
            author: "", homepage: nil, minAppVersion: nil, tools: []
        )
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
    }

    // MARK: - Enablement

    func isEnabledOnDisk(_ id: String) -> Bool {
        UserDefaults.standard.object(forKey: Self.enabledKeyPrefix + id) as? Bool ?? true
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKeyPrefix + id)
        if let index = plugins.firstIndex(where: { $0.manifest.id == id }) {
            plugins[index].isEnabled = enabled && plugins[index].loadError == nil
        }
        revision &+= 1
    }

    /// Install from a user-picked item — a `.zip` or a folder — without the
    /// caller having to know which it is.
    ///
    /// [T-plugin-import-robust] The picker hands back a URL owned by another
    /// app's FileProvider (iCloud Drive, Dropbox, a downloaded zip in Files).
    /// Reading one of those is a coordinated XPC round trip, and an uncoordinated
    /// `copyItem` fails outright ("The file couldn't be opened") on providers
    /// that only materialise on demand — which is what made importing look
    /// broken. The security scope is held for the whole copy, and the item's
    /// kind is decided from the item itself rather than from which menu entry
    /// the user tapped (picking a zip under "Import Folder" used to fail with
    /// "plugin.json not found").
    @discardableResult
    func installPickedItem(_ url: URL) throws -> InstalledPlugin {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        // Already inside the plugins directory (the user dropped it there in
        // Files): validate and enable in place instead of copying onto itself.
        if url.deletingLastPathComponent().standardizedFileURL == Self.rootDirectory.standardizedFileURL {
            reload()
            guard let installed = plugins.first(where: { $0.directory.standardizedFileURL == url.standardizedFileURL }),
                  installed.loadError == nil else {
                throw InstallError.invalidArchive(
                    plugins.first { $0.directory.standardizedFileURL == url.standardizedFileURL }?.loadError
                    ?? "That folder could not be read as a plugin.")
            }
            return installed
        }

        let staging = fm.temporaryDirectory.appendingPathComponent("plugin-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        if Self.isZip(url) {
            let local = staging.appendingPathComponent("payload.zip")
            try coordinatedCopy(from: url, to: local)
            return try install(archiveURL: local)
        }
        // Anything else is treated as a folder; `locatePayload` then accepts the
        // plugin.json at its root or one level down.
        try coordinatedCopy(from: url, to: staging.appendingPathComponent("payload", isDirectory: true))
        return try install(payloadDirectory: staging.appendingPathComponent("payload", isDirectory: true))
    }

    /// Install a zip already downloaded into memory (the marketplace path).
    @discardableResult
    /// [T-plugin-marketplace-github] `subdirectory` names the folder inside the
    /// archive that holds plugin.json, for a multi-plugin repository where the
    /// download is the whole repository zip.
    func install(downloadedArchive data: Data, subdirectory: String? = nil) throws -> InstalledPlugin {
        let staging = fm.temporaryDirectory.appendingPathComponent("plugin-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let zip = staging.appendingPathComponent("payload.zip")
        try data.write(to: zip, options: .atomic)
        return try install(archiveURL: zip, subdirectory: subdirectory)
    }

    /// A `.zip` by extension or by content type (a file named `plugin` with a
    /// zip type still counts).
    static func isZip(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "zip" { return true }
        let values = try? url.resourceValues(forKeys: [.contentTypeKey])
        return values?.contentType?.conforms(to: .zip) ?? false
    }

    /// Copy one item out of a possibly remote FileProvider, coordinated so the
    /// provider actually materialises it, with a plain recursive copy as the
    /// fallback for providers that refuse the coordinated fast path.
    private func coordinatedCopy(from source: URL, to destination: URL) throws {
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinatorError) { readable in
            do {
                try fm.copyItem(at: readable, to: destination)
            } catch {
                copyError = error
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let copyError {
            // One retry through a manual walk: some providers answer the
            // coordinated read with a placeholder URL that copyItem cannot open.
            try? fm.removeItem(at: destination)
            try Self.copyTree(from: source, to: destination)
        }
    }

    /// Depth-first copy that tolerates a provider materialising files lazily.
    static func copyTree(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let isDir = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if !isDir {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: destination)
            return
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey],
                                                   options: [])
        for child in children {
            try copyTree(from: child, to: destination.appendingPathComponent(child.lastPathComponent))
        }
    }

    // MARK: - Install / remove

    enum InstallError: LocalizedError {
        case pluginJSONNotFound
        case alreadyInstalled(String)
        case invalidArchive(String)

        var errorDescription: String? {
            switch self {
            case .pluginJSONNotFound:
                return "The archive does not contain a plugin.json."
            case .alreadyInstalled(let id):
                return "A plugin with id “\(id)” is already installed."
            case .invalidArchive(let detail):
                return detail
            }
        }
    }

    /// Install from a .zip: the archive must contain plugin.json either at its
    /// root or inside a single top-level folder.
    @discardableResult
    func install(archiveURL: URL, replacing: Bool = true, subdirectory: String? = nil) throws -> InstalledPlugin {
        let staging = fm.temporaryDirectory.appendingPathComponent("plugin-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try BackupZipExtractor.extract(archiveURL, to: staging)
        if let subdirectory, !subdirectory.isEmpty {
            let target = try Self.directory(inExtracted: staging, subdirectory: subdirectory)
            return try install(payloadDirectory: target, replacing: replacing)
        }
        return try install(payloadDirectory: staging, replacing: replacing)
    }

    /// Resolve `subdirectory` inside an extracted archive: step into the single
    /// top-level folder GitHub wraps everything in (`<repo>-<branch>/`), then
    /// follow the components. Every component must be a plain relative name —
    /// the value comes from a catalogue, i.e. from outside the app.
    nonisolated static func directory(inExtracted root: URL, subdirectory: String) throws -> URL {
        let fm = FileManager.default
        var base = root
        if !fm.fileExists(atPath: root.appendingPathComponent("plugin.json").path) {
            let children = (try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )) ?? []
            let dirs = children.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && !$0.lastPathComponent.hasPrefix("__MACOSX")
            }
            if dirs.count == 1, let only = dirs.first { base = only }
        }
        for component in subdirectory.split(separator: "/") {
            let part = String(component)
            guard part != ".", part != "..", !part.hasPrefix("\\") else {
                throw InstallError.invalidArchive(
                    "The catalogue's subdirectory is not a relative path inside the archive.")
            }
            base.appendPathComponent(part, isDirectory: true)
        }
        guard fm.fileExists(atPath: base.appendingPathComponent("plugin.json").path) else {
            throw InstallError.pluginJSONNotFound
        }
        return base
    }

    /// Install from an already-unpacked directory (used by the zip path and by
    /// tests).
    @discardableResult
    func install(payloadDirectory: URL, replacing: Bool = true) throws -> InstalledPlugin {
        let source = try locatePayload(in: payloadDirectory)
        let manifestURL = source.appendingPathComponent("plugin.json")
        guard fm.fileExists(atPath: manifestURL.path) else { throw InstallError.pluginJSONNotFound }

        let manifest = try PluginManifest.parse(jsonData: Data(contentsOf: manifestURL))
        if let minimum = manifest.minAppVersion,
           !PluginVersion.satisfies(current: Self.appVersion, minimum: minimum) {
            throw PluginManifest.ManifestError.invalidField(
                "minAppVersion", "this plugin needs Minis \(minimum) or later (this build is \(Self.appVersion))")
        }

        ensureRoot()
        let destination = Self.rootDirectory.appendingPathComponent(manifest.id, isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            guard replacing else { throw InstallError.alreadyInstalled(manifest.id) }
            // Replace as a whole so files deleted from the new version do not
            // linger from the old one.
            let retired = Self.rootDirectory.appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
            try fm.moveItem(at: destination, to: retired)
            do {
                try fm.copyItem(at: source, to: destination)
                try? fm.removeItem(at: retired)
            } catch {
                try? fm.moveItem(at: retired, to: destination)
                throw error
            }
        } else {
            try fm.copyItem(at: source, to: destination)
        }

        // Executable bits do not survive ZIP reliably; give scripts the bit
        // back when the manifest ships them as commands. Harmless otherwise.
        try? Self.markScriptsExecutable(in: destination)

        reload()
        guard let installed = plugins.first(where: { $0.manifest.id == manifest.id }) else {
            throw InstallError.invalidArchive("The plugin was copied but could not be read back.")
        }
        return installed
    }

    /// The payload is the directory that directly contains plugin.json: the
    /// archive root, or one level down when the zip wrapped everything in a
    /// folder (the common GitHub "Download ZIP" layout).
    private func locatePayload(in root: URL) throws -> URL {
        if fm.fileExists(atPath: root.appendingPathComponent("plugin.json").path) { return root }
        let children = (try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        let dirs = children.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        for dir in dirs where fm.fileExists(atPath: dir.appendingPathComponent("plugin.json").path) {
            return dir
        }
        // macOS ZIPs carry a __MACOSX sibling; ignore it and any other noise.
        let candidates = dirs.filter { !$0.lastPathComponent.hasPrefix("__MACOSX") }
        if candidates.count == 1, let only = candidates.first {
            return try locatePayload(in: only)
        }
        throw InstallError.pluginJSONNotFound
    }

    private static func markScriptsExecutable(in directory: URL) throws {
        let fm = FileManager.default
        guard let files = fm.enumerator(at: directory, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in files {
            guard ["sh", "py", "js", "rb", "pl"].contains(url.pathExtension.lowercased()) else { continue }
            try? fm.setAttributes([FileAttributeKey.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    func remove(id: String) throws {
        let destination = Self.rootDirectory.appendingPathComponent(id, isDirectory: true)
        guard fm.fileExists(atPath: destination.path) else { return }
        try fm.removeItem(at: destination)
        UserDefaults.standard.removeObject(forKey: Self.enabledKeyPrefix + id)
        Self.settingsLock.lock()
        SecItemDelete(Self.secretQuery(id) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: Self.settingsKeyPrefix + id)
        Self.settingsLock.unlock()
        reload()
    }

    // MARK: - Plugin settings (schemaVersion 2)  [T-plugins-v2]

    /// UserDefaults map prefix for a plugin's setting values.
    nonisolated private static let settingsKeyPrefix = "minis.plugins.settings."

    // Serialize migration, reads and writes across the UI and agent workers.
    nonisolated private static let settingsLock = NSRecursiveLock()

    nonisolated private static func secretQuery(_ pluginId: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.openminis.plugin.settings",
         kSecAttrAccount as String: pluginId]
    }

    nonisolated private static func readSecrets(_ pluginId: String) -> [String: String]? {
        var query = secretQuery(pluginId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    nonisolated private static func writeSecrets(_ values: [String: String], pluginId: String) -> Bool {
        guard let data = try? JSONEncoder().encode(values) else { return false }
        let query = secretQuery(pluginId)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    nonisolated static func storedSettings(for pluginId: String) -> [String: String] {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        let defaults = UserDefaults.standard
        let storageKey = settingsKeyPrefix + pluginId
        var plain = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        guard let manifest = manifest(for: pluginId) else { return [:] }
        let secretKeys = Set(manifest.settings.filter { $0.isSecret }.map { $0.key })
        guard var secrets = readSecrets(pluginId) else {
            return plain.filter { !secretKeys.contains($0.key) }
        }
        var migrated = plain
        for key in secretKeys {
            if let old = migrated.removeValue(forKey: key), secrets[key] == nil {
                secrets[key] = old
            }
        }
        if migrated != plain, writeSecrets(secrets, pluginId: pluginId) {
            defaults.set(migrated, forKey: storageKey)
            plain = migrated
        }
        var result = plain.filter { !secretKeys.contains($0.key) }
        for (key, value) in secrets where secretKeys.contains(key) { result[key] = value }
        return result
    }

    nonisolated static func resolvedSettings(for pluginId: String, manifest: PluginManifest) -> [String: String] {
        var values: [String: String] = [:]
        for spec in manifest.settings { values[spec.key] = spec.defaultValue }
        for (key, value) in storedSettings(for: pluginId) where values[key] != nil {
            values[key] = value
        }
        return values
    }

    func setSetting(_ key: String, value: String, for pluginId: String) {
        updateSetting(key, value: value, pluginId: pluginId)
    }

    func resetSetting(_ key: String, for pluginId: String) {
        updateSetting(key, value: nil, pluginId: pluginId)
    }

    private func updateSetting(_ key: String, value: String?, pluginId: String) {
        Self.settingsLock.lock()
        defer { Self.settingsLock.unlock() }
        guard let spec = Self.manifest(for: pluginId)?.settings.first(where: { $0.key == key }) else { return }
        _ = Self.storedSettings(for: pluginId)
        let storageKey = Self.settingsKeyPrefix + pluginId
        var plain = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        if spec.isSecret {
            guard var secrets = Self.readSecrets(pluginId) else { return }
            secrets[key] = value
            guard Self.writeSecrets(secrets, pluginId: pluginId) else { return }
            plain.removeValue(forKey: key)
        } else {
            plain[key] = value
        }
        UserDefaults.standard.set(plain, forKey: storageKey)
        objectWillChange.send()
        revision &+= 1
    }

    nonisolated static func manifest(for pluginId: String) -> PluginManifest? {
        let url = AIChatViewModel.minisPluginsPersistentDir
            .appendingPathComponent(pluginId, isDirectory: true)
            .appendingPathComponent("plugin.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PluginManifest.parse(jsonData: data)
    }

    /// The complete environment a plugin's tool commands receive, as ordered
    /// `KEY=VALUE` pairs (ordered so the generated shell script is stable and
    /// diffable, which matters when debugging a plugin over SSH).
    ///
    /// Contents: the manifest's literal `env`, then one variable per declared
    /// setting (`MINIS_SETTING_<key>`), and — for a setting the user has not
    /// filled in and whose default is empty — the companion
    /// `MINIS_SETTING_<key>_UNRESOLVED=1` so a command can fail with a useful
    /// message instead of silently sending an empty API key.
    nonisolated static func environment(for pluginId: String) -> [(key: String, value: String)] {
        guard let manifest = manifest(for: pluginId) else { return [] }
        var pairs: [(String, String)] = []
        for key in manifest.env.keys.sorted() {
            pairs.append((key, manifest.env[key] ?? ""))
        }
        let resolved = resolvedSettings(for: pluginId, manifest: manifest)
        for spec in manifest.settings.sorted(by: { $0.key < $1.key }) {
            let value = resolved[spec.key] ?? spec.defaultValue
            pairs.append((spec.variableName, value))
            if value.isEmpty {
                pairs.append((spec.variableName + "_UNRESOLVED", "1"))
            }
        }
        return pairs
    }

    // MARK: - Tool exposure

    /// The plugin tools the current settings expose to the agent. Errors and
    /// disabled plugins are filtered out; duplicate names across plugins are
    /// resolved first-one-wins with a logged warning.
    nonisolated static func enabledToolSpecs() -> [(pluginId: String, pluginName: String, linuxDirectory: String, tool: PluginToolSpec)] {
        // Read the enablement flags without touching the MainActor store: this
        // runs while building a request, off the UI actor.
        let fm = FileManager.default
        let root = AIChatViewModel.minisPluginsPersistentDir
        guard let entries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [(String, String, String, PluginToolSpec)] = []
        var claimedNames = Set<String>()
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let data = try? Data(contentsOf: entry.appendingPathComponent("plugin.json")),
                  let manifest = try? PluginManifest.parse(jsonData: data),
                  manifest.id == entry.lastPathComponent else { continue }
            let enabled = UserDefaults.standard.object(forKey: enabledKeyPrefix + manifest.id) as? Bool ?? true
            guard enabled else { continue }
            for tool in manifest.tools {
                guard claimedNames.insert(tool.name).inserted else {
                    AppLogger(category: "Plugins").warning(
                        "[T-agent-plugins] tool “\(tool.name)” from \(manifest.id) shadowed by another plugin; skipped")
                    continue
                }
                result.append((manifest.id, manifest.name, "\(linuxRoot)/\(manifest.id)", tool))
            }
        }
        return result
    }

    /// Provider-neutral definitions for the tools above.
    nonisolated static func toolDefinitions() -> [AgentToolDefinition] {
        enabledToolSpecs().map { entry in
            var params: [String: AgentToolParam] = [:]
            for (key, spec) in entry.tool.parameters {
                let type: AgentParamType
                switch spec.type {
                case "integer": type = .integer
                case "boolean": type = .boolean
                case "array": type = .array
                default: type = .string
                }
                var description = spec.description
                if spec.type == "number" {
                    description = description.isEmpty
                        ? "A number (decimal allowed)."
                        : description + " (number; decimals allowed)"
                }
                let schema: AgentSchemaNode? = spec.type == "array"
                    ? .array(description: spec.description.isEmpty ? nil : spec.description,
                             items: Self.schemaNode(for: spec.items ?? "string"))
                    : nil
                params[key] = AgentToolParam(type: type, description: description,
                                             enumValues: spec.enumValues, schema: schema)
            }
            let prefix = "Plugin “\(entry.pluginName)”: "
            return AgentToolDefinition(
                name: entry.tool.name,
                description: prefix + entry.tool.description,
                parameters: params,
                required: entry.tool.required,
                propertyOrdering: entry.tool.parameters.keys.sorted()
            )
        }
    }

    private nonisolated static func schemaNode(for type: String) -> AgentSchemaNode {
        switch type {
        case "integer": return .integer(description: nil)
        case "boolean": return .boolean(description: nil)
        default: return .string(description: nil)
        }
    }

    /// Resolve a tool name to its owning plugin and spec at call time. The
    /// name is re-resolved (not captured when the request was built) so a
    /// plugin uninstalled mid-turn cannot be executed.
    nonisolated static func resolveTool(named name: String) -> (pluginId: String, linuxDirectory: String, tool: PluginToolSpec)? {
        guard let entry = enabledToolSpecs().first(where: { $0.tool.name == name }) else { return nil }
        return (entry.pluginId, entry.linuxDirectory, entry.tool)
    }
}
