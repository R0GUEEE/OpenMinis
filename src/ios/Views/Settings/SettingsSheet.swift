//
//  SettingsSheet.swift
//  Minis - home screen (session list, navigation, settings entry)
//
//  The settings screen presented from the home toolbar: its navigation
//  destinations and the top-level list linking to every settings page.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

// MARK: - Settings Sheet

private enum SettingsDestination: Hashable {
    case providers
    case providerDetail(instanceId: String)
    case services
    case sshServer
    case openCodeServer
    case shellContainer
    case plugins
    case backup
    case cloudSync
    case modelGroups
    case modelGroupDetail(groupId: String)
    case usage
    case skills
    // [T-ios-assistant-header-open-soul]
    case soul
    // [T-tools-master-switch]
    case tools
    case agentOptimization
    case helpers
    case mcpServer
    case memory
    case storage
    case mountedFolders
    case sharedFolders
    case logs
    case appearance
    case background
    case about
    case permissions
    case environments
    // [T-advanced-developer] Advanced app + Linux container configuration.
    case advancedDeveloper
    // [T-mcp-oauth-deeplink]
    case mcpIntegrations
    case mcpServerDetail(serverId: String)
}


/// Runtime ceilings exposed as app settings rather than debug-only constants.
/// They apply to *new* work; changing them never kills an in-flight request.
struct AgentOptimizationSettingsView: View {
    @AppStorage("agent.optimization.sessionSlots") private var sessionSlots = ConcurrencyLimits.shippingSessionSlots
    @AppStorage("agent.optimization.childJobs") private var childJobs = ConcurrencyLimits.shippingChildJobsPerParent
    @AppStorage("agent.optimization.queuedDelegations") private var queuedDelegations = ConcurrencyLimits.shippingQueuedDelegationsPerParent
    @AppStorage("agent.optimization.toolsPerTurn") private var toolsPerTurn = ConcurrencyLimits.shippingToolsPerTurn

    private var maximumActiveLoops: Int { sessionSlots * (1 + childJobs) }

