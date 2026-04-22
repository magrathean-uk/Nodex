import Foundation

enum SubscriptionProductIDSource {
    static let defaultProductIDs = ["11"]

    static func resolve(
        environment: [String: String] = Foundation.ProcessInfo.processInfo.environment,
        userDefaults: UserDefaults = .standard,
        bundle: Bundle = .main
    ) -> [String] {
        if let environmentIDs = environment["NODEX_SUBSCRIPTION_PRODUCT_IDS"] {
            let parsed = parse(environmentIDs)
            if !parsed.isEmpty {
                return parsed
            }
        }

        if let override = userDefaults.array(forKey: "NodexSubscriptionProductIDs") as? [String],
            !override.isEmpty
        {
            let parsed = override
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parsed.isEmpty {
                return parsed
            }
        }

        if let plistIDs = bundle.object(forInfoDictionaryKey: "NodexSubscriptionProductIDs") as? [String],
            !plistIDs.isEmpty
        {
            let parsed = plistIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parsed.isEmpty {
                return parsed
            }
        }

        if let plistCSV = bundle.object(forInfoDictionaryKey: "NodexSubscriptionProductIDs") as? String {
            let parsed = parse(plistCSV)
            if !parsed.isEmpty {
                return parsed
            }
        }

        return defaultProductIDs
    }

    static func parse(_ raw: String) -> [String] {
        raw
            .split(whereSeparator: { $0 == "," || $0.isWhitespace || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
