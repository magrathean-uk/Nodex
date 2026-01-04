import SwiftUI

struct PageContainer<Content: View>: View {
    let scrolls: Bool
    let content: Content

    init(scrolls: Bool = true, @ViewBuilder content: () -> Content) {
        self.scrolls = scrolls
        self.content = content()
    }

    var body: some View {
        Group {
            if scrolls {
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppLayout.pagePadding)
                        .padding(.top, AppLayout.pagePadding)
                        .padding(.bottom, AppLayout.pagePadding)
                }
            } else {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppLayout.pagePadding)
                    .padding(.top, AppLayout.pagePadding)
                    .padding(.bottom, AppLayout.pagePadding)
            }
        }
        .appBackground()
    }
}
