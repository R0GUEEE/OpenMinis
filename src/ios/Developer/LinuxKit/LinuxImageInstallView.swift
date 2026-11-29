//
//  LinuxImageInstallView.swift
//  MinisApp
//
//  The install flow: pick a source → review its settings → download, verify
//  and unpack with live progress → done.
//
//  Every source ends in the same three screens, because the questions a user
//  actually has before an install (what will the hostname be, where will DNS
//  point, which apk mirror) do not depend on whether the bytes came from
//  Alpine's CDN or from Files.app.
//

import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LinuxImageInstallModel: ObservableObject {
    enum Step: Equatable {
        case source
        case configure
        case running
        case done(LinuxKitInstalled)
    }

    @Published var step: Step = .source
    @Published var catalogue: [LinuxKitCatalog.Entry] = LinuxKitCatalog.entries
    @Published var catalogueURL = ""
    @Published var customImages: [LinuxKitImage] = []
    @Published var loadingCatalogue = false
    @Published var catalogueError: String?

    @Published var configuration = LinuxKitConfiguration()
    @Published var dnsText = ""
    @Published var repositoriesText = ""
    @Published var name = ""

    @Published var progress = LinuxKitInstaller.Progress()
    @Published var error: String?

    private(set) var pending: PendingInstall?

    enum PendingInstall {
        case catalog(LinuxKitCatalog.Entry)
        case image(LinuxKitImage)
        case bundled
        case archive(URL)
    }

    func beginWithBundledImage() {
        pending = .bundled
        name = "alpine-minis"
        step = .configure
    }

    func begin(_ entry: LinuxKitCatalog.Entry) {
        pending = .catalog(entry)
        name = slug(for: entry.title)
        step = .configure
    }

    func begin(_ image: LinuxKitImage) {
        pending = .image(image)
        name = slug(for: image.name)
        step = .configure
    }

    func begin(_ archive: URL) {
        pending = .archive(archive)
        name = slug(for: archive.deletingPathExtension().deletingPathExtension().lastPathComponent)
        step = .configure
    }

    func loadCatalogue() {
        let url = catalogueURL.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { return }
        loadingCatalogue = true
        catalogueError = nil
        Task {
            do {
                let images = try await LinuxKitCatalog.loadCatalogue(from: url)
                customImages = images
            } catch {
                catalogueError = error.localizedDescription
            }
            loadingCatalogue = false
        }
    }

    /// The settings actually submitted: text fields are the source of truth,
    /// so nothing typed but not committed is silently dropped.
    var effectiveConfiguration: LinuxKitConfiguration {
        var value = configuration
        value.dnsServers = parseList(dnsText)
        value.apkRepositories = repositoriesText
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return value
    }

    var validationProblems: [String] {
        var problems = LinuxKitConfiguration.validate(effectiveConfiguration)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            problems.append(AppLocalized("Give the image a name."))
        } else if trimmed != name || trimmed == "." || trimmed == ".."
                    || trimmed.count > 64
                    || !trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") })
                    || !(trimmed.first?.isLetter ?? false || trimmed.first?.isNumber ?? false) {
            problems.append(AppLocalized("Use a name that starts with a letter or number and contains only letters, numbers, dots, hyphens or underscores."))
        }
        return problems
    }

    func install(workspaceSession: String?) async {
        guard let pending, validationProblems.isEmpty else { return }
        // The archive and importer are handed to the guest through this chat's
        // workspace, which is the only directory the app and the guest share.
        UserDefaults.standard.set(workspaceSession ?? "", forKey: "linuxkit.stagingSession")
        step = .running
        error = nil
        progress = LinuxKitInstaller.Progress(stage: .preparing)
        let settings = effectiveConfiguration
        do {
            let installed: LinuxKitInstalled
            switch pending {
            case .bundled:
                installed = try await LinuxKitInstaller.shared.installBundled(
                    into: name, settings: settings, report: publish)
            case .catalog(let entry):
                let image = try await entry.resolve()
                installed = try await LinuxKitInstaller.shared.install(image, settings: settings, progress: publish)
            case .image(let image):
                installed = try await LinuxKitInstaller.shared.install(image, settings: settings, progress: publish)
            case .archive(let url):
                installed = try await LinuxKitInstaller.shared.installArchive(
                    at: url, name: name, settings: settings, progress: publish)
            }
            step = .done(installed)
        } catch {
            self.error = error.localizedDescription
            step = .configure
        }
    }

    /// Called from the installer's work; hop back to the main actor to publish.
    private func publish(_ update: LinuxKitInstaller.Progress) {
        Task { @MainActor [weak self] in self?.progress = update }
    }

    private func slug(for title: String) -> String {
        let allowed = title.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        let collapsed = String(allowed).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "linux-image" : collapsed
    }

    private func parseList(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

struct LinuxImageInstallView: View {
    let workspaceSession: String?
    let onFinished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = LinuxImageInstallModel()
    @State private var showingImporter = false

    var body: some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Close")) { dismiss() }
                }
            }
            .fileImporter(isPresented: $showingImporter,
                          allowedContentTypes: [.gzip, .archive, UTType(filenameExtension: "xz") ?? .data,
                                                UTType(filenameExtension: "tar") ?? .data],
                          allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    model.begin(url)
                }
            }
    }

    private var title: String {
        switch model.step {
        case .source: return AppLocalized("Install Image")
        case .configure: return AppLocalized("Settings")
        case .running: return AppLocalized("Installing")
        case .done: return AppLocalized("Installed")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .source: sourceList
        case .configure: configureForm
        case .running: runningView
        case .done(let image): doneView(image)
        }
    }

    // MARK: - Source

    private var sourceList: some View {
        Form {
            Section {
                Button {
                    model.beginWithBundledImage()
                } label: {
                    sourceRow(title: AppLocalized("Bundled Alpine image"),
                              subtitle: AppLocalized("The image this build ships, installed fresh"))
                }
            } header: {
                Text(AppLocalized("From this app"))
            }

            Section {
                ForEach(model.catalogue.filter { $0.id.hasPrefix("alpine-") }) { entry in
                    Button {
                        model.begin(entry)
                    } label: {
                        sourceRow(title: entry.title, subtitle: entry.subtitle, notes: entry.notes)
                    }
                }
            } header: {
                Text(AppLocalized("Alpine Linux"))
            } footer: {
                Text(AppLocalized("The checksum is fetched from the mirror and verified before anything is unpacked."))
            }

            Section {
                ForEach(model.catalogue.filter { $0.id.hasPrefix("lxc-") }) { entry in
                    Button {
                        model.begin(entry)
                    } label: {
                        sourceRow(title: entry.title, subtitle: entry.subtitle, notes: entry.notes)
                    }
                }
            } header: {
                Text(AppLocalized("Linux Containers"))
            } footer: {
                Text(AppLocalized("Debian and Ubuntu rootfs images from Linux Containers. The mirror's SHA256SUMS is checked before unpack."))
            }

            Section {
                Button {
                    showingImporter = true
                } label: {
                    sourceRow(title: AppLocalized("Rootfs tarball…"),
                              subtitle: AppLocalized("A .tar.gz or .tar.xz minirootfs from Files"))
                }
            } footer: {
                Text(AppLocalized("The tarball is unpacked as-is and its digest is recorded, so you can see later exactly what was installed."))
            }

            Section {
                TextField(AppLocalized("https://…/catalogue.json"), text: $model.catalogueURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button(AppLocalized("Load catalogue")) { model.loadCatalogue() }
                    .disabled(model.catalogueURL.isEmpty || model.loadingCatalogue)
                if model.loadingCatalogue { ProgressView() }
                if let error = model.catalogueError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                ForEach(model.customImages) { image in
                    Button {
                        model.begin(image)
                    } label: {
                        sourceRow(title: image.displayName,
                                  subtitle: [image.distribution, image.release].filter { !$0.isEmpty }.joined(separator: " "),
                                  notes: image.sha256 == nil ? AppLocalized("No checksum published — this image will not be verified.") : nil)
                    }
                }
            } header: {
                Text(AppLocalized("Other distributions"))
            } footer: {
                Text(AppLocalized("A catalogue is a JSON file with an “images” array of {name, url, sha256, distribution, release} entries."))
            }
        }
    }

    private func sourceRow(title: String, subtitle: String, notes: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(.primary)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
            if let notes, !notes.isEmpty {
                Text(notes).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: - Configure

    private var configureForm: some View {
        Form {
            Section {
                TextField("alpine-latest", text: $model.name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text(AppLocalized("Name"))
            }

            Section {
                HStack {
                    Text(AppLocalized("Hostname"))
                    Spacer()
                    TextField("minis", text: $model.configuration.hostname)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                NavigationLink {
                    timezonePicker
                } label: {
                    HStack {
                        Text(AppLocalized("Timezone"))
                        Spacer()
                        Text(model.configuration.timezone.isEmpty
                             ? AppLocalized("Image default")
                             : model.configuration.timezone)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(AppLocalized("Before it boots"))
            } footer: {
                Text(AppLocalized("Written into the image's /etc before the first boot, so its init scripts see the right values."))
            }

            Section {
                TextField(AppLocalized("1.1.1.1, 8.8.8.8"), text: $model.dnsText)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text(AppLocalized("DNS"))
            } footer: {
                Text(AppLocalized("Leave empty to keep the image's /etc/resolv.conf. The container's own DNS setting still applies at run time."))
            }

            Section {
                TextEditor(text: $model.repositoriesText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 70)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text(AppLocalized("apk repositories"))
            } footer: {
                Text(AppLocalized("One URL per line, e.g. https://dl-cdn.alpinelinux.org/alpine/v3.24/main. Leave empty to keep the image's /etc/apk/repositories; Mirrors in Rootfs Management can change it later."))
            }

            if !model.validationProblems.isEmpty {
                Section {
                    ForEach(model.validationProblems, id: \.self) { problem in
                        Text(problem).font(.caption).foregroundStyle(.red)
                    }
                }
            }

            if let error = model.error {
                Section {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            Section {
                Button(AppLocalized("Install")) {
                    Task { await model.install(workspaceSession: workspaceSession) }
                }
                .disabled(!model.validationProblems.isEmpty)
            }
        }
    }

    private var timezonePicker: some View {
        List {
            Button(AppLocalized("Image default")) { model.configuration.timezone = "" }
            ForEach(Self.timezones, id: \.self) { zone in
                Button {
                    model.configuration.timezone = zone
                } label: {
                    HStack {
                        Text(zone)
                        Spacer()
                        if model.configuration.timezone == zone {
                            Image(systemName: "checkmark").foregroundStyle(.blue)
                        }
                    }
                }
            }
        }
        .navigationTitle(AppLocalized("Timezone"))
    }

    private static let timezones = [
        "UTC", "America/New_York", "America/Chicago", "America/Denver", "America/Los_Angeles",
        "America/Sao_Paulo", "Europe/London", "Europe/Berlin", "Europe/Paris", "Europe/Warsaw",
        "Africa/Nairobi", "Asia/Dubai", "Asia/Kolkata", "Asia/Shanghai", "Asia/Tokyo",
        "Asia/Seoul", "Australia/Sydney", "Pacific/Auckland",
    ]

    // MARK: - Running

    private var runningView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "shippingbox")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text(model.progress.stage.title).font(.headline)
                if !model.progress.detail.isEmpty {
                    Text(model.progress.detail)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: min(1, max(0, model.progress.fraction)))
                .progressViewStyle(.linear)
                .padding(.horizontal, 40)
            Text(AppLocalized("Keep the app open. Unpacking runs inside the container, so it stops if iOS suspends the app."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
    }

    // MARK: - Done

    private func doneView(_ image: LinuxKitInstalled) -> some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(image.title)
                        Text(LinuxKitFormat.bytes(image.sizeBytes))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }

            Section {
                if let configuration = image.record?.configuration, !configuration.isDefault {
                    ForEach(configuration.summary, id: \.self) { line in
                        Text(line).font(.caption)
                    }
                }
                if let sha = image.record?.sha256 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppLocalized("SHA-256")).font(.caption).foregroundStyle(.secondary)
                        Text(sha)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text(AppLocalized("Record"))
            }

            Section {
                Button(AppLocalized("Use this image")) {
                    Task {
                        await LinuxKitInstaller.shared.activate(image)
                        onFinished()
                        dismiss()
                    }
                }
            } footer: {
                Text(ISHKernel.shared.isBooted
                     ? AppLocalized("The container is running. Quit and reopen the app to boot this image.")
                     : AppLocalized("The container will boot this image the next time it starts."))
            }

            Section {
                Button(AppLocalized("Done")) { dismiss() }
            }
        }
    }
}