    var body: some View {
        Form {
            Section {
                settingSlider(
                    AppLocalized("Concurrent conversations"),
                    value: $sessionSlots,
                    range: 1...ConcurrencyLimits.shippingSessionSlots,
                    explanation: AppLocalized("How many chat sessions may run agent turns at once."))
                settingSlider(
                    AppLocalized("Sub agents per conversation"),
                    value: $childJobs,
                    range: 1...ConcurrencyLimits.shippingChildJobsPerParent,
                    explanation: AppLocalized("Limits delegated agents running at once for each conversation."))
                settingSlider(
                    AppLocalized("Parallel tool calls per turn"),
                    value: $toolsPerTurn,
                    range: 1...ConcurrencyLimits.shippingToolsPerTurn,
                    explanation: AppLocalized("Caps simultaneous tool calls in one agent turn."))
                settingSlider(
                    AppLocalized("Queued delegations per conversation"),
                    value: $queuedDelegations,
                    range: 1...ConcurrencyLimits.shippingQueuedDelegationsPerParent,
                    explanation: AppLocalized("Extra delegated tasks held until a sub-agent slot opens."))
            } header: {
                Text(AppLocalized("Concurrency"))
            } footer: {
                Text(AppLocalized("Lower limits reduce memory, CPU and provider load. Higher parallelism can make responses faster, but may use more memory and model tokens. Changes affect new work only; running tasks continue."))
            }

            Section {
                LabeledContent(AppLocalized("Maximum active agent loops"), value: String(maximumActiveLoops))
                LabeledContent(AppLocalized("Current ceilings"), value: "\(sessionSlots) sessions · \(childJobs) sub agents · \(toolsPerTurn) tools")
            } header: {
                Text(AppLocalized("Estimated Capacity"))
            } footer: {
                Text(AppLocalized("Estimate assumes each active conversation can run its configured sub agents. Queued tasks do not count as active loops."))
            }

            Section {
                Button(AppLocalized("Use Efficient Profile")) {
                    sessionSlots = 2
                    childJobs = 1
                    queuedDelegations = 4
                    toolsPerTurn = 3
                }
                Button(AppLocalized("Restore Maximum Defaults")) {
                    sessionSlots = ConcurrencyLimits.shippingSessionSlots
                    childJobs = ConcurrencyLimits.shippingChildJobsPerParent
                    queuedDelegations = ConcurrencyLimits.shippingQueuedDelegationsPerParent
                    toolsPerTurn = ConcurrencyLimits.shippingToolsPerTurn
                }
            } header: {
                Text(AppLocalized("Profiles"))
            } footer: {
                Text(AppLocalized("Maximum Defaults restores the app's shipping ceilings. The efficient profile is useful on memory-constrained devices or when you want fewer concurrent model calls."))
            }
        }
        .navigationTitle(AppLocalized("Agent Optimization"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func settingSlider(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, explanation: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                Spacer()
                Text(String(value.wrappedValue))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { Double(value.wrappedValue) },
                set: { value.wrappedValue = Int($0.rounded()) }
            ), in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

/// Desktop-harness-style inventory for the services that run on this device.
/// Each row reports live state and routes to the existing full configuration
/// screen; the two always-on toggles stay here for one-tap control.
private struct BuiltInServicesView: View {
    @ObservedObject private var ssh = SSHServerManager.shared
    @ObservedObject private var openCode = OpenCodeServerManager.shared
    @ObservedObject private var mcp = MCPHostedServer.shared
    @ObservedObject private var background = BackgroundKeepAliveManager.shared
    @AppStorage("agent.tools.browser.enabled") private var browserEnabled = true

    var body: some View {
        List {
            Section {
                NavigationLink(value: SettingsDestination.sshServer) {
                    serviceRow(title: "SSH Server", detail: sshStatus,
                               icon: "network", tint: .indigo)
                }
                Toggle(isOn: Binding(get: { ssh.isEnabled }, set: { ssh.setEnabled($0) })) {
                    Label(AppLocalized("Enable SSH Server"), systemImage: "power")
                }
            } header: {
                Text(AppLocalized("Remote Access"))
            } footer: {
                Text(AppLocalized("SSH runs inside the Shell Container while Minis is active. Configure the port, credentials and authorized keys in SSH Settings."))
            }

            Section {
                NavigationLink(value: SettingsDestination.openCodeServer) {
                    serviceRow(title: "OpenCode Server", detail: openCodeStatus,
                               icon: "chevron.left.forwardslash.chevron.right", tint: .purple)
                }
                Toggle(isOn: Binding(get: { openCode.isEnabled }, set: { openCode.setEnabled($0) })) {
                    Label(AppLocalized("Enable OpenCode Server"), systemImage: "power")
                }
                if openCode.isEnabled {
                    LabeledContent(AppLocalized("Endpoint"), value: "127.0.0.1:\(openCode.port)")
                }
            } header: {
                Text(AppLocalized("Local Services"))
            } footer: {
                Text(AppLocalized("OpenCode exposes a local coding-agent API inside the Shell Container. It runs only while Minis is active."))
            }

            Section {
                NavigationLink(value: SettingsDestination.mcpServer) {
                    serviceRow(title: "Hosted MCP Server", detail: mcpStatus,
                               icon: "server.rack", tint: .teal)
                }
                Toggle(isOn: Binding(get: { mcp.isEnabled }, set: { mcp.setEnabled($0) })) {
                    Label(AppLocalized("Enable Hosted MCP Server"), systemImage: "power")
                }
                if mcp.isEnabled {
                    LabeledContent(AppLocalized("Port"), value: String(mcp.port))
                    Toggle(AppLocalized("Allow LAN"), isOn: Binding(
                        get: { mcp.allowLAN }, set: { mcp.setAllowLAN($0) }
                    ))
                }
            } header: {
                Text(AppLocalized("External Clients"))
            } footer: {
                Text(AppLocalized("The hosted MCP server exposes selected app and Shell Container tools to another client. LAN access is opt-in; credentials and endpoint details are in MCP Server settings."))
            }

            Section {
                NavigationLink(value: SettingsDestination.mcpIntegrations) {
                    serviceRow(title: "MCP Integrations", detail: AppLocalized("External tools connected to the agent"),
                               icon: "square.stack.3d.up", tint: .cyan)
                }
                NavigationLink(value: SettingsDestination.tools) {
                    serviceRow(title: "Agent Tools", detail: browserEnabled ? AppLocalized("Browser automation enabled") : AppLocalized("Browser automation disabled"),
                               icon: "wrench.and.screwdriver", tint: .orange)
                }
                NavigationLink(value: SettingsDestination.background) {
                    serviceRow(title: "Background Execution",
                               detail: background.enhancedBackgroundEnabled ? AppLocalized("Enhanced background enabled") : AppLocalized("Runs while the app is active"),
                               icon: "moon.zzz", tint: .blue)
                }
                NavigationLink(value: SettingsDestination.shellContainer) {
                    serviceRow(title: "Shell Container",
                               detail: ISHKernel.shared.isBooted ? AppLocalized("Running") : AppLocalized("Starts when the terminal opens"),
                               icon: "terminal", tint: .green)
                }
            } header: {
                Text(AppLocalized("Integrations & Runtime"))
            } footer: {
                Text(AppLocalized("Open each service to manage its complete configuration. Agent Tools controls browser automation; MCP Integrations manages servers the agent connects to."))
            }
        }
        .navigationTitle(AppLocalized("Services"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var sshStatus: String {
        switch ssh.status {
        case .disabled: return AppLocalized("Disabled")
        case .stopped: return AppLocalized("Stopped")
        case .starting: return AppLocalized("Starting…")
        case .installing: return AppLocalized("Installing…")
        case .running: return AppLocalized("Running · port \(ssh.port)")
        case .failed(let message): return message
        }
    }

    private var openCodeStatus: String {
        switch openCode.status {
        case .disabled: return AppLocalized("Disabled")
        case .stopped: return AppLocalized("Stopped")
        case .starting: return AppLocalized("Starting…")
        case .running: return AppLocalized("Running · port \(openCode.port)")
        case .failed(let message): return message
        }
    }

    private var mcpStatus: String {
        switch mcp.state {
        case .disabled: return mcp.isEnabled ? AppLocalized("Enabled · waiting to start") : AppLocalized("Disabled")
        case .starting: return AppLocalized("Starting…")
        case .running: return AppLocalized("Running · port \(mcp.port)")
        case .failed(let message): return message
        }
    }

    private func serviceRow(title: String, detail: String, icon: String, tint: Color) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        } icon: {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(tint, in: Circle())
        }
    }
}

private struct SettingsSearchEntry: Identifiable {
    let title: String
    let detail: String
    let icon: String
    let keywords: String
    let destination: SettingsDestination
    var id: String { title }
}

struct SettingsSheet: View {
    @Binding var showTerminal: Bool
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var deepLink = DeepLinkCoordinator.shared
    @State private var navPath = NavigationPath()
    @State private var showFeedbackDialog = false
    @State private var searchText = ""
    @AppStorage("settings.pinnedTitles") private var pinnedTitlesRaw = ""
    @AppStorage("settings.recentTitles") private var recentTitlesRaw = ""

    private var settingsIndex: [SettingsSearchEntry] {
        var entries: [SettingsSearchEntry] = [
            .init(title: "Services", detail: "Built-in services and integrations", icon: "server.rack", keywords: "services status health configure local server shell ssh opencode mcp", destination: .services),
            .init(title: "Manage Providers", detail: "API keys, OAuth, provider connections", icon: "key", keywords: "api key oauth anthropic openai gemini model", destination: .providers),
            .init(title: "Model Groups", detail: "Fallback, load balancing, agent models", icon: "square.3.layers.3d", keywords: "models fallback routing agent loop", destination: .modelGroups),
            .init(title: "Token Usage", detail: "Usage, costs and request history", icon: "chart.bar", keywords: "tokens cost usage billing", destination: .usage),
            .init(title: "Appearance", detail: "Theme, language and display", icon: "paintbrush", keywords: "dark light theme language font", destination: .appearance),
            .init(title: "Agent Tools", detail: "Enable or disable tool integrations", icon: "wrench.and.screwdriver", keywords: "tools browser terminal shell permissions", destination: .tools),
            .init(title: "Agent Optimization", detail: "Tune concurrency and resource use", icon: "speedometer", keywords: "performance memory parallel concurrency tokens efficiency speed", destination: .agentOptimization),
            .init(title: "Sub Agents", detail: "Configure agent delegation", icon: "person.2", keywords: "helpers delegate parallel agents", destination: .helpers),
            .init(title: "Skills", detail: "Install and manage reusable skills", icon: "puzzlepiece.extension", keywords: "install skills marketplace", destination: .skills),
            .init(title: "Plugins", detail: "Install and manage plugins", icon: "puzzlepiece.extension.fill", keywords: "marketplace extensions", destination: .plugins),
            .init(title: "Soul", detail: "Assistant identity, style and instructions", icon: "sparkles", keywords: "personality name prompt system prompt", destination: .soul),
            .init(title: "Memory", detail: "Persistent and daily agent memory", icon: "brain.head.profile", keywords: "remember notes global daily", destination: .memory),
            .init(title: "MCP Integrations", detail: "Connect external MCP servers", icon: "square.stack.3d.up", keywords: "model context protocol tools servers oauth", destination: .mcpIntegrations),
            .init(title: "MCP Server", detail: "Host tools for other clients", icon: "server.rack", keywords: "model context protocol server host", destination: .mcpServer),
            .init(title: "Environment Variables", detail: "Manage app and shell environment values", icon: "terminal", keywords: "env vars keys tokens shell", destination: .environments),
            .init(title: "Storage", detail: "Inspect local app storage", icon: "archivebox", keywords: "disk files space cleanup", destination: .storage),
            .init(title: "Shared Folders", detail: "Control folders exposed to Files and shell", icon: "folder", keywords: "workspace shared skills memory files", destination: .sharedFolders),
            .init(title: "Mount External Folders", detail: "Connect folders from Files", icon: "externaldrive.badge.plus", keywords: "mount external folder file access", destination: .mountedFolders),
            .init(title: "Backup & Restore", detail: "Export or restore app data", icon: "arrow.triangle.2.circlepath", keywords: "backup import export transfer new device", destination: .backup),
            .init(title: "Permissions", detail: "Review device and tool permissions", icon: "lock.shield", keywords: "privacy location contacts camera notifications", destination: .permissions),
            .init(title: "Advanced Developer", detail: "App and Linux container configuration", icon: "gearshape.2", keywords: "developer shell container dns hostname", destination: .advancedDeveloper),
            .init(title: "Background Activity", detail: "Keep tasks running when Minis is in the background", icon: "moon.zzz", keywords: "background keep alive notifications long running tasks", destination: .background),
            .init(title: "Logs", detail: "Inspect diagnostics and configuration changes", icon: "doc.text.magnifyingglass", keywords: "logs debug diagnostics audit", destination: .logs),
            .init(title: "About Minis", detail: "Version and project information", icon: "info.circle", keywords: "version about credits", destination: .about),
        ]
        if #available(iOS 17.0, *) {
            entries.append(.init(title: "iCloud Sync", detail: "Sync sessions and app data", icon: "icloud", keywords: "cloud devices sync migration", destination: .cloudSync))
        }
        return entries
    }

    private var filteredSettings: [SettingsSearchEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return settingsIndex }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return settingsIndex.filter { entry in
            let haystack = "\(entry.title) \(entry.detail) \(entry.keywords)".folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            return terms.allSatisfy { haystack.contains($0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)) }
        }
    }

    private var pinnedSettings: [SettingsSearchEntry] {
        let byTitle = Dictionary(uniqueKeysWithValues: settingsIndex.map { ($0.title, $0) })
        return pinnedTitlesRaw.split(separator: "\n").compactMap { byTitle[String($0)] }
    }

    private var recentSettings: [SettingsSearchEntry] {
        let byTitle = Dictionary(uniqueKeysWithValues: settingsIndex.map { ($0.title, $0) })
        return recentTitlesRaw.split(separator: "\n").compactMap { byTitle[String($0)] }.prefix(5).map { $0 }
    }

    private func isPinned(_ title: String) -> Bool {
        pinnedTitlesRaw.split(separator: "\n").contains(Substring(title))
    }

    private func togglePinned(_ title: String) {
        var titles = pinnedTitlesRaw.split(separator: "\n").map(String.init)
        if let index = titles.firstIndex(of: title) { titles.remove(at: index) }
        else { titles.insert(title, at: 0) }
        pinnedTitlesRaw = titles.joined(separator: "\n")
    }

    private func recordRecent(_ destination: SettingsDestination) {
        let title: String
        if let entry = settingsIndex.first(where: { $0.destination == destination }) {
            title = entry.title
        } else {
            switch destination {
            case .providerDetail: title = "Manage Providers"
            case .modelGroupDetail: title = "Model Groups"
            case .mcpServerDetail: title = "MCP Integrations"
            case .sshServer, .openCodeServer, .shellContainer: title = "Services"
            default: return
            }
        }
        let older = recentTitlesRaw.split(separator: "\n").map(String.init).filter { $0 != title }
        recentTitlesRaw = ([title] + older).prefix(5).joined(separator: "\n")
    }

    private func trackRecent<Content: View>(
        _ destination: SettingsDestination,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content().onAppear { recordRecent(destination) }
    }

    private func settingsEntryRow(_ entry: SettingsSearchEntry) -> some View {
        HStack(spacing: 8) {
            NavigationLink(value: entry.destination) {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.title).foregroundStyle(.primary)
                        Text(entry.detail).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: entry.icon).foregroundStyle(.tint)
                }
            }
            .simultaneousGesture(TapGesture().onEnded { recordRecent(entry.destination) })
            Button { togglePinned(entry.title) } label: {
                Image(systemName: isPinned(entry.title) ? "star.fill" : "star")
                    .foregroundStyle(isPinned(entry.title) ? .yellow : .secondary)
                    .frame(width: 36, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPinned(entry.title) ? AppLocalized("Remove from Favorites") : AppLocalized("Add to Favorites"))
        }
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            List {
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !pinnedSettings.isEmpty {
                        Section(AppLocalized("Favorites")) {
                            ForEach(pinnedSettings) { settingsEntryRow($0) }
                        }
                    }
                    if !recentSettings.isEmpty {
                        Section(AppLocalized("Recently Opened")) {
                            ForEach(recentSettings) { settingsEntryRow($0) }
                        }
                    }
                Section {
                    NavigationLink {
                        trackRecent(.providers) { ProviderInstancesView() }
                    } label: {
                        if #available(iOS 26, *) {
                            Label("Manage Providers", systemImage: "key.circle.fill")
                        } else {
                            Label("Manage Providers", systemImage: "lock.circle.fill")
                        }
                    }

                    NavigationLink {
                        trackRecent(.modelGroups) { ModelGroupsView() }
                    } label: {
                        Label("Model Groups", systemImage: "gearshape.circle.fill")
                    }

                    NavigationLink {
                        trackRecent(.usage) { UsageStatsView() }
                    } label: {
                        Label("Token Usage", systemImage: "chart.line.uptrend.xyaxis.circle.fill")
                    }
                } header: {
                    Text("LLM Providers")
                } footer: {
                    Text("Configure which models the agent uses, manage API keys & OAuth for each provider, and create model groups for fallback or load balancing.")
                }

                Section("Services") {
                    NavigationLink(value: SettingsDestination.services) {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(AppLocalized("Service Configuration"))
                                Text(AppLocalized("Status and controls for built-in services"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "server.rack")
                                .font(.system(size: 10))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.teal, in: Circle())
                        }
                    }
                }

