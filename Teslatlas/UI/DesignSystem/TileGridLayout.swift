import SwiftUI

enum TileGridLayout {
    static let spacing: CGFloat = AppSpacing.m
    static let horizontalPadding: CGFloat = AppSpacing.screenPadding
    static let compactAspectRatio: CGFloat = 1.7
    static let regularAspectRatio: CGFloat = 1.8

    static func columns(for sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        let count = sizeClass == .regular ? 3 : 2
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: count)
    }

    static func tileAspectRatio(for sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .regular ? regularAspectRatio : compactAspectRatio
    }
}

private struct TileDebugGridWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var tileDebugGridWidth: CGFloat? {
        get { self[TileDebugGridWidthKey.self] }
        set { self[TileDebugGridWidthKey.self] = newValue }
    }
}

extension View {
    func tileDebugGridWidth(_ width: CGFloat? = nil) -> some View {
        environment(\.tileDebugGridWidth, width)
    }
}
