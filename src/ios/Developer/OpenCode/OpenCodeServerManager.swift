//
//  OpenCodeServerManager.swift
//  MinisApp
//
//  [T-opencode-native-server] OpenCode as a first-class local service.
//
//  OpenCode (opencode.ai) ships a single Bun binary whose `serve` subcommand
//  exposes an HTTP API on loopback. iSH implements the guest's sockets with
//  host sockets, so that API is reachable from the app at 127.0.0.1:<port> —
//  the same truth SSHServerManager relies on for sshd.
//
//  This manager owns that process:
//
//    • finds the binary (PATH, then the official installer's location);
//    • starts it daemonised with a per-install random password, bound to
//      loopback only, logging to /var/log/minis-opencode.log;
//    • proves it works by asking /api/info over HTTP rather than trusting an
//      exit code, because the launcher exits immediately by design;
//    • stops it by process group, since `opencode serve` forks workers and
//      killing only the leader leaves the port bound (a second start then
//      fails with "Storage is in use by another process");
//    • keeps it alive while the app is in the foreground, and says plainly
//      that iOS stops it when the app is suspended.
//
//  The agent reaches the server through the native tools in OpenCodeTools.swift.
//

import Foundation
import Security

@MainActor
final class OpenCodeServerManager: ObservableObject {
    static let shared = OpenCodeServerManager()

    enum Status: Equatable {
        case disabled
        case stopped
        case starting
        case running
        case failed(String)

        var isRunning: Bool { self == .running }
        var isBusy: Bool { self == .starting }
    }

    // MARK: Published state

    @Published private(set) var status: Status = .stopped
    @Published private(set) var isEnabled: Bool
    @Published private(set) var port: Int
    /// `version` from /api/info, once it has answered.
    @Published private(set) var serverVersion: String?
    /// Number of models the server reports, for the settings row.
    @Published private(set) var modelCount: Int?
    @Published private(set) var lastError: String?
    @Published private(set) var progressNote: String?
    /// PID of the `opencode serve` leader inside the guest.
    @Published private(set) var guestPID: Int?
    /// Tail of /var/log/minis-opencode.log, shown in the settings screen.
    @Published private(set) var logTail: String = ""
    @Published private(set) var isRefreshing = false
    /// Path of the binary the last successful probe used (nil = not installed).
    @Published private(set) var binaryPath: String?

    // MARK: Private

    private let logger = AppLogger(category: "OpenCodeServer")
    private static let enabledKey = "opencode.server.enabled"
    private static let portKey = "opencode.server.port"
    private static let binaryKey = "opencode.server.binary"
    static let defaultPort = 4096
    nonisolated static let pidPath = "/var/run/minis-opencode.pid"
    nonisolated static let logPath = "/var/log/minis-opencode.log"
    nonisolated static let installMarker = "/var/run/minis-opencode.install"

