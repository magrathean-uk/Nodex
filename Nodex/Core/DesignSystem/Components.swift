import NodexCore
import SwiftUI

// The app's building blocks are thin wrappers over system components: screens are inset grouped lists, sections are
// `Section`s, rows are `LabeledContent` with a `Label`, empty states are `ContentUnavailableView`, and controls use the
// system button, picker and field styles. Nothing here draws its own card, border, shadow or button shape.

// MARK: - ScreenScaffold

/// A screen in the system inset grouped list. The title and subtitle go to the navigation bar, which owns the large
/// title, the scroll edge effect and the back button. `content` supplies the list's sections.
struct ScreenScaffold<Content: View>: View {
    let title: String?
    let subtitle: String?
    let content: Content

    init(
        title: String? = nil,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        List {
            content
        }
        .screenList()
        .modifier(ScreenTitleModifier(title: title, subtitle: subtitle))
    }
}

/// The look every screen's list shares: inset groups close together, a small gap under the bar and, on a wide window,
/// a readable width in the middle. The margins belong to the content, so the whole width still scrolls.
private struct ScreenListModifier: ViewModifier {
    @State private var width: CGFloat = 0

    private var sideMargin: CGFloat { max(0, (width - DS.contentMaxWidth) / 2) }

    /// Without room to spare no edge is named, and the system's own side margins stay.
    private var sideEdges: Edge.Set { sideMargin > AppSpacing.xl ? .horizontal : [] }

    func body(content: Content) -> some View {
        content
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .contentMargins(.top, AppSpacing.s, for: .scrollContent)
            .contentMargins(sideEdges, sideMargin, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
    }
}

/// The system navigation title with an optional subtitle under it.
struct ScreenTitleModifier: ViewModifier {
    let title: String?
    let subtitle: String?

    func body(content: Content) -> some View {
        if let title {
            if let subtitle {
                content.navigationTitle(title).navigationSubtitle(subtitle)
            } else {
                content.navigationTitle(title)
            }
        } else {
            content
        }
    }
}

/// A monitoring screen's title with the age of its last reading and the selected server as the subtitle (#38).
/// At regular width the tab bar takes the title's place in the bar, so the same line sits above the content instead.
/// A local clock moves the age at each visible change; it adds no remote polling.
struct MonitoringTitleModifier: ViewModifier {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    let title: String
    @State private var now = Date()

    func body(content: Content) -> some View {
        let isRegular = sizeClass == .regular
        // Overview's title is the server's name already, where the bar has room to show it.
        let context = viewModel.monitoringSubtitle(
            now: now, namesServer: isRegular || title != viewModel.hostConfig.displayName)
        content
            // Empty rather than nil: the view keeps one structure, so resizing never resets the content.
            .screenTitle(title, subtitle: isRegular ? "" : context)
            .safeAreaBar(edge: .top, spacing: 0) {
                if isRegular {
                    Text(context)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(DS.textSecondary)
                        .frame(maxWidth: DS.contentMaxWidth, alignment: .leading)
                        .scenePadding(.horizontal)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, AppSpacing.xs)
                }
            }
            .task(id: viewModel.lastUpdated) { await advanceClock() }
            .onChange(of: viewModel.selectedServerID) { _, _ in now = Date() }
            .onChange(of: viewModel.connectionState) { _, _ in now = Date() }
    }

    private func advanceClock() async {
        while !Task.isCancelled {
            now = Date()
            let age = viewModel.lastUpdated.map { max(0, Date().timeIntervalSince($0)) }
            guard let wait = MonitoringContextPolicy.secondsUntilAgeLabelChange(
                lastUpdatedAge: age, expectedInterval: viewModel.configuredPollInterval)
            else { return }
            try? await Task.sleep(for: .seconds(wait))
        }
    }
}

/// The server switcher's toolbar label: the selected server's name where there is room, else only the icon.
struct ServerSwitcherLabel: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let serverName: String

    var body: some View {
        if sizeClass == .regular {
            Label(serverName, systemImage: "server.rack")
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
        } else {
            Label("Switch Server", systemImage: "server.rack")
        }
    }
}

extension View {
    /// The shared style of a screen's list.
    func screenList() -> some View {
        modifier(ScreenListModifier())
    }

    func monitoringTitle(_ title: String) -> some View {
        modifier(MonitoringTitleModifier(title: title))
    }

    /// Puts a screen's title and subtitle in the navigation bar.
    func screenTitle(_ title: String, subtitle: String? = nil) -> some View {
        modifier(ScreenTitleModifier(title: title, subtitle: subtitle))
    }

    /// A list row that shows its content on the list background, without a section cell: for a control strip such
    /// as a segmented picker or a status line that belongs above the sections.
    func plainListRow() -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: AppSpacing.xs, leading: 0, bottom: AppSpacing.xs, trailing: 0))
    }
}

// MARK: - Card (list section)

/// A list section with an optional header and footer.
struct Card<Content: View>: View {
    let title: String?
    let footer: String?
    let content: Content

    init(title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            if let title {
                Text(title)
            }
        } footer: {
            if let footer {
                Text(footer)
            }
        }
    }
}

// MARK: - CardRow