                Section("Appearance") {
                    NavigationLink {
                        trackRecent(.appearance) { AppearanceSettingsView() }
                    } label: {
                        Label {
                            Text("Appearance")
                        } icon: {
                            Image(systemName: "paintbrush.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.indigo, in: Circle())
                        }
                    }
                }

                Section("Agent Runtime") {
                    NavigationLink(value: SettingsDestination.agentOptimization) {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(AppLocalized("Agent Optimization"))
                                Text(AppLocalized("Tune parallel work and resource usage"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "speedometer")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.orange, in: Circle())
                        }
                    }

                    // [T-tools-granular-switches] First row: per-tool switches.
                    NavigationLink {
                        trackRecent(.tools) { ToolsSettingsView() }
                    } label: {
                        Label {
                            Text(AppLocalized("Agent Tools"))
                        } icon: {
                            Image(systemName: "wrench.and.screwdriver.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.indigo, in: Circle())
                        }
                    }
                    // [T-sub-agents-v1] Directly under Agent Tools: the two pages
                    // are the tool surface (which tools exist) and the delegation
                    // surface (who runs a delegated task), so they read as a pair.
                    NavigationLink {
                        trackRecent(.helpers) { HelperSettingsView() }
                    } label: {
                        Label {
                            Text(AppLocalized("Sub Agents"))
                        } icon: {
                            // [T-agent-icon] Same violet and glyph the agent block
                            // and tool sheet use in chat, so the settings row reads
                            // as the same feature. `glyph` is the bare figure pair
                            // meant for a caller that already draws the disc — the
                            // wider person.2.wave.2 reached the edge of the 21pt
                            // circle at this section's icon size.
                            Image(systemName: HelperAccent.glyph)
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(HelperAccent.color, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.skills) { SkillsManagementView() }
                    } label: {
                        Label {
                            Text("Skills")
                        } icon: {
                            Image(systemName: "puzzlepiece.extension")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.blue, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.plugins) { PluginsManagementView() }
                    } label: {
                        Label {
                            Text("Plugins")
                        } icon: {
                            Image(systemName: "puzzlepiece.extension.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.orange, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.soul) { SoulSettingsView() }
                    } label: {
                        Label {
                            Text("Soul")
                        } icon: {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.pink, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.memory) { MemoryManagementView() }
                    } label: {
                        Label {
                            Text("Memory")
                        } icon: {
                            Image(systemName: "brain.head.profile")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.purple, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.mcpIntegrations) { MCPIntegrationsView() }
                    } label: {
                        Label {
                            Text("MCP Integrations")
                        } icon: {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.teal, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.mcpServer) { MCPHostSettingsView() }
                    } label: {
                        Label {
                            Text("MCP Server")
                        } icon: {
                            Image(systemName: "server.rack")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.cyan, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.environments) { EnvironmentVariablesView() }
                    } label: {
                        Label {
                            Text("Environment Variables")
                        } icon: {
                            Image(systemName: "terminal")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.green, in: Circle())
                        }
                    }
                }

                Section("Storage") {
                    NavigationLink {
                        trackRecent(.storage) { StorageManagementView() }
                    } label: {
                        Label {
                            Text("Storage")
                        } icon: {
                            Image(systemName: "archivebox")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.blue, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.sharedFolders) { SharedFoldersSettingsView() }
                    } label: {
                        Label {
                            Text("Shared Folders")
                        } icon: {
                            Image(systemName: "folder.fill.badge.person.crop")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.green, in: Circle())
                        }
                    }
                    NavigationLink {
                        trackRecent(.mountedFolders) { MountedFoldersSettingsView() }
                    } label: {
                        Label {
                            Text("Mount External Folders")
                        } icon: {
                            Image(systemName: "externaldrive.badge.plus")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.orange, in: Circle())
                        }
                    }
                    if #available(iOS 17.0, *) {
                        NavigationLink {
                            // v2 is the default sync engine; legacy v1
                            // settings page is unreachable from here.
                            trackRecent(.cloudSync) { CloudSyncSettingsV2View() }
                        } label: {
                            Label {
                                Text("iCloud Sync")
                            } icon: {
                                Image(systemName: "icloud")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white)
                                    .frame(width: 21, height: 21)
                                    .background(.cyan, in: Circle())
                            }
                        }
                    }
                    NavigationLink {
                        trackRecent(.backup) { BackupAndRestoreView() }
                    } label: {
                        Label {
                            // Not just "Backup": this screen is both halves of
                            // the feature, and on a new device restore is the
                            // only one the user is looking for.
                            Text("Backup & Restore")
                        } icon: {
                            // arrow.triangle.2.circlepath reads as a round trip
                            // rather than a one-way export.
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.indigo, in: Circle())
                        }
                    }
                }

                Section("Permissions") {
                    NavigationLink {
                        trackRecent(.permissions) { OffloadPermissionSettingsView() }
                    } label: {
                        Label {
                            Text("Permissions")
                        } icon: {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.red, in: Circle())
                        }
                    }
                    if BiometricAuth.isAvailable {
                        NavigationLink {
                            FaceIDProtectionSettingsView()
                        } label: {
                            Label {
                                Text("\(BiometricAuth.biometryDisplayName) Protection")
                            } icon: {
                                // Match SF Symbol to the device's actual sensor — Touch ID
                                // devices showed a Face ID glyph here before.
                                Image(systemName: BiometricAuth.biometryIconName)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white)
                                    .frame(width: 21, height: 21)
                                    .background(.teal, in: Circle())
                            }
                        }
                    }
                }

                Section("Advanced") {
                    NavigationLink(value: SettingsDestination.advancedDeveloper) {
                        Label {
                            Text("Advanced Developer")
                        } icon: {
                            Image(systemName: "hammer.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.indigo, in: Circle())
                        }
                    }
                }

                Section("Logs") {
                    NavigationLink {
                        trackRecent(.logs) { LogManagementView() }
                    } label: {
                        Label {
                            Text("Logs")
                        } icon: {
                            Image(systemName: "doc.text")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.gray, in: Circle())
                        }
                    }
                }

                Section("About") {
                    NavigationLink {
                        trackRecent(.about) { AboutView() }
                    } label: {
                        Label {
                            Text("About Minis")
                        } icon: {
                            Image(systemName: "info")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.indigo, in: Circle())
                        }
                    }
                    Link(destination: URL(string: "https://openminis.github.io/privacy-policy.html")!) {
                        Label {
                            Text("Privacy Policy")
                        } icon: {
                            Image(systemName: "hand.raised")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.teal, in: Circle())
                        }
                    }
                    Button {
                        showFeedbackDialog = true
                    } label: {
                        Label {
                            Text("Feedback")
                        } icon: {
                            Image(systemName: "bubble.left.and.bubble.right.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(.indigo, in: Circle())
                        }
                    }
                    .foregroundStyle(.primary)
                    .confirmationDialog("Feedback", isPresented: $showFeedbackDialog, titleVisibility: .visible) {
                        Button("Report a Bug (GitHub)") {
                            if let url = Self.makeBugReportURL() { UIApplication.shared.open(url) }
                        }
                        Button("Feedback (Telegram)") {
                            if let url = URL(string: "https://t.me/+2NzhOJuzRyI1YmM1") { UIApplication.shared.open(url) }
                        }
                        Button("Feedback (Email)") {
                            if let url = Self.makeFeedbackEmailURL() { UIApplication.shared.open(url) }
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                }
                } else if filteredSettings.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(AppLocalized("No matching settings"))
                            .font(.headline)
                        Text(AppLocalized("Try a feature name, provider, or keyword."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowSeparator(.hidden)
                } else {
                    Section(AppLocalized("Search Results")) {
                        ForEach(filteredSettings) { settingsEntryRow($0) }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search settings")
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: SettingsDestination.self) { dest in
                // [T-settings-stack-headroom] Settings is where the breadcrumbs
                // of 2026-11-29 caught `layout.attrs_bad … idx=0` on the first
                // row right after a push out of a chat — the shape of a UIKit
                // update landing on a view whose attributes were built under a
                // deep SwiftUI stack. A push is the peak-stack moment here, so
                // every push measures headroom; only a new low gets recorded.
                // .modifier, not a free-standing `let` in the builder, so this
                // switch keeps type-checking (see [T-ios-chat-body-stack-erase]
                // for what a slow body costs on this project).
                Group {
                    switch dest {
                case .providers:
                    trackRecent(.providers) { ProviderInstancesView() }
                case .providerDetail(let id):
                    ProviderInstanceDetailView(instanceId: id)
                case .services:
                    trackRecent(.services) { BuiltInServicesView() }
                case .sshServer:
                    trackRecent(.sshServer) { SSHServerSettingsView() }
                case .openCodeServer:
                    trackRecent(.openCodeServer) { OpenCodeServerView() }
                case .shellContainer:
                    trackRecent(.shellContainer) { RootfsManagementView() }
                case .plugins:
                    trackRecent(.plugins) { PluginsManagementView() }
                case .backup:
                    trackRecent(.backup) { BackupAndRestoreView() }
                case .cloudSync:
                    if #available(iOS 17.0, *) { CloudSyncSettingsV2View() }
                    else { trackRecent(.about) { AboutView() } }
                case .modelGroups:
                    trackRecent(.modelGroups) { ModelGroupsView() }
                case .modelGroupDetail(let id):
                    ModelGroupDetailView(groupId: id)
                case .usage:
                    trackRecent(.usage) { UsageStatsView() }
                case .skills:
                    trackRecent(.skills) { SkillsManagementView() }
                case .soul:
                    trackRecent(.soul) { SoulSettingsView() }
                case .tools:
                    trackRecent(.tools) { ToolsSettingsView() }
                case .agentOptimization:
                    trackRecent(.agentOptimization) { AgentOptimizationSettingsView() }
                case .helpers:
                    trackRecent(.helpers) { HelperSettingsView() }
                case .mcpServer:
                    trackRecent(.mcpServer) { MCPHostSettingsView() }
                case .memory:
                    trackRecent(.memory) { MemoryManagementView() }
                case .storage:
                    trackRecent(.storage) { StorageManagementView() }
                case .mountedFolders:
                    trackRecent(.mountedFolders) { MountedFoldersSettingsView() }
                case .sharedFolders:
                    trackRecent(.sharedFolders) { SharedFoldersSettingsView() }
                case .logs:
                    // Pull a one-shot tab hint from the deep link router
                    // (e.g. `?tab=config-audit`). LogManagementView clears
                    // its local state independently; the published value
                    // here is consumed once and reset to nil.
                    LogManagementView(initialTab: deepLink.pendingLogsTab ?? "logs")
                        .onAppear { deepLink.pendingLogsTab = nil }
                case .appearance:
                    trackRecent(.appearance) { AppearanceSettingsView() }
                case .background:
                    trackRecent(.background) { EnhancedBackgroundSettingsView() }
                case .about:
                    trackRecent(.about) { AboutView() }
                case .environments:
                    trackRecent(.environments) { EnvironmentVariablesView() }
                case .permissions:
                    trackRecent(.permissions) { OffloadPermissionSettingsView() }
                case .advancedDeveloper:
                    trackRecent(.advancedDeveloper) { AdvancedDeveloperSettingsView() }
                // [T-mcp-oauth-deeplink] Detail = the list view told to open
                // the server's edit sheet on appear; a deleted/unknown server
                // just lands on the list (no crash, sensible fallback).
                case .mcpIntegrations:
                    trackRecent(.mcpIntegrations) { MCPIntegrationsView() }
                case .mcpServerDetail(let serverId):
                    trackRecent(.mcpIntegrations) { MCPIntegrationsView(initialEditServerId: serverId) }
                    }
                }
                .onAppear { recordRecent(dest) }
                .modifier(SettingsStackHeadroomProbe())
            }
            .onAppear {
                applyPendingDeepLink()
                // Legacy flags — kept so older call sites keep working.
                if deepLink.showEnvironmentVariables {
                    navPath.append(SettingsDestination.environments)
                    deepLink.showEnvironmentVariables = false
                }
                if deepLink.showPermissions {
                    navPath.append(SettingsDestination.permissions)
                    deepLink.showPermissions = false
                }
                // Restore the user's location after a language-change rebuild.
                // AppearanceSettingsView's language picker writes this flag
                // right before flipping `appLanguage`, knowing the root
                // `.id(appLanguage)` will tear the whole tree down. ContentView
                // re-opens the sheet on re-mount; here we push back to the
                // destination so the user lands where they were, now rendered
                // in the new language.
                if let dest = UserDefaults.standard.string(forKey: "pendingSettingsReopen") {
                    UserDefaults.standard.removeObject(forKey: "pendingSettingsReopen")
                    switch dest {
                    case "appearance":
                        navPath.append(SettingsDestination.appearance)
                    default:
                        break
                    }
                }
            }
            .onChange(of: deepLink.pendingSettingsTarget) { _ in
                applyPendingDeepLink()
            }
        }
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .appFontScale()
    }

    /// Translate `DeepLinkCoordinator.pendingSettingsTarget` into a
    /// NavigationStack push and clear the pending value. Called from
    /// `onAppear` (cold-start deep link) and `onChange` (deep link
    /// arriving while the sheet is already open).
    ///
    /// `.environments` keeps its existing prefill semantics — the
    /// environments view consumes `pendingEnvVarCreate` separately on
    /// appear, so we only have to navigate here.
    private func applyPendingDeepLink() {
        guard let target = deepLink.pendingSettingsTarget else { return }
        // Reset path so deep links are predictable: a deep link always
        // lands on the requested destination as the only stack entry,
        // not on top of whatever the user was browsing earlier.
        navPath = NavigationPath()
        switch target {
        case .home:
            break // already at Settings root
        case .providers:
            navPath.append(SettingsDestination.providers)
        case .providerDetail(let id):
            navPath.append(SettingsDestination.providers)
            navPath.append(SettingsDestination.providerDetail(instanceId: id))
        case .modelGroups:
            navPath.append(SettingsDestination.modelGroups)
        case .modelGroupDetail(let id):
            navPath.append(SettingsDestination.modelGroups)
            navPath.append(SettingsDestination.modelGroupDetail(groupId: id))
        case .usage:
            navPath.append(SettingsDestination.usage)
        case .skills:
            navPath.append(SettingsDestination.skills)
        case .soul:
            navPath.append(SettingsDestination.soul)
        case .tools:
            navPath.append(SettingsDestination.tools)
        case .memory:
            navPath.append(SettingsDestination.memory)
        case .storage:
            navPath.append(SettingsDestination.storage)
        case .mountedFolders:
            navPath.append(SettingsDestination.mountedFolders)
        case .sharedFolders:
            navPath.append(SettingsDestination.sharedFolders)
        case .logs:
            navPath.append(SettingsDestination.logs)
        case .appearance:
            navPath.append(SettingsDestination.appearance)
        case .background:
            navPath.append(SettingsDestination.background)
        case .about:
            navPath.append(SettingsDestination.about)
        case .permissions:
            navPath.append(SettingsDestination.permissions)
        case .environments:
            navPath.append(SettingsDestination.environments)
        case .mcpIntegrations:
            navPath.append(SettingsDestination.mcpIntegrations)
        case .mcpServerDetail(let id):
            navPath.append(SettingsDestination.mcpServerDetail(serverId: id))
        }
        deepLink.pendingSettingsTarget = nil
    }

    /// Compose the feedback mailto URL with a prefilled body that includes
    /// app version, iOS version, and a machine identifier, plus a prompt
    /// asking the user to attach a screenshot manually (mailto:// can't
    /// auto-attach). Using URLComponents so the subject and body go through
    /// proper URL encoding without hand-rolling addingPercentEncoding calls.
    fileprivate static func makeFeedbackEmailURL() -> URL? {
        let bundle = Bundle.main
        let appVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let iosVersion = UIDevice.current.systemVersion
        let device = machineIdentifier()

        let body = """
        Please describe your feedback:


        ---
        App Version: \(appVersion) (\(build))
        iOS Version: \(iosVersion)
        Device: \(device)

        Screenshot (optional): Please attach a screenshot if relevant.
        """

        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "dev@openminis.app"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Minis Feedback"),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url
    }

    /// Build the GitHub Issue URL with a bilingual bug-report template
    /// pre-filled with platform / OS / app / device info. SwiftUI `Link`
    /// hands the URL to UIApplication.shared.open, which routes to Safari.
    fileprivate static func makeBugReportURL() -> URL? {
        let bundle = Bundle.main
        let appVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let iosVersion = UIDevice.current.systemVersion
        let device = machineIdentifier()

        let body = """
        ## 📝 Problem Summary

        <!-- Briefly describe the issue you encountered -->


        ## 📱 Basic Information

        | Field | Value |
        |-------|-------|
        | Platform | iOS |
        | OS Version | iOS \(iosVersion) |
        | Minis Version | \(appVersion) (build \(build)) |
        | Device Model | \(device) |

        ## 🔁 Steps to Reproduce

        1.
        2.
        3.

        ## ❌ Error Details

        ```
        paste error here
        ```

        ## ✅ Expected Behavior



        ## 🗂️ Additional Information

        """

        var components = URLComponents(string: "https://github.com/OpenMinis/OpenMinis/issues/new")
        components?.queryItems = [
            URLQueryItem(name: "template", value: "bug_report.md"),
            URLQueryItem(name: "title", value: "[Bug] "),
            URLQueryItem(name: "body", value: body),
        ]
        return components?.url
    }

    /// Returns the hardware model identifier, e.g. "iPhone16,2".
    /// `UIDevice.current.model` returns the generic "iPhone" / "iPad" and
    /// isn't useful in a bug report, so we fall back to utsname.
    private static func machineIdentifier() -> String {
        var sys = utsname()
        uname(&sys)
        let id = withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
        return id.isEmpty ? UIDevice.current.model : id
    }
}

#Preview {
    ContentView()
}

// MARK: - Stack headroom on push

/// [T-settings-stack-headroom] Records the main thread's headroom once the
/// pushed destination is actually on screen. `MainStackHeadroom.note` only
/// breadcrumbs a new low, so this costs one pthread field read per push.
private struct SettingsStackHeadroomProbe: ViewModifier {
    func body(content: Content) -> some View {
        content.onAppear {
            MainStackHeadroom.note("Settings.push")
        }
    }
}