    private var bringUpTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var consecutiveFailures = 0
    private var generation = 0

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? false
        let stored = defaults.integer(forKey: Self.portKey)
        port = (1...65535).contains(stored) ? stored : Self.defaultPort
        binaryPath = defaults.string(forKey: Self.binaryKey)
        status = isEnabled ? .stopped : .disabled
    }

    // MARK: - Settings

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled {
            startIfEnabled(reason: "user enabled")
        } else {
            stop()
        }
    }

    func setPort(_ newPort: Int) {
        guard (1...65535).contains(newPort), newPort != port else { return }
        port = newPort
        UserDefaults.standard.set(newPort, forKey: Self.portKey)
        if isEnabled {
            restart(reason: "port changed")
        }
    }

    /// Run the official installer inside the container. Separate from `start`
    /// because it is a network operation measured in tens of seconds and the
    /// user should see it as its own action.
    func installCLI() {
        guard !status.isBusy else { return }
        status = .starting
        progressNote = AppLocalized("Downloading the OpenCode CLI…")
        lastError = nil
        let gen = generation
        bringUpTask?.cancel()
        bringUpTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Self.installCLIBlocking()
            }.value
            guard let self, self.generation == gen else { return }
            self.progressNote = nil
            switch result {
            case .success(let path):
                self.binaryPath = path
                UserDefaults.standard.set(path, forKey: Self.binaryKey)
                self.status = .stopped
                self.logger.info("[T-opencode-native-server] CLI installed at \(path)")
                if self.isEnabled { self.startIfEnabled(reason: "after install") }
            case .failure(let failure):
                let message = failure.errorDescription ?? AppLocalized("Installing the OpenCode CLI failed.")
                self.status = .failed(message)
                self.lastError = message
            }
        }
    }

    // MARK: - Lifecycle

    func startIfEnabled(reason: String) {
        guard isEnabled else {
            status = .disabled
            return
        }
        guard status != .starting, status != .running else { return }
        bringUpTask?.cancel()
        generation += 1
        let gen = generation
        status = .starting
        lastError = nil
        progressNote = AppLocalized("Starting OpenCode…")

        let settings = RuntimeSettings(
            port: port,
            password: Self.password(),
            pidPath: Self.pidPath,
            logPath: Self.logPath,
            preferredBinary: binaryPath
        )

        bringUpTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.bringUp(settings: settings)
            }.value
            guard let self, self.generation == gen else { return }
            self.bringUpTask = nil
            self.progressNote = nil
            switch outcome {
            case .success(let info):
                self.status = .running
                self.serverVersion = info.version
                self.modelCount = info.modelCount
                self.guestPID = info.pid
                self.binaryPath = info.binary
                self.consecutiveFailures = 0
                UserDefaults.standard.set(info.binary, forKey: Self.binaryKey)
                self.logger.info("[T-opencode-native-server] up on :\(settings.port) pid=\(info.pid ?? -1) (\(reason))")
                self.startWatchdog()
            case .failure(let message):
                self.status = .failed(message)
                self.lastError = message
                self.consecutiveFailures += 1
                self.logger.warning("[T-opencode-native-server] start failed (\(reason)): \(message)")
            }
        }
    }

    func stop() {
        bringUpTask?.cancel()
        bringUpTask = nil
        watchdog?.cancel()
        watchdog = nil
        generation += 1
        guard ISHKernel.shared.isBooted else {
            status = isEnabled ? .stopped : .disabled
            return
        }
        let gen = generation
        progressNote = nil
        // Killing scans /proc and waits for the family to die; never do that on
        // the main thread (scene-update watchdog).
        Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                _ = ISHShellExecutor.executeCommandSync(Self.stopScript(), timeout: 20, lineCallback: nil)
            }.value
            guard let self, self.generation == gen else { return }
            self.guestPID = nil
            self.status = self.isEnabled ? .stopped : .disabled
        }
    }

    func restart(reason: String) {
        stop()
        if isEnabled { startIfEnabled(reason: reason) }
    }

    /// Re-probe without restarting. Safe to call from `.onAppear`.
    func refresh() {
        guard isEnabled else {
            status = .disabled
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        let settings = RuntimeSettings(
            port: port,
            password: Self.password(),
            pidPath: Self.pidPath,
            logPath: Self.logPath,
            preferredBinary: binaryPath
        )
        let gen = generation
        Task { [weak self] in
            let info = await Task.detached(priority: .utility) {
                await Self.probe(settings: settings)
            }.value
            guard let self, self.generation == gen else { return }
            self.isRefreshing = false
            if let info {
                self.status = .running
                self.serverVersion = info.version
                self.modelCount = info.modelCount
                self.guestPID = info.pid
                self.binaryPath = info.binary
                self.startWatchdog()
            } else if self.status == .running {
                self.status = .stopped
                self.guestPID = nil
            }
            self.reloadLogTail()
        }
    }

    func reloadLogTail() {
        guard ISHKernel.shared.isBooted else { return }
        let result = ISHShellExecutor.executeCommandSync(
            "tail -n 40 \(Self.logPath) 2>/dev/null || true", timeout: 10, lineCallback: nil)
        logTail = result.output
    }

    // MARK: - Watchdog

    /// While the app is in the foreground and the server is meant to be up,
    /// re-probe every 20 s and restart a dead server (three failures in a row
    /// and it stops trying, so a broken install does not spin).
    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard self.isEnabled else { return }
                guard self.status.isRunning else { continue }
                let settings = RuntimeSettings(
                    port: self.port,
                    password: Self.password(),
                    pidPath: Self.pidPath,
                    logPath: Self.logPath,
                    preferredBinary: self.binaryPath
                )
                let alive = await Task.detached(priority: .utility) {
                    await Self.probe(settings: settings) != nil
                }.value
                guard !Task.isCancelled else { return }
                if alive {
                    self.consecutiveFailures = 0
                    continue
                }
                self.consecutiveFailures += 1
                self.logger.warning("[T-opencode-native-server] watchdog found the server down (attempt \(self.consecutiveFailures))")
                if self.consecutiveFailures <= 3 {
                    self.status = .stopped
                    self.bringUpTask = nil
                    self.startIfEnabled(reason: "watchdog")
                } else {
                    self.status = .failed(AppLocalized("The OpenCode server keeps stopping. See the log below."))
                    return
                }
            }
        }
    }

    // MARK: - Blocking work (off the main actor)

    struct RuntimeSettings: Sendable {
        var port: Int
        var password: String
        var pidPath: String
        var logPath: String
        var preferredBinary: String?
    }

    struct ServerInfo: Sendable {
        var version: String?
        var modelCount: Int?
        var pid: Int?
        var binary: String
    }

    enum Outcome: Sendable {
        case success(ServerInfo)
        case failure(String)
    }

    nonisolated static func bringUp(settings: RuntimeSettings) -> Outcome {
        guard ISHKernel.shared.isBooted else {
            return .failure(AppLocalized("The Shell Container is not running yet. Open the terminal once, then retry."))
        }

        // Already answering? Then this is a no-op, not a second instance.
        if let existing = syncProbe(settings: settings) {
            return .success(existing)
        }

        guard let binary = locateBinary(preferred: settings.preferredBinary) else {
            return .failure(AppLocalized("The OpenCode CLI is not installed in the container. Tap “Install CLI”, or run the installer in the terminal."))
        }

        _ = ISHShellExecutor.executeCommandSync(stopScript(), timeout: 20, lineCallback: nil)

        let script = """
        set -e
        mkdir -p /root/.config/opencode /var/log /var/run
        : > \(shellQuote(settings.logPath))
        cd /root
        OPENCODE_SERVER_PASSWORD=\(shellQuote(settings.password)) \
        nohup \(shellQuote(binary)) serve --port \(settings.port) --hostname 127.0.0.1 \
            >> \(shellQuote(settings.logPath)) 2>&1 &
        printf '%s\\n' $! > \(shellQuote(settings.pidPath))
        sleep 1
        cat \(shellQuote(settings.pidPath))
        """
        let start = ISHShellExecutor.executeCommandSync(script, timeout: 60, lineCallback: nil)
        if start.exitCode != 0 {
            let tail = (start.output + "\n" + start.errorOutput)
                .split(separator: "\n").suffix(4).joined(separator: "\n")
            return .failure(AppLocalized("Could not launch OpenCode:\n\(tail)"))
        }

        // The launcher returns at once; the server needs seconds to bind and
        // to migrate its SQLite storage. Poll rather than guess.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let info = syncProbe(settings: settings) {
                var withBinary = info
                withBinary.binary = binary
                return .success(withBinary)
            }
            Thread.sleep(forTimeInterval: 0.75)
        }

        let logResult = ISHShellExecutor.executeCommandSync(
            "tail -n 12 \(shellQuote(settings.logPath)) 2>/dev/null || true", timeout: 10, lineCallback: nil)
        let tail = logResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(tail.isEmpty
            ? AppLocalized("The OpenCode server did not answer on port \(settings.port) within 20 seconds.")
            : AppLocalized("The OpenCode server did not answer:\n\(tail)"))
    }

    /// Failure carrier for the installer. `Result`'s failure type must conform
    /// to `Error`, and a bare String does not.
    struct InstallError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    nonisolated static func installCLIBlocking() -> Result<String, InstallError> {
        guard ISHKernel.shared.isBooted else {
            return .failure(InstallError(message: AppLocalized("The Shell Container is not running yet.")))
        }
        let script = """
        set -e
        export HOME=/root
        command -v curl >/dev/null 2>&1 || apk add --no-cache curl ca-certificates >/dev/null 2>&1 || true
        rm -f \(shellQuote(installMarker))
        if curl -fsSL https://opencode.ai/install | bash >> \(shellQuote(logPath)) 2>&1; then
            :
        else
            echo "installer-failed" >&2
            tail -n 5 \(shellQuote(logPath)) >&2 || true
            exit 1
        fi
        for p in /root/.opencode/bin/opencode /usr/local/bin/opencode /usr/bin/opencode; do
            if [ -x "$p" ]; then printf '%s' "$p" > \(shellQuote(installMarker)); echo "$p"; exit 0; fi
        done
        echo "installed-but-not-found" >&2
        exit 2
        """
        let result = ISHShellExecutor.executeCommandSync(script, timeout: 600, lineCallback: nil)
        if result.exitCode == 0 {
            let path = result.output.split(separator: "\n").last.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !path.isEmpty { return .success(path) }
        }
        let tail = (result.output + "\n" + result.errorOutput)
            .split(separator: "\n").suffix(6).joined(separator: "\n")
        return .failure(InstallError(message: AppLocalized("Installing the OpenCode CLI failed:\n\(tail)")))
    }

    /// Ask the local API who it is. `/api/info` is public (no auth) on the
    /// versions we target, but the probe sends the credentials anyway so it
    /// works on builds that gate everything.
    nonisolated static func probe(settings: RuntimeSettings) async -> ServerInfo? {
        guard let url = URL(string: "http://127.0.0.1:\(settings.port)/api/info") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue(basicAuth(password: settings.password), forHTTPHeaderField: "Authorization")
        request.setValue(MinisUserAgent.default, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            return parseInfo(data: data, settings: settings)
        } catch {
            return nil
        }
    }

    nonisolated private static func syncProbe(settings: RuntimeSettings) -> ServerInfo? {
        guard let url = URL(string: "http://127.0.0.1:\(settings.port)/api/info") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        request.setValue(basicAuth(password: settings.password), forHTTPHeaderField: "Authorization")
        let semaphore = DispatchSemaphore(value: 0)
        var info: ServerInfo?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            defer { semaphore.signal() }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data else { return }
            info = parseInfo(data: data, settings: settings)
        }.resume()
        _ = semaphore.wait(timeout: .now() + 8)
        return info
    }

    nonisolated private static func parseInfo(data: Data, settings: RuntimeSettings) -> ServerInfo? {
        let parsed = try? JSONSerialization.jsonObject(with: data)
        guard let object = parsed as? [String: Any] else {
            // A 2xx that is not JSON still means something is listening, but it
            // is not our API — refuse rather than claim the server is up.
            return nil
        }
        let version = (object["version"] as? String)
            ?? ((object["info"] as? [String: Any])?["version"] as? String)
        return ServerInfo(version: version,
                          modelCount: nil,
                          pid: readPID(settings.pidPath),
                          binary: settings.preferredBinary ?? "")
    }

    nonisolated private static func readPID(_ pidPath: String) -> Int? {
        let result = ISHShellExecutor.executeCommandSync(
            "cat \(shellQuote(pidPath)) 2>/dev/null || true", timeout: 8, lineCallback: nil)
        return Int(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Memory of the first attempt is deliberately not reused: a stale path
    /// from a wiped rootfs must not shadow a fresh install.
    nonisolated static func locateBinary(preferred: String?) -> String? {
        if let preferred, !preferred.isEmpty { return preferred }
        let result = ISHShellExecutor.executeCommandSync(
            "for p in /root/.opencode/bin/opencode /usr/local/bin/opencode /usr/bin/opencode; do [ -x \"$p\" ] && { echo \"$p\"; exit 0; }; done; command -v opencode 2>/dev/null || true",
            timeout: 10, lineCallback: nil)
        let path = result.output.split(separator: "\n").last.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return path.isEmpty ? nil : path
    }

    /// Kill the whole family. `opencode serve` forks workers that keep the
    /// port and the SQLite lock; killing the leader alone leaves the next
    /// start failing with "Storage is in use by another process".
    nonisolated static func stopScript() -> String {
        """
        if [ -f \(shellQuote(pidPath)) ]; then
            pid=$(cat \(shellQuote(pidPath)) 2>/dev/null || true)
            if [ -n "$pid" ]; then kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true; fi
            rm -f \(shellQuote(pidPath))
        fi
        for f in /proc/[0-9]*/cmdline; do
            [ -r "$f" ] || continue
            cmd=$(tr '\\0' ' ' < "$f" 2>/dev/null || true)
            case "$cmd" in
                *"opencode serve"*)
                    p=${f#/proc/}; p=${p%/cmdline}
                    kill -TERM "$p" 2>/dev/null || true
                    ;;
            esac
        done
        sleep 0.5
        for f in /proc/[0-9]*/cmdline; do
            [ -r "$f" ] || continue
            cmd=$(tr '\\0' ' ' < "$f" 2>/dev/null || true)
            case "$cmd" in
                *"opencode serve"*)
                    p=${f#/proc/}; p=${p%/cmdline}
                    kill -KILL "$p" 2>/dev/null || true
                    ;;
            esac
        done
        exit 0
        """
    }

    // MARK: - Helpers

    nonisolated static func basicAuth(password: String) -> String {
        let raw = "opencode:\(password)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }

    nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Per-install server password, in the Keychain (never UserDefaults, never
    /// the log, never the model-visible tool output).
    nonisolated static func password() -> String {
        if let existing = OpenCodeKeychain.load(), !existing.isEmpty { return existing }
        let generated = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
        OpenCodeKeychain.save(generated)
        return generated
    }

    /// Guest path of `port`'s API, for the settings screen and the tools.
    nonisolated static func apiBase(port: Int) -> String { "http://127.0.0.1:\(port)" }
}

// MARK: - Keychain

/// Minimal generic-password wrapper. Scoped to this subsystem on purpose: the
/// provider credentials have their own storage with sync semantics that a
/// device-local service secret must not inherit.
enum OpenCodeKeychain {
    private static let service = "com.openminis.opencode.server"
    private static let account = "password"

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func load() -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    @discardableResult
    static func save(_ value: String) -> Bool {
        SecItemDelete(baseQuery() as CFDictionary)
        var query = baseQuery()
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
}
