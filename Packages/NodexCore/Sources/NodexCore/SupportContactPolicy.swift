import Foundation

/// What support asks for first: which build of the app, on which device.
public enum SupportContactPolicy {
    public static let address = "contact+nodex@magrathean.uk"

    /// "6.2.0 (5)". A missing part is said to be unknown, never left out.
    public static func versionLabel(version: String?, build: String?) -> String {
        "\(version ?? "unknown") (\(build ?? "unknown"))"
    }

    /// An email to support whose subject already names the version.
    public static func mailURL(versionLabel: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        components.queryItems = [URLQueryItem(name: "subject", value: "Nodex \(versionLabel)")]
        return components.url
    }
}
