//
//  LinuxImagesView.swift
//  MinisApp
//
//  Rootfs Management → Linux Images.
//
//  One screen that answers the three questions worth asking about the
//  container's filesystem: which image is running, what else is installed, and
//  how do I install another one. Everything that used to be scattered (mirror
//  test, package managers, reset, backup) hangs off the entry you pick rather
//  than off this list.
//

import SwiftUI

@MainActor
final class LinuxImagesModel: ObservableObject {
    @Published private(set) var images: [LinuxKitInstalled] = []
    @Published private(set) var loading = true
    @Published var message: String?
    @Published var showingAdd = false
    @Published var pendingDelete: LinuxKitInstalled?

    /// The kernel boots once per process, so a switch cannot take effect now.
    @Published private(set) var needsRelaunch = false
    /// Chat whose workspace carries the handoff. Read once when the view
    /// appears, so a session change mid-install cannot split the transfer.
    private(set) var workspaceSession: String? = ISHExecutionCoordinator.mountedSessionIdSnapshot
    @Published private(set) var activeName: String = LinuxKitSelection.activeName

    var activeImage: LinuxKitInstalled? { images.first { $0.name == activeName } }

    func refresh() {
        loading = true
        activeName = LinuxKitSelection.activeName
        Task {
            let listed = await Task.detached(priority: .userInitiated) {
                await LinuxKitInstaller.shared.listInstalled()
            }.value
            images = listed
            // If the recorded selection is not installed, say so rather than
            // silently booting the bundled image: a missing image is the exact
            // case this screen exists to fix.
            if !listed.contains(where: { $0.name == activeName }) {
                message = AppLocalized("The selected image is not on disk; the bundled image will boot instead.")
            }
            loading = false
        }
    }

    func activate(_ image: LinuxKitInstalled) {
        guard image.name != activeName else { return }
        Task {
            await LinuxKitInstaller.shared.activate(image)
            activeName = image.name
            if ISHKernel.shared.isBooted {
                needsRelaunch = true
            } else {
                message = AppLocalized("\(image.title) will boot the next time the container starts.")
            }
        }
    }

    func delete(_ image: LinuxKitInstalled) {
        Task {
            do {
                try await LinuxKitInstaller.shared.remove(image)
                refresh()
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

struct LinuxImagesView: View {
    @StateObject private var model = LinuxImagesModel()

    var body: some View {
        List {
            if model.loading && model.images.isEmpty {
                Section { ProgressView() }
            }

            Section {
                if let active = model.images.first(where: { $0.name == model.activeName }) {
                    imageRow(active, isActive: true)
                } else {
                    Text(AppLocalized("No image is installed yet."))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(AppLocalized("Running"))
            } footer: {
                if model.needsRelaunch {
                    Text(AppLocalized("The container is running the previous image. Quit and reopen the app to boot the selected one."))
                        .foregroundStyle(.orange)
                } else {
                    Text(AppLocalized("The Shell Container boots this image. Installing another one does not change which image runs until you select it."))
                }
            }

            if let message = model.message {
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        Text(message).font(.caption)
                        Spacer(minLength: 0)
                        Button(AppLocalized("Dismiss")) { model.message = nil }
                            .font(.caption)
                    }
                }
            }

            let others = model.images.filter { $0.name != model.activeName }
            if !others.isEmpty {
                Section(AppLocalized("Installed")) {
                    ForEach(others) { image in
                        imageRow(image, isActive: false)
                    }
                    .onDelete { offsets in
                        let removable = offsets.map { others[$0] }.filter { !$0.isLegacy }
                        model.pendingDelete = removable.first
                    }
                }
            }

            Section {
                Button {
                    model.showingAdd = true
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppLocalized("Install a Linux image"))
                            Text(AppLocalized("Alpine releases, other distributions, or a rootfs tarball you supply"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.white)
                            .frame(width: 21, height: 21)
                            .background(.green, in: Circle())
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("Linux Images"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.refresh() }
        .sheet(isPresented: $model.showingAdd) {
            NavigationStack {
                LinuxImageInstallView(workspaceSession: model.workspaceSession) { model.refresh() }
            }
        }
        .confirmationDialog(
            model.pendingDelete.map { AppLocalized("Delete \($0.title)?") } ?? "",
            isPresented: Binding(get: { model.pendingDelete != nil },
                                 set: { if !$0 { model.pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: model.pendingDelete
        ) { image in
            Button(AppLocalized("Delete image"), role: .destructive) {
                model.delete(image)
                model.pendingDelete = nil
            }
            Button(AppLocalized("Cancel"), role: .cancel) { model.pendingDelete = nil }
        } message: { image in
            Text(AppLocalized("\(LinuxKitFormat.bytes(image.sizeBytes)) of files will be removed. Files under /var/minis live outside the image and are kept."))
        }
    }

    @ViewBuilder
    private func imageRow(_ image: LinuxKitInstalled, isActive: Bool) -> some View {
        Button {
            model.activate(image)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isActive ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(image.title)
                    Text(subtitle(for: image))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Text(LinuxKitFormat.bytes(image.sizeBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func subtitle(for image: LinuxKitInstalled) -> String {
        var parts: [String] = []
        if image.isLegacy { parts.append(AppLocalized("Bundled")) }
        if let record = image.record {
            if !record.release.isEmpty { parts.append(record.release) }
            if let configuration = record.configuration, !configuration.isDefault {
                parts.append(configuration.hostname)
            }
            parts.append(record.installedAt.formatted(date: .abbreviated, time: .omitted))
        } else {
            parts.append(image.name)
        }
        return parts.joined(separator: " · ")
    }
}
