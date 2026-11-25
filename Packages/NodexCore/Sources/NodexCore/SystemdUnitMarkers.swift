public enum SystemdUnitMarkers {
    public static func droppingLeadingMarker(_ parts: [Substring]) -> [Substring] {
        guard let first = parts.first, ["●", "○", "×", "↻", "*"].contains(first) else {
            return parts
        }
        return Array(parts.dropFirst())
    }
}
