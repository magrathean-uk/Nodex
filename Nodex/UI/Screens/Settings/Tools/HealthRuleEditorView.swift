import Foundation
import NodexCore
import SwiftUI

/// Edits one health rule or makes a new one. Nothing is saved until the values pass `HealthRuleDraft`.
struct HealthRuleEditorView: View {
    let isNew: Bool
    /// The server's rules, against which a second rule for the same thing is refused.
    let existing: [HealthRule]
    let onSave: @MainActor (HealthRule) -> Void
    let onDelete: @MainActor (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: HealthRuleDraft
    @State private var problem: String?

    init(
        draft: HealthRuleDraft, isNew: Bool, existing: [HealthRule],
        onSave: @escaping @MainActor (HealthRule) -> Void, onDelete: @escaping @MainActor (UUID) -> Void
    ) {
        self.isNew = isNew
        self.existing = existing
        self.onSave = onSave
        self.onDelete = onDelete
        _draft = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack {
            ScreenScaffold {
                ruleSection
                valuesSection
                if let problem {
                    Card {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(DS.destructive)
                    }
                }
                if !isNew {
                    Card {
                        CardRow(
                            title: "Delete Rule",
                            leadingIcon: "trash",
                            role: .destructive,
                            action: {
                                onDelete(draft.id)
                                dismiss()
                            }
                        )
                    }
                }
            }
            .navigationTitle(isNew ? "New Rule" : draft.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
            .onChange(of: draft) { _, _ in problem = nil }
        }
    }

    private var ruleSection: some View {
        Card {
            if isNew {
                Picker("Watch", selection: $draft.kind) {
                    ForEach(HealthRuleDraft.Kind.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.menu)
            }
            Toggle("Enabled", isOn: $draft.enabled)
        }
    }

    @ViewBuilder
    private var valuesSection: some View {
        if draft.kind.isThreshold {
            Card(title: "Usage", footer: "The value is measured once per check, not over time.") {
                Stepper("Warning at \(Int(draft.warning))%", value: $draft.warning, in: 1...100, step: 1)
                Stepper("Critical at \(Int(draft.critical))%", value: $draft.critical, in: 1...100, step: 1)
            }
        } else {
            Card(title: draft.kind.title, footer: footer) {
                fields
                Picker("Raises", selection: $draft.severity) {
                    Text("Info, without a notification").tag(HealthRuleSeverity.info)
                    Text("Warning").tag(HealthRuleSeverity.warning)
                    Text("Critical").tag(HealthRuleSeverity.critical)
                }
                .pickerStyle(.menu)
            }
        }
    }

    @ViewBuilder
    private var fields: some View {
        switch draft.kind {
        case .cpu, .memory, .disk, .gpu:
            EmptyView()
        case .anyService:
            textField("Except", placeholder: "example.service", text: $draft.excluded)
        case .service:
            textField("Service", placeholder: "nginx.service", text: $draft.name)
        case .container:
            textField("Container", placeholder: "web", text: $draft.name)
        case .port:
            textField("TCP port", placeholder: "8080", text: $draft.port)
                .keyboardType(.numberPad)
        case .web:
            textField("Address", placeholder: "https://example.com/health", text: $draft.url)
                .keyboardType(.URL)
            textField("Name", placeholder: "Optional", text: $draft.name)
        }
    }

    private func textField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        LabeledContent(label) {
            TextField(label, text: text, prompt: Text(placeholder))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
        }
    }

    private var footer: String? {
        switch draft.kind {
        case .cpu, .memory, .disk, .gpu: return nil
        case .anyService:
            return "One alert for each systemd service in the failed state. Separate exceptions with commas."
        case .service: return "Alerts when systemd reports the service as failed, not when it was stopped on purpose."
        case .container:
            return "Alerts when the container is stopped, removed or fails its health check. The list is read without sudo."
        case .port: return "Alerts when nothing on the server listens on this port."
        case .web:
            return "A public address is checked from this device in the background, any other address on the server."
        }
    }

    private func save() {
        do {
            onSave(try draft.rule(among: existing))
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
