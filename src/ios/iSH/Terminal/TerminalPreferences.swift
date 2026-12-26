//
//  TerminalPreferences.swift
//  MinisApp
//
//  User-chosen terminal font size and colour theme. Stored in UserDefaults
//  so the shell view and the canvas read the same values. Defaults match
//  the terminal's previous fixed look (Menlo 12, black on white-ish text).
//

import SwiftUI

enum TerminalTheme: String, CaseIterable, Identifiable {
    case classic   // black background, light text (current look)
    case solarized // dark solarized base
    case light     // white background, dark text

    var id: String { rawValue }

    var label: String {
        switch self {
        case .classic: return AppLocalized("Classic")
        case .solarized: return AppLocalized("Solarized")
        case .light: return AppLocalized("Light")
        }
    }

    var background: Color {
        switch self {
        case .classic: return .black
        case .solarized: return Color(red: 0.0, green: 0.169, blue: 0.212)
        case .light: return .white
        }
    }
}

enum TerminalPreferences {
    static let fontSizeKey = "terminalFontSize"
    static let themeKey = "terminalTheme"

    static let defaultFontSize: Double = 12
    static let fontSizeRange: ClosedRange<Double> = 9...20

    /// Clamp a stored value into the supported range. Used on read so a
    /// hand-edited or out-of-range default can never break the grid.
    static func clampedFontSize(_ value: Double) -> Double {
        min(max(value, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    static func fontSize(_ defaults: UserDefaults = .standard) -> Double {
        let stored = defaults.object(forKey: fontSizeKey) as? Double ?? defaultFontSize
        return clampedFontSize(stored)
    }

    static func theme(_ defaults: UserDefaults = .standard) -> TerminalTheme {
        TerminalTheme(rawValue: defaults.string(forKey: themeKey) ?? "") ?? .classic
    }
}
