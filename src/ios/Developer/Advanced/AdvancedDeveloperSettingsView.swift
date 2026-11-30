//
//  AdvancedDeveloperSettingsView.swift
//  MinisApp
//
//  [T-advanced-developer] One screen that owns the knobs a developer needs and
//  that have no other home: the local OpenCode service, the container's system
//  files (hostname, resolvers, timezone, apk sources, login-shell snippet), and
//  shortcuts into the existing diagnostics screens.
//
//  Design rules used here, matching the rest of Settings:
//    • stock List/Section, no custom row chrome, so it inherits Dynamic Type and
//      the app font scale;
//    • a value is only written when the user presses Apply — never as a side
//      effect of typing, because these are root-owned files in the container;
//    • every Apply reports the container's own output, success or failure.
//

import SwiftUI
import UIKit

struct AdvancedDeveloperSettingsView: View {
    @ObservedObject private var openCode = OpenCodeServerManager.shared
    @ObservedObject private var store = PluginStore.shared

    @State private var facts = ContainerFacts()
    @State private var config = SandboxConfiguration.empty
    @State private var isLoading = true
    @State private var resultMessage: String?
    @State private var showResult = false
    @State private var isWorking = false
    @State private var confirmInstallPackages = false
    @State private var confirmClearProfile = false

    /// Safe support summary: guest facts and app service state only. Do not
    /// include env vars, tokens, profile snippets, DNS or repository URLs.
    private var diagnosticsReport: String {
        let codeState: String
        switch openCode.status {
        case .disabled: codeState = "disabled"
        case .stopped: codeState = "stopped"
        case .starting: codeState = "starting"
        case .running: codeState = "running"
        case .failed(let message): codeState = "failed: \(message)"
        }
        return [
            "Minis Advanced Diagnostics",
            "Date: \(ISO8601DateFormatter().string(from: Date()))",
            "iOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Container kernel: \(facts.kernel)",
            "Distribution: \(facts.distribution)",
            "Shell: \(facts.shell)",
            "Packages: \(facts.packageCount)",
            "Disk free: \(facts.diskFree)",
            "Memory free: \(facts.memoryFree)",
            "Processes: \(facts.processCount)",
            "Container uptime: \(facts.uptime)",
            "OpenCode: \(codeState)",
            "OpenCode version: \(openCode.serverVersion ?? "unknown")",
            "OpenCode port: \(openCode.port)",
            "Plugins installed: \(store.plugins.count)"
        ].joined(separator: "\n")
    }

