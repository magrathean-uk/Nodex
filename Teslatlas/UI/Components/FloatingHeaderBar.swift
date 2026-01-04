import SwiftUI

struct FloatingHeaderBar<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, AppSpacing.l)
            .padding(.vertical, AppSpacing.s)
            .frame(minHeight: AppLayout.tabBarMinHeight)
            .glassPill(padding: 0)
            .padding(.horizontal, AppSpacing.screenPadding)
            .padding(.top, AppSpacing.xs)
    }
}
