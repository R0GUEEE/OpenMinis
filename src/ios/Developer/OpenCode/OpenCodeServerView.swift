//
//  OpenCodeServerView.swift
//  MinisApp
//
//  [T-opencode-native-server] Settings screen for the local OpenCode server.
//
//  Deliberately plain: status, port, start/stop, the CLI installer, and the
//  log. Everything the manager can get wrong is visible here rather than only
//  in the log file, because "it says running but nothing works" is the failure
//  mode this screen exists to prevent.
//

import SwiftUI

struct OpenCodeServerView: View {
    @ObservedObject private var manager = OpenCodeServerManager.shared
    @State private var portDraft = ""
    @State private var showPortEditor = false
    @State private var confirmInstall = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { manager.isEnabled },
                    set: { manager.setEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLocalized("Run OpenCode Server"))
                        Text(AppLocalized("A local HTTP API the agent can hand coding tasks to."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text(AppLocalized("Runs inside the Shell Container and listens on 127.0.0.1 only. iOS suspends it whenever Minis is suspended, so “always on” means “while Minis is running”."))
            }

            Section {
                LabeledContent(AppLocalized("Status")) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                        Text(statusText)
                            .foregroundStyle(.secondary)
                    }
                }
                if let version = manager.serverVersion {
                    LabeledContent(AppLocalized("Server version"), value: version)
                }
                if let pid = manager.guestPID {
                    LabeledContent(AppLocalized("Process"), value: "pid \(pid)")
                }
                LabeledContent(AppLocalized("Address")) {
                    Text(verbatim: "http://127.0.0.1:\(manager.port)")
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                LabeledContent(AppLocalized("Port")) {
                    Button("\(manager.port)") {
                        portDraft = String(manager.port)
                        showPortEditor = true
                    }
                    .buttonStyle(.borderless)
                }
                if let note = manager.progressNote {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = manager.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            } header: {
                Text(AppLocalized("Service"))
            }

            Section {
                if let binary = manager.binaryPath {
                    LabeledContent(AppLocalized("CLI")) {
                        Text(verbatim: binary)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    Text(AppLocalized("The OpenCode CLI is not installed in the container."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    confirmInstall = true
                } label: {
                    Label(AppLocalized("Install or Update CLI"), systemImage: "arrow.down.circle")
                }
                .disabled(!manager.isEnabled || manager.status.isBusy)
            } header: {
                Text(AppLocalized("Command line tool"))
            } footer: {
                Text(AppLocalized("Runs the official installer inside the container (~50 MB download). Takes a minute or two on device."))
            }

            Section {
                HStack {
                    Button(AppLocalized("Start")) { manager.setEnabled(true) }
                        .disabled(!manager.isEnabled || manager.status == .running || manager.status.isBusy)
                    Button(AppLocalized("Stop")) { manager.setEnabled(false) }
                        .disabled(!manager.status.isRunning)
                    Button(AppLocalized("Restart")) { manager.restart(reason: "user") }
                        .disabled(!manager.isEnabled)
                    Spacer()
                    Button {
                        manager.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(manager.isRefreshing)
                }
                .buttonStyle(.borderless)
            }

            Section {
                if manager.logTail.isEmpty {
                    Text(AppLocalized("No log yet."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: manager.logTail)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
                Button(AppLocalized("Reload log")) { manager.reloadLogTail() }
                    .font(.caption)
            } header: {
                Text(AppLocalized("Log"))
            } footer: {
                Text(verbatim: OpenCodeServerManager.logPath)
                    .font(.caption2.monospaced())
            }
        }
        .navigationTitle(AppLocalized("OpenCode Server"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { manager.refresh() }
        .alert(AppLocalized("Port"), isPresented: $showPortEditor) {
            TextField("4096", text: $portDraft)
                .keyboardType(.numberPad)
            Button(AppLocalized("Save")) {
                if let value = Int(portDraft.trimmingCharacters(in: .whitespaces)), (1...65535).contains(value) {
                    manager.setPort(value)
                }
            }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        }
        .confirmationDialog(AppLocalized("Download and install the OpenCode CLI inside the container?"),
                            isPresented: $confirmInstall, titleVisibility: .visible) {
            Button(AppLocalized("Install")) { manager.installCLI() }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        }
    }

    private var statusText: String {
        switch manager.status {
        case .running: return AppLocalized("Running")
        case .starting: return AppLocalized("Starting…")
        case .stopped: return AppLocalized("Stopped")
        case .disabled: return AppLocalized("Off")
        case .failed: return AppLocalized("Failed")
        }
    }

    private var statusColor: Color {
        switch manager.status {
        case .running: return .green
        case .starting: return .orange
        case .failed: return .red
        case .stopped, .disabled: return .secondary
        }
    }
}
