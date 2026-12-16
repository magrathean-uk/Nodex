import SwiftUI

extension SettingsView {
    var appearanceSection: some View {
        Card(title: "Appearance") {
            Picker(selection: themeBinding) {
                Text("System").tag(0)
                Text("Light").tag(1)
                Text("Dark").tag(2)
            } label: {
                Label("Theme", systemImage: "paintpalette")
            }
            .pickerStyle(.menu)
        }
    }

    var themeBinding: Binding<Int> {
        Binding(
            get: { themeSelection },
            set: { themeSelection = $0 }
        )
    }
}
