//
//  TerminalSettingsView.swift
//  MinisApp
//
//  Font size and colour theme for the shell. Changes are saved at once and
//  take effect the next time the shell is opened.
//

import SwiftUI

struct TerminalSettingsView: View {
    @AppStorage(TerminalPreferences.fontSizeKey)
    private var fontSize: Double = TerminalPreferences.defaultFontSize
    @AppStorage(TerminalPreferences.themeKey)
    private var themeRaw: String = TerminalTheme.classic.rawValue

    var body: some View {
        Form {
            Section {
                HStack {
                    Text(AppLocalized("Font size"))
                    Spacer()
                    Text("\(Int(fontSize)) pt")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: $fontSize,
                    in: TerminalPreferences.fontSizeRange,
                    step: 1
                )
                Button(AppLocalized("Reset font size")) {
                    fontSize = TerminalPreferences.defaultFontSize
                }
                .disabled(Int(fontSize) == Int(TerminalPreferences.defaultFontSize))
            } header: {
                Text(AppLocalized("Font"))
            } footer: {
                Text(AppLocalized("Applies the next time you open the shell."))
            }

            Section {
                Picker(AppLocalized("Theme"), selection: $themeRaw) {
                    ForEach(TerminalTheme.allCases) { theme in
                        Text(theme.label).tag(theme.rawValue)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .onChange(of: themeRaw) { _, _ in
                    TerminalPalette.reloadTheme()
                }
            } header: {
                Text(AppLocalized("Colours"))
            }
        }
        .navigationTitle(AppLocalized("Terminal Settings"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