    var body: some View {
        List {
            containerSection
            systemSection
            packagesSection
            agentSection
            dangerSection

            Section {
                LabeledContent(AppLocalized("Plugins")) {
                    Text(AppLocalized("\(store.plugins.count) installed"))
                        .foregroundStyle(.secondary)
                }
                Text(AppLocalized("Plugins can declare environment variables and user settings; both are edited on the plugin's own screen."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text(AppLocalized("Extensions"))
            }
        }
        .navigationTitle(AppLocalized("Advanced Developer"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert(AppLocalized("Container"), isPresented: $showResult) {
            Button("OK", role: .cancel) {}
        } message: {
            if let resultMessage { Text(resultMessage) }
        }
        .confirmationDialog(AppLocalized("Install the developer toolchain?"),
                            isPresented: $confirmInstallPackages, titleVisibility: .visible) {
            Button(AppLocalized("Install")) { installPackages() }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        }
        .confirmationDialog(AppLocalized("Remove /etc/profile.d/minis-dev.sh?"),
                            isPresented: $confirmClearProfile, titleVisibility: .visible) {
            Button(AppLocalized("Remove"), role: .destructive) { clearProfile() }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        }
    }

    // MARK: Sections

    private var containerSection: some View {
        Section {
            NavigationLink {
                OpenCodeServerView()
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(openCode.status.isRunning ? Color.green : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(openCode.status.isRunning
                             ? AppLocalized("Running")
                             : AppLocalized("Stopped"))
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Label(AppLocalized("OpenCode Server"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }

            row(AppLocalized("Kernel"), facts.kernel)
            row(AppLocalized("Distribution"), facts.distribution)
            row(AppLocalized("Shell"), facts.shell)
            row(AppLocalized("Packages"), facts.packageCount)
            row(AppLocalized("Disk"), facts.diskFree)
            row(AppLocalized("Memory"), facts.memoryFree)
            row(AppLocalized("Processes"), facts.processCount)
            row(AppLocalized("Uptime"), facts.uptime)

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(AppLocalized("Reading the container…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    Task { await load() }
                } label: {
                    Label(AppLocalized("Refresh"), systemImage: "arrow.clockwise")
                }
                .font(.caption)
                Button {
                    UIPasteboard.general.string = diagnosticsReport
                    resultMessage = AppLocalized("Diagnostics copied. Review the report before sharing it.")
                    showResult = true
                } label: {
                    Label(AppLocalized("Copy Diagnostics"), systemImage: "doc.on.doc")
                }
                .font(.caption)
            }
        } header: {
            Text(AppLocalized("Shell Container"))
        } footer: {
            Text(AppLocalized("Read-only snapshot. These values come from the guest itself (uname, /proc, apk, df), not from cached state."))
        }
    }

    private var systemSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(AppLocalized("Hostname")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("minis", text: $config.hostname)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.body.monospaced())
                    applyButton(.hostname)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(AppLocalized("DNS resolvers")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $config.dnsServers)
                    .font(.caption.monospaced())
                    .frame(minHeight: 56)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                HStack {
                    Text(AppLocalized("One IP address per line."))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    applyButton(.dns)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(AppLocalized("Timezone")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("Europe/Berlin", text: $config.timezone)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.body.monospaced())
                    applyButton(.timezone)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(AppLocalized("apk repositories")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $config.apkRepositories)
                    .font(.caption.monospaced())
                    .frame(minHeight: 72)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                HStack {
                    Text(AppLocalized("https URLs only."))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    applyButton(.repositories)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(AppLocalized("Login shell snippet")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $config.profileSnippet)
                    .font(.caption.monospaced())
                    .frame(minHeight: 96)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                HStack {
                    Text(verbatim: SandboxConfigurator.profilePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                    Spacer()
                    applyButton(.profile)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text(AppLocalized("Linux system"))
        } footer: {
            Text(AppLocalized("Written as root inside the container when you press Apply. The shell snippet runs for every login shell — the app's own shells source /etc/profile, so a broken snippet affects them too."))
        }
    }

    private var packagesSection: some View {
        Section {
            Button {
                confirmInstallPackages = true
            } label: {
                Label(AppLocalized("Install developer toolchain"), systemImage: "shippingbox")
            }
            .disabled(isWorking)
            Text(AppLocalized("git, curl, wget, ripgrep, jq, bash, nano, less and the SSH client, in one apk transaction."))
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text(AppLocalized("Packages"))
        }
    }

    private var agentSection: some View {
        Section {
            NavigationLink {
                ToolsSettingsView()
            } label: {
                Label(AppLocalized("Tool visibility"), systemImage: "hammer")
            }
            NavigationLink {
                AgentOptimizationSettingsView()
            } label: {
                Label(AppLocalized("Agent Optimization"), systemImage: "speedometer")
            }
            NavigationLink {
                StorageManagementView()
            } label: {
                Label(AppLocalized("Storage Management"), systemImage: "internaldrive")
            }
            NavigationLink {
                EnvironmentVariablesView()
            } label: {
                Label(AppLocalized("Environment variables"), systemImage: "list.bullet.rectangle")
            }
            NavigationLink {
                ConfigAuditView()
            } label: {
                Label(AppLocalized("Config change audit"), systemImage: "clock.arrow.circlepath")
            }
            NavigationLink {
                StorageManagementView()
            } label: {
                Label(AppLocalized("Storage Management"), systemImage: "internaldrive")
            }
            NavigationLink {
                LogManagementView()
            } label: {
                Label(AppLocalized("Logs"), systemImage: "doc.text")
            }
        } header: {
            Text(AppLocalized("Agent and diagnostics"))
        } footer: {
            Text(AppLocalized("Every change made through these screens is recorded by the config audit and can be reverted from it."))
        }
    }

    private var dangerSection: some View {
        Section {
            Button(role: .destructive) {
                confirmClearProfile = true
            } label: {
                Label(AppLocalized("Remove shell snippet"), systemImage: "trash")
            }
            .disabled(isWorking)
        } header: {
            Text(AppLocalized("Reset"))
        } footer: {
            Text(AppLocalized("Removes /etc/profile.d/minis-dev.sh and leaves the rest of the container untouched."))
        }
    }

    // MARK: Rows and actions

    @ViewBuilder
    private func row(_ title: String, _ value: String) -> some View {
        if !value.isEmpty {
            LabeledContent(title) {
                Text(verbatim: value)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder
    private func applyButton(_ section: SandboxConfigurator.Section) -> some View {
        Button(AppLocalized("Apply")) {
            apply(section)
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .disabled(isWorking)
    }

    private func load() async {
        isLoading = true
        async let loadedConfig = SandboxConfigurator.load()
        async let loadedFacts = SandboxConfigurator.facts()
        config = await loadedConfig
        facts = await loadedFacts
        isLoading = false
    }

    private func apply(_ section: SandboxConfigurator.Section) {
        isWorking = true
        let snapshot = config
        Task { @MainActor in
            let result = await SandboxConfigurator.apply(section, config: snapshot)
            isWorking = false
            switch result {
            case .success(let output):
                resultMessage = output
            case .failure(let error):
                resultMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            showResult = true
        }
    }

    private func installPackages() {
        isWorking = true
        Task { @MainActor in
            let result = await SandboxConfigurator.installDeveloperPackages()
            isWorking = false
            switch result {
            case .success(let output): resultMessage = output
            case .failure(let error):
                resultMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            showResult = true
        }
    }

    private func clearProfile() {
        isWorking = true
        Task { @MainActor in
            let result = await SandboxConfigurator.clearProfileSnippet()
            isWorking = false
            switch result {
            case .success(let output):
                config.profileSnippet = ""
                resultMessage = output
            case .failure(let error):
                resultMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            showResult = true
        }
    }
}
