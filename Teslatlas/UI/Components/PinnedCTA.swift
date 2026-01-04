import SwiftUI

struct PinnedCTAContainer<Content: View>: View {
    let content: Content
    let showsDivider: Bool

    init(showsDivider: Bool = true, @ViewBuilder content: () -> Content) {
        self.showsDivider = showsDivider
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsDivider {
                Divider()
            }
            VStack {
                content
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, AppLayout.ctaHorizontalPadding)
            .padding(.vertical, AppLayout.ctaVerticalPadding)
        }
        .background(Color(.systemBackground))
    }
}

extension View {
    func pinnedCTA<Content: View>(
        showsDivider: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            PinnedCTAContainer(showsDivider: showsDivider, content: content)
        }
    }
}
