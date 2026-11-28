//
//  SkillMarketplaceView.swift
//  MinisApp
//
//  [T-skill-marketplace] Browse and install skills from catalogue URLs.
//
//  Deliberately the same shape as PluginMarketplaceView: sources at the top,
//  merged catalogue below, one tap to install, and every install goes through
//  the existing SKILL.md importer rather than a marketplace-specific writer.
//

import SwiftUI

struct SkillMarketplaceView: View {
    @ObservedObject private var market = SkillMarketplace.shared
    @Environment(\.dismiss) private var dismiss

    @State private var search = ""
    @State private var showAddSource = false
    @State private var sourceDraft = ""
    @State private var message: String?
    @State private var showMessage = false
    @State private var addSourceError: String?

    private var filtered: [SkillMarketplaceEntry] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return market.entries }
        return market.entries.filter { entry in
            entry.name.localizedCaseInsensitiveContains(q)
                || entry.id.localizedCaseInsensitiveContains(q)
                || (entry.description?.localizedCaseInsensitiveContains(q) ?? false)
                || (entry.author?.localizedCaseInsensitiveContains(q) ?? false)
                || (entry.tags?.contains { $0.localizedCaseInsensitiveContains(q) } ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if market.sources.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(AppLocalized("No catalogue sources yet"))
                                .font(.headline)
                            Text(AppLocalized("A skills marketplace is a JSON file listing SKILL.md URLs. Add one below and its skills appear here; add several and the catalogues are merged."))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                if !market.sources.isEmpty {
                    sourcesSection
                }

                if !market.sourceErrors.isEmpty {
                    Section {
                        ForEach(Array(market.sourceErrors.keys), id: \.self) { url in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: url.absoluteString)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(verbatim: market.sourceErrors[url] ?? "")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }
                    } header: {
                        Text(AppLocalized("Sources that failed"))
                    }
                }

                if !market.entries.isEmpty {
                    Section {
                        ForEach(filtered) { entry in
                            row(entry)
                        }
                    } header: {
                        Text(AppLocalized("Skills"))
                    } footer: {
                        Text(AppLocalized("Catalogue entries are untrusted input: each one is installed through the normal SKILL.md importer, which validates the file and picks the on-disk name."))
                    }
                } else if market.isLoading {
                    Section {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(AppLocalized("Loading catalogues…"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(AppLocalized("Skill Marketplace"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: Text(AppLocalized("Search skills")))
            .refreshable { await market.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(AppLocalized("Done")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        sourceDraft = ""
                        addSourceError = nil
                        showAddSource = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(Text(AppLocalized("Add catalogue source")))
                }
            }
            .task {
                market.refreshInstalledIDs()
                if !market.sources.isEmpty, market.entries.isEmpty {
                    await market.refresh()
                }
            }
            .alert(AppLocalized("Add catalogue source"), isPresented: $showAddSource) {
                TextField("https://example.com/skills.json", text: $sourceDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                Button(AppLocalized("Add")) {
                    if market.addSource(sourceDraft) {
                        Task { await market.refresh() }
                    } else {
                        addSourceError = market.lastError
                    }
                }
                Button(AppLocalized("Cancel"), role: .cancel) { sourceDraft = "" }
            } message: {
                Text(addSourceError ?? AppLocalized("A JSON file listing skills. Extra keys are ignored; only https is accepted."))
            }
            .alert(AppLocalized("Marketplace"), isPresented: $showMessage) {
                Button("OK", role: .cancel) {}
            } message: {
                if let message { Text(message) }
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ entry: SkillMarketplaceEntry) -> some View {
        let installed = market.installedIDs.contains(entry.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: entry.name)
                    .font(.body.weight(.medium))
                if let version = entry.version, !version.isEmpty {
                    Text(verbatim: "v\(version)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if market.installing.contains(entry.id) {
                    ProgressView().controlSize(.small)
                } else if installed {
                    Text(AppLocalized("Installed"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Button(AppLocalized("Install")) { install(entry) }
                        .buttonStyle(.borderless)
                }
            }
            if let d = entry.description, !d.isEmpty {
                Text(verbatim: d)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if let author = entry.author, !author.isEmpty {
                    Text(verbatim: author)
                }
                if let tags = entry.tags, !tags.isEmpty {
                    Text(verbatim: tags.prefix(3).joined(separator: " · "))
                }
                Text(verbatim: entry.host)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var sourcesSection: some View {
        Section {
            ForEach(market.sources, id: \.self) { url in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: url.host ?? url.absoluteString)
                        Text(verbatim: url.path.isEmpty ? "/" : url.path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        market.removeSource(url)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text(AppLocalized("Remove source")))
                }
            }
        } header: {
            Text(AppLocalized("Catalogue sources"))
        }
    }

    // MARK: Actions

    private func install(_ entry: SkillMarketplaceEntry) {
        Task { @MainActor in
            do {
                let skill = try await market.install(entry)
                message = AppLocalized("Installed “\(skill.name)”.")
            } catch {
                message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            showMessage = true
        }
    }
}
