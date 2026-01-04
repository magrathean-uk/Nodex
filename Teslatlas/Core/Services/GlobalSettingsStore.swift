import Foundation

enum GlobalSettingsStore {
    private static let settingsKey = "globalSettings.cache"

    static func save(_ settings: GlobalSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    static func load() -> GlobalSettings? {
        guard let data = UserDefaults.standard.data(forKey: settingsKey) else { return nil }
        return try? JSONDecoder().decode(GlobalSettings.self, from: data)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: settingsKey)
    }
}
