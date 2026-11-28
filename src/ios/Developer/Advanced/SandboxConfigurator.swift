//
//  SandboxConfigurator.swift
//  MinisApp
//
//  [T-advanced-developer] The Linux side of the Advanced Developer settings:
//  read and write the handful of container files that a developer actually
//  changes, without hand-editing them in the terminal.
//
//  Everything here runs through ISHShellExecutor, i.e. as root inside the
//  Shell Container. Values come from text fields, so every write is quoted and
//  every field is validated first — a hostname with a `;` in it must be a
//  rejected hostname, not a shell command.
//
//  Files touched (and nothing else):
//      /etc/hostname              hostname
//      /etc/hosts                 the hostname's own line
//      /etc/resolv.conf           DNS resolvers
//      /etc/timezone              timezone name
//      /etc/localtime             symlink into /usr/share/zoneinfo
//      /etc/apk/repositories      package sources
//      /etc/profile.d/minis-dev.sh   user's shell snippet (login shells)
//
//  Nothing is written until the user presses Apply, and every Apply reports
//  the command output it got, so a failure is visible instead of silent.
//

import Foundation

// MARK: - Model

struct SandboxConfiguration: Equatable {
    var hostname: String = ""
    var dnsServers: String = ""
    var timezone: String = ""
    var apkRepositories: String = ""
    var profileSnippet: String = ""

    static let empty = SandboxConfiguration()
}

struct ContainerFacts: Equatable {
    var kernel: String = ""
    var distribution: String = ""
    var shell: String = ""
    var packageCount: String = ""
    var diskFree: String = ""
    var memoryFree: String = ""
    var processCount: String = ""
    var uptime: String = ""
}

// MARK: - Configurator

enum SandboxConfigurator {

    static let profilePath = "/etc/profile.d/minis-dev.sh"

