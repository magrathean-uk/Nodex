import NodexCore
import SwiftUI

/// The uptime checks of the selected server, and a form to add one.
struct UptimeCheckEditor: View {
    let checks: [UptimeCheck]
    /// Saves the changed list for the server that is shown.
    let save: ([UptimeCheck]) -> Void
    @State private var kind: UptimeCheckKind = .http
    @State private var target = ""
    @State private var number = ""
    @State private var problem: String?

    var body: some View {
        listCard
        addCard
    }

    private var listCard: some View {
        Card(title: "Checks", footer: "The server runs these checks, so it contacts every address in this list.") {
            if checks.isEmpty {
                Text("No checks yet.")
                    .foregroundStyle(DS.textSecondary)
            }
            ForEach(checks) { check in
                CardRow(
                    title: check.name,
                    subtitle: check.name == check.target ? nil : check.target,
                    value: check.typeSummary
                )
                .swipeActions {
                    Button("Delete", role: .destructive) { delete(check) }
                }
                .contextMenu {
                    Button("Delete", role: .destructive) { delete(check) }
                }
            }
        }
    }

    private var addCard: some View {
        Card(title: "Add a Check", footer: isFull ? "A server can have \(UptimeCheckPolicy.maxChecks) checks." : nil) {
            AppSegmentedControl(selection: $kind, options: UptimeCheckKind.allCases) { $0.title }
                .onChange(of: kind) {
                    number = ""
                    problem = nil
                }
            TextField(targetPrompt, text: $target)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .dsInputField()
            if let numberPrompt {
                TextField(numberPrompt, text: $number)
                    .keyboardType(.numberPad)
                    .dsInputField()
            }
            if let problem {
                Text(problem)
                    .font(.subheadline)
                    .foregroundStyle(DS.destructive)
            }
            Button {
                add()
            } label: {
                Label("Add Check", systemImage: "plus.circle")
            }
            .disabled(isFull || target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var isFull: Bool {
        checks.count >= UptimeCheckPolicy.maxChecks
    }

    private var targetPrompt: String {
        kind == .http ? "Web address" : "Host name or IP address"
    }

    private var numberPrompt: String? {
        switch kind {
        case .http: return "Expected status, 200 if empty"
        case .tcp: return "Port"
        case .dns, .ping: return nil
        }
    }

    private func add() {
        do {
            let check = try UptimeCheckPolicy.makeCheck(kind: kind, target: target, number: number)
            save(checks + [check])
            target = ""
            number = ""
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func delete(_ check: UptimeCheck) {
        save(checks.filter { $0.id != check.id })
    }
}
