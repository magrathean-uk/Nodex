import Foundation
import SwiftData
import UIKit

#if DEBUG
/// UI-test launch hooks. Compiled only into Debug and Dev builds: a Release (App Store)
/// build uses the inert stub below, so no launch argument can wipe state or switch the
/// credential backend there.
enum UITestBootstrap {
    private static let enabledArgument = "-NODEX_UI_TESTING"
    private static let resetArgument = "-NODEX_UI_TEST_RESET"
    private static let directKeyImportArgument = "-NODEX_UI_TEST_DIRECT_KEY_IMPORT"
    private static let wideCapacitiesArgument = "-NODEX_UI_TEST_WIDE_CAPACITIES"
    // iOS simulator keeps /tmp inside the app sandbox, so this stays process-local.
    private static let runtimeConfigPath = "/tmp/nodex-ui-test-config.plist"

    struct IdentityFixture {
        let name: String
        let text: String
    }

    static var isEnabled: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(enabledArgument)
    }

    static var shouldResetPersistentState: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(resetArgument)
    }

    static var shouldUseDirectKeyImport: Bool {
        Foundation.ProcessInfo.processInfo.arguments.contains(directKeyImportArgument)
    }

    /// The demo volume reports the widest capacities that a server normally has, for the layout check of the volume rows.
    static var usesWideCapacities: Bool {
        isEnabled && Foundation.ProcessInfo.processInfo.arguments.contains(wideCapacitiesArgument)
    }

    static var keyFixture: IdentityFixture? {
        guard isEnabled, shouldUseDirectKeyImport else { return nil }
        guard
            let rawText = runtimeValue(forKey: "NODEX_UI_TEST_KEY_TEXT")
        else {
            return nil
        }

        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let name = runtimeValue(forKey: "NODEX_UI_TEST_KEY_NAME")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return IdentityFixture(
            name: (name?.isEmpty == false ? name : nil) ?? "ImportedKey",
            text: text
        )
    }

    @MainActor
    static func prepareProcess() {
        guard isEnabled else { return }

        UIView.setAnimationsEnabled(false)

        guard shouldResetPersistentState else { return }

        let defaults = UserDefaults.standard
        if let bundleID = Bundle.main.bundleIdentifier {
            defaults.removePersistentDomain(forName: bundleID)
        }
        defaults.set(false, forKey: "hasCompletedOnboarding")
        defaults.removeObject(forKey: "isDemoMode")
        defaults.removeObject(forKey: "com.nodex.servers")
        defaults.removeObject(forKey: "com.nodex.favoriteServers")
        defaults.removeObject(forKey: "com.nodex.autoconnect")
        defaults.removeObject(forKey: "com.nodex.metrics.history")
        defaults.removeObject(forKey: "com.nodex.swiftdata.migrated.v1")
        defaults.synchronize()
    }

    @MainActor
    static func resetPersistentStateIfNeeded(using container: ModelContainer) {
        guard isEnabled, shouldResetPersistentState else { return }

        let context = container.mainContext
        deleteAll(ServerConfigRecord.self, in: context)
        deleteAll(KnownHostKeyRecord.self, in: context)
        deleteAll(KnownHostTrustEventRecord.self, in: context)
        deleteAll(SSHKeyRecord.self, in: context)
        deleteAll(MetricRecordData.self, in: context)
        try? context.save()

        KeychainHelper.deleteAll()
        MetricsStore.shared.resetAll()
        KnownHostsStore.shared.configure(context: context)
        SSHKeyStore.shared.configure(context: context)
    }

    private static func runtimeValue(forKey key: String) -> String? {
        let environment = Foundation.ProcessInfo.processInfo.environment
        if let value = environment[key], !value.isEmpty {
            return value
        }

        guard
            let data = FileManager.default.contents(atPath: runtimeConfigPath),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dictionary = plist as? [String: String]
        else {
            return nil
        }

        return dictionary[key]
    }

    private static func deleteAll<T: PersistentModel>(_ type: T.Type, in context: ModelContext) {
        let descriptor = FetchDescriptor<T>()
        guard let items = try? context.fetch(descriptor) else { return }
        for item in items {
            context.delete(item)
        }
    }
}
#else
/// Release stub: same API as the DEBUG hooks, all inert, so call sites compile unchanged.
enum UITestBootstrap {
    struct IdentityFixture {
        let name: String
        let text: String
    }

    static var isEnabled: Bool { false }

    static var usesWideCapacities: Bool { false }

    static var keyFixture: IdentityFixture? { nil }

    @MainActor
    static func prepareProcess() {}

    @MainActor
    static func resetPersistentStateIfNeeded(using container: ModelContainer) {}
}
#endif