    enum ConfigError: LocalizedError {
        case invalid(String)
        case shellFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let why): return why
            case .shellFailed(let detail): return detail
            }
        }
    }

    // MARK: Read

    static func load() async -> SandboxConfiguration {
        await Task.detached(priority: .userInitiated) {
            readBlocking()
        }.value
    }

    nonisolated private static func readBlocking() -> SandboxConfiguration {
        let script = """
        printf 'HOSTNAME=%s\\n' "$(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || true)"
        printf 'TIMEZONE=%s\\n' "$(cat /etc/timezone 2>/dev/null || true)"
        printf 'DNS<<MINIS_EOF\\n'
        cat /etc/resolv.conf 2>/dev/null | sed -n 's/^nameserver[[:space:]]*//p' || true
        printf 'MINIS_EOF\\n'
        printf 'REPOS<<MINIS_EOF\\n'
        cat /etc/apk/repositories 2>/dev/null || true
        printf 'MINIS_EOF\\n'
        printf 'PROFILE<<MINIS_EOF\\n'
        cat \(shellQuote(profilePath)) 2>/dev/null || true
        printf 'MINIS_EOF\\n'
        """
        let result = ISHShellExecutor.executeCommandSync(script, timeout: 20, lineCallback: nil)
        return parseRead(result.output)
    }

    nonisolated static func parseRead(_ output: String) -> SandboxConfiguration {
        var config = SandboxConfiguration.empty
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("HOSTNAME=") {
                config.hostname = String(line.dropFirst("HOSTNAME=".count))
            } else if line.hasPrefix("TIMEZONE=") {
                config.timezone = String(line.dropFirst("TIMEZONE=".count))
            } else if let block = blockName(line) {
                var collected: [String] = []
                index += 1
                while index < lines.count, lines[index] != "MINIS_EOF" {
                    collected.append(lines[index])
                    index += 1
                }
                let value = collected.joined(separator: "\n")
                switch block {
                case "DNS": config.dnsServers = value
                case "REPOS": config.apkRepositories = value
                case "PROFILE": config.profileSnippet = value
                default: break
                }
            }
            index += 1
        }
        return config
    }

    nonisolated private static func blockName(_ line: String) -> String? {
        guard line.hasSuffix("<<MINIS_EOF") else { return nil }
        return String(line.dropLast("<<MINIS_EOF".count))
    }

    // MARK: Facts

    static func facts() async -> ContainerFacts {
        await Task.detached(priority: .utility) {
            factsBlocking()
        }.value
    }

    nonisolated private static func factsBlocking() -> ContainerFacts {
        let script = """
        printf 'KERNEL=%s\\n' "$(uname -sr 2>/dev/null || true)"
        printf 'DISTRO=%s\\n' "$(cat /etc/alpine-release 2>/dev/null || cat /etc/os-release 2>/dev/null | head -n 1 || true)"
        printf 'SHELL=%s\\n' "$SHELL"
        printf 'PACKAGES=%s\\n' "$(apk info 2>/dev/null | wc -l | tr -d ' ')"
        printf 'DISK=%s\\n' "$(df -h / 2>/dev/null | awk 'NR==2 {print $4" free of "$2}')"
        printf 'MEM=%s\\n' "$(awk '/MemFree|MemTotal/ {printf "%s ", $2}' /proc/meminfo 2>/dev/null | awk '{printf "%.0f MB free of %.0f MB", $1/1024, $2/1024}')"
        printf 'PROCS=%s\\n' "$(ls -d /proc/[0-9]* 2>/dev/null | wc -l | tr -d ' ')"
        printf 'UPTIME=%s\\n' "$(cut -d. -f1 /proc/uptime 2>/dev/null | awk '{printf "%d min", $1/60}')"
        """
        let result = ISHShellExecutor.executeCommandSync(script, timeout: 20, lineCallback: nil)
        var facts = ContainerFacts()
        for line in result.output.split(separator: "\n") {
            let text = String(line)
            func value(_ prefix: String) -> String { String(text.dropFirst(prefix.count)) }
            if text.hasPrefix("KERNEL=") { facts.kernel = value("KERNEL=") }
            else if text.hasPrefix("DISTRO=") { facts.distribution = value("DISTRO=") }
            else if text.hasPrefix("SHELL=") { facts.shell = value("SHELL=") }
            else if text.hasPrefix("PACKAGES=") { facts.packageCount = value("PACKAGES=") }
            else if text.hasPrefix("DISK=") { facts.diskFree = value("DISK=") }
            else if text.hasPrefix("MEM=") { facts.memoryFree = value("MEM=") }
            else if text.hasPrefix("PROCS=") { facts.processCount = value("PROCS=") }
            else if text.hasPrefix("UPTIME=") { facts.uptime = value("UPTIME=") }
        }
        return facts
    }

    // MARK: Write

    /// Apply one aspect. `section` keeps the messages specific and lets the UI
    /// report exactly what changed.
    enum Section: String {
        case hostname, dns, timezone, repositories, profile
    }

    static func apply(_ section: Section, config: SandboxConfiguration) async -> Result<String, Error> {
        let validated: Result<String, Error>
        do {
            validated = .success(try script(for: section, config: config))
        } catch {
            return .failure(error)
        }
        guard case .success(let script) = validated else { return validated }
        return await Task.detached(priority: .userInitiated) {
            let result = ISHShellExecutor.executeCommandSync(script, timeout: 90, lineCallback: nil)
            let output = (result.output + "\n" + result.errorOutput)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if result.exitCode != 0 {
                return .failure(ConfigError.shellFailed(output.isEmpty
                    ? AppLocalized("The container rejected the change (exit \(result.exitCode)).")
                    : output))
            }
            return .success(output.isEmpty ? AppLocalized("Applied.") : output)
        }.value
    }

    nonisolated private static func script(for section: Section, config: SandboxConfiguration) throws -> String {
        switch section {
        case .hostname:
            let raw = config.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
            guard raw.range(of: #"^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$"#, options: .regularExpression) != nil else {
                throw ConfigError.invalid(AppLocalized("A hostname may contain letters, digits and dashes, and must start and end with a letter or digit."))
            }
            return """
            set -e
            printf '%s\\n' \(shellQuote(raw)) > /etc/hostname
            hostname \(shellQuote(raw)) 2>/dev/null || true
            if grep -q '^127.0.1.1' /etc/hosts 2>/dev/null; then
                sed -i "s/^127\\.0\\.1\\.1.*/127.0.1.1\t\(raw)/" /etc/hosts
            else
                printf '127.0.1.1\\t%s\\n' \(shellQuote(raw)) >> /etc/hosts
            fi
            echo "Hostname set to \(raw)"
            """

        case .dns:
            let servers = try validatedDNSServers(config.dnsServers)
            let body = servers.map { "nameserver \($0)" }.joined(separator: "\n")
            return """
            set -e
            printf '%s\\n' \(shellQuote(body)) > /etc/resolv.conf
            echo "Wrote \(servers.count) resolver(s) to /etc/resolv.conf"
            """

        case .timezone:
            let raw = config.timezone.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty,
                  raw.range(of: #"^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$"#, options: .regularExpression) != nil else {
                throw ConfigError.invalid(AppLocalized("Use an IANA name such as Europe/Berlin or UTC."))
            }
            return """
            set -e
            if [ ! -f "/usr/share/zoneinfo/\(raw)" ]; then
                echo "No such zone: \(raw)" >&2
                echo "Installing tzdata..." >&2
                apk add --no-cache tzdata >/dev/null 2>&1 || true
            fi
            if [ ! -f "/usr/share/zoneinfo/\(raw)" ]; then
                echo "Unknown timezone \(raw)" >&2
                exit 1
            fi
            printf '%s\\n' \(shellQuote(raw)) > /etc/timezone
            ln -sf "/usr/share/zoneinfo/\(raw)" /etc/localtime
            echo "Timezone set to \(raw)"
            """

        case .repositories:
            let lines = config.apkRepositories
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            guard !lines.isEmpty else {
                throw ConfigError.invalid(AppLocalized("At least one repository URL is required."))
            }
            for line in lines {
                guard line.range(of: #"^https://[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]+$"#, options: .regularExpression) != nil else {
                    throw ConfigError.invalid(AppLocalized("Only https repository URLs are accepted: \(line)"))
                }
            }
            let body = lines.joined(separator: "\n")
            return """
            set -e
            printf '%s\\n' \(shellQuote(body)) > /etc/apk/repositories
            echo "Wrote \(lines.count) repository line(s)"
            apk update >/dev/null 2>&1 && echo "Index refreshed" || echo "Index refresh failed (check network)"
            """

        case .profile:
            let snippet = config.profileSnippet
            guard snippet.count <= 20_000 else {
                throw ConfigError.invalid(AppLocalized("The snippet is longer than 20,000 characters."))
            }
            return """
            set -e
            mkdir -p /etc/profile.d
            printf '%s\\n' \(shellQuote(snippet)) > \(shellQuote(profilePath))
            chmod 644 \(shellQuote(profilePath))
            echo "Wrote \(profilePath) (\(snippet.split(separator: "\n").count) line(s))"
            """
        }
    }

    /// Accept one resolver per line (or comma separated). Only literal IPv4 /
    /// IPv6 addresses — a hostname here would be resolved before DNS works,
    /// which is a deadlock people hit and blame on the app.
    nonisolated static func validatedDNSServers(_ raw: String) throws -> [String] {
        let pieces = raw
            .split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !pieces.isEmpty else {
            throw ConfigError.invalid(AppLocalized("Enter at least one resolver address."))
        }
        var result: [String] = []
        for piece in pieces {
            let isIPv4 = piece.range(of: #"^(\d{1,3}\.){3}\d{1,3}$"#, options: .regularExpression) != nil
                && piece.split(separator: ".").allSatisfy { (Int($0) ?? 999) <= 255 }
            let isIPv6 = piece.contains(":") && piece.range(of: #"^[0-9A-Fa-f:]+$"#, options: .regularExpression) != nil
            guard isIPv4 || isIPv6 else {
                throw ConfigError.invalid(AppLocalized("“\(piece)” is not an IP address."))
            }
            if !result.contains(piece) { result.append(piece) }
        }
        return result
    }

    // MARK: Developer packages

    /// The toolchain people otherwise install by hand on first run. One apk
    /// transaction, reported as a single result.
    static func installDeveloperPackages() async -> Result<String, Error> {
        await Task.detached(priority: .userInitiated) {
            let result = ISHShellExecutor.executeCommandSync(
                "apk add --no-cache git curl wget ripgrep jq bash nano less openssh-client 2>&1",
                timeout: 900, lineCallback: nil)
            let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.exitCode != 0 {
                return .failure(ConfigError.shellFailed(output))
            }
            let installed = output.split(separator: "\n").suffix(2).joined(separator: "\n")
            return .success(installed.isEmpty ? AppLocalized("Developer packages are installed.") : installed)
        }.value
    }

    /// Remove the shell snippet this screen owns, leaving everything else.
    static func clearProfileSnippet() async -> Result<String, Error> {
        await Task.detached(priority: .userInitiated) {
            let result = ISHShellExecutor.executeCommandSync(
                "rm -f \(shellQuote(profilePath)) && echo removed", timeout: 20, lineCallback: nil)
            if result.exitCode != 0 {
                return .failure(ConfigError.shellFailed(result.errorOutput))
            }
            return .success(AppLocalized("Removed \(profilePath)"))
        }.value
    }

    // MARK: Helpers

    nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
