//
//  ModelRecents.swift
//  MinisApp
//
//  [T-picker-recents] "Recently Used" in the model picker.
//
//  The picker lists every model the account can reach, grouped by provider and
//  sorted by name, which is the right thing for finding a model you have never
//  used and the wrong thing for the one you keep coming back to. This keeps the
//  last few models the user picked BY HAND (a tap in the picker — group binds,
//  automatic fallback and the agent's own model_choice do not count, they are
//  not choices the user made for the session) and puts them at the top.
//
//  Persisted as entry ids in UserDefaults: an entry id is stable across
//  launches and provider refreshes, and an id whose entry has since been removed
//  simply fails to resolve and drops out of the list.
//

import Foundation

@MainActor
final class ModelRecents: ObservableObject {
    static let shared = ModelRecents()

    /// Everything is bounded: a picker row list, not a history.
    static let limit = 5
    private static let key = "modelPicker.recentEntryIds"

    /// Entry ids, most recent first.
    @Published private(set) var entryIds: [String] = []

    private init() {
        entryIds = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    /// Record a hand-picked model. Moving an existing id to the front — rather
    /// than appending — is what makes the section re-order as the user works.
    func record(_ entry: ModelEntry) {
        guard !entry.id.isEmpty else { return }
        var ids = entryIds.filter { $0 != entry.id }
        ids.insert(entry.id, at: 0)
        if ids.count > Self.limit { ids = Array(ids.prefix(Self.limit)) }
        guard ids != entryIds else { return }
        entryIds = ids
        UserDefaults.standard.set(ids, forKey: Self.key)
    }

    func clear() {
        guard !entryIds.isEmpty else { return }
        entryIds = []
        UserDefaults.standard.set([], forKey: Self.key)
    }

    /// Resolve the stored ids against the current store, in order, skipping ids
    /// that no longer exist (removed provider, renamed entry).
    func entries(in store: ProviderConfigStore) -> [ModelEntry] {
        entryIds.compactMap { store.entry(for: $0) }
    }
}
