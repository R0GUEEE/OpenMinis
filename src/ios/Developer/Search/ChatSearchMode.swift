//
//  ChatSearchMode.swift
//  MinisApp
//
//  [T-chat-list-search-mode] How the home list searches when you type.
//
//  Two answers to two different questions:
//
//    • Quick Filter  — "which chat was this?" Titles and the last message
//      preview, answered from memory with no database work. Instant, and it is
//      what a search field on a list usually means.
//    • Full Text     — "where did I write this?" Every message of every chat,
//      via ChatStore's search index. Slower, and finds the thing you half
//      remember.
//
//  Chosen from a long press on the search button and remembered across
//  launches; the default is Full Text, which is what the field did before the
//  choice existed.
//

import Foundation

enum ChatSearchMode: String, CaseIterable, Identifiable {
    case quick
    case full

    var id: String { rawValue }

    static let defaultsKey = "chatList.searchMode"

    var label: String {
        switch self {
        case .quick: return AppLocalized("Quick Filter")
        case .full: return AppLocalized("Full Text Search")
        }
    }

    var detail: String {
        switch self {
        case .quick: return AppLocalized("Titles and the last message only — instant.")
        case .full: return AppLocalized("Every message in every chat — finds what you half remember.")
        }
    }

    var symbol: String {
        switch self {
        case .quick: return "text.magnifyingglass"
        case .full: return "doc.text.magnifyingglass"
        }
    }
}