/// A list row: a system `Label` (icon, title, optional subtitle) with an optional value and trailing accessory.
/// With an action the row is a list button, which the system highlights; `role` colours a destructive row.
struct CardRow<Accessory: View>: View {
    let title: String
    let subtitle: String?
    let value: String?
    let leadingIcon: String?
    let leadingIconColor: Color
    let accessory: Accessory
    let isMonospaced: Bool
    let role: ButtonRole?
    let action: (() -> Void)?

    init(
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        leadingIcon: String? = nil,
        leadingIconColor: Color = DS.textSecondary,
        isMonospaced: Bool = false,
        role: ButtonRole? = nil,
        action: (() -> Void)? = nil,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.leadingIcon = leadingIcon
        self.leadingIconColor = leadingIconColor
        self.isMonospaced = isMonospaced
        self.role = role
        self.action = action
        self.accessory = accessory()
    }

    var body: some View {
        if let action {
            Button(role: role, action: action) { row }
        } else {
            row
        }
    }

    private var valueKind: ValueRowKind {
        value.map(ValueRowPolicy.classify) ?? .text
    }

    private var row: some View {
        LabeledContent {
            HStack(spacing: AppSpacing.s) {
                if let value, valueKind != .technical {
                    Text(value)
                        .font(isMonospaced ? Font.body.monospacedDigit() : Font.body)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .modifier(NumericTransition(isNumber: valueKind == .number, value: value))
                }
                accessory
            }
        } label: {
            if let leadingIcon {
                Label {
                    titleStack
                } icon: {
                    Image(systemName: leadingIcon)
                        .foregroundStyle(role == .destructive ? DS.destructive : leadingIconColor)
                }
            } else {
                titleStack
            }
        }
    }

    private var titleStack: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            Text(title)
                .foregroundStyle(role == .destructive ? DS.destructive : DS.textPrimary)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
            }
            if let value, valueKind == .technical {
                // Addresses and paths take their own line, keep left-to-right order in any layout direction,
                // and shorten in the middle so the distinguishing end stays visible. The full value is selectable where the row has no tap action.
                Text(value)
                    .font(.body.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .modifier(SelectableUnlessTappable(isTappable: action != nil))
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Marks a tappable row that leads somewhere without a navigation link, whose arrow the system draws.
struct RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(DS.textTertiary)
            .accessibilityHidden(true)
    }
}

/// Technical values are selectable only on rows without their own tap action, so a long press never fights
/// the row's button.
private struct SelectableUnlessTappable: ViewModifier {
    let isTappable: Bool

    func body(content: Content) -> some View {
        if isTappable {
            content
        } else {
            content.textSelection(.enabled)
        }
    }
}

/// Rolls only figures; status text and identifiers change without a counter animation.
private struct NumericTransition: ViewModifier {
    let isNumber: Bool
    let value: String

    func body(content: Content) -> some View {
        if isNumber {
            content
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        } else {
            content
        }
    }
}

// MARK: - Status labels

/// A status word in its semantic colour, with an optional SF Symbol: the system's inline status style.
struct Chip: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        Group {
            if let icon {
                Label(text, systemImage: icon)
            } else {
                Text(text)
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(color)
        .labelStyle(.titleAndIcon)
    }
}

enum DSChipStyle {
    case statusSuccess
    case statusWarning
    case statusDanger
    case statusNeutral
    case tagAccent
    case tagSecondary
}

struct DSChip: View {
    let text: String
    let style: DSChipStyle
    let icon: String?

    init(text: String, style: DSChipStyle, icon: String? = nil) {
        self.text = text
        self.style = style
        self.icon = icon
    }

    private var tint: Color {
        switch style {
        case .statusSuccess: return DS.success
        case .statusWarning: return DS.warning
        case .statusDanger:  return DS.destructive
        case .statusNeutral: return DS.textSecondary
        case .tagAccent:     return DS.accentPrimary
        case .tagSecondary:  return DS.textSecondary
        }
    }

    var body: some View {
        Chip(text: text, color: tint, icon: icon)
    }
}

// MARK: - AppSegmentedControl

/// The system segmented picker.
struct AppSegmentedControl<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String

    var body: some View {
        Picker(selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(label(option)).tag(option)
            }
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

struct DSSegmentedControl<Option: Hashable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    var body: some View {
        AppSegmentedControl(selection: $selection, options: options, label: label)
    }
}

// MARK: - Action buttons

extension View {
    /// The screen's main action: the system prominent glass button at full width.
    func primaryActionButton() -> some View {
        buttonStyle(.glassProminent)
            .controlSize(.large)
            .buttonSizing(.flexible)
    }

    /// A secondary full-width action beside or under the main one.
    func secondaryActionButton() -> some View {
        buttonStyle(.glass)
            .controlSize(.large)
            .buttonSizing(.flexible)
    }
}

// MARK: - EmptyStateCard

/// The system empty state.
struct EmptyStateCard: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(subtitle)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - DSInputField modifier

extension View {
    /// A text field in a list row: the system body style with no extra chrome.
    func dsInputField() -> some View {
        font(DS.inputFont)
            .textFieldStyle(.plain)
    }
}
