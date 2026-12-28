import AppIntents
import Foundation
import NodexCore
import SwiftUI

// MARK: - Tools Section (history + security combined)

extension SettingsView {
    /// Tools grouped by task. Every tool appears in exactly one group (SettingsToolGroup).
    var toolsSection: some View {
        ForEach(SettingsToolGroup.allCases, id: \.self) { group in
            Card(title: group.title) {
                ForEach(group.tools, id: \.self) { tool in
                    toolLink(tool)
                }
            }
        }
    }

    private func monitorKind(for tool: SettingsTool) -> MonitorToolKind? {
        switch tool {
        case .logs: return .logs
        case .processes: return .processes
        case .storage: return .storage
        case .security: return .security
        case .discovery: return .discovery
        case .anomalies: return .anomalies
        case .uptime: return .uptime
        case .integrations: return .integrations
        default: return nil
        }
    }

    @ViewBuilder
    private func toolLink(_ tool: SettingsTool) -> some View {
        if let kind = monitorKind(for: tool) {
            NavigationLink {
                MonitorToolView(kind: kind, settings: settings)
            } label: {
                CardRow(
                    title: kind.title,
                    subtitle: kind.subtitle,
                    leadingIcon: kind.icon,
                    leadingIconColor: DS.textSecondary
                )
            }
        } else {
            switch tool {
            case .metricsHistory:
                NavigationLink {
                    HistoryView()
                        .onAppear { NodexTelemetry.recordMetricView("history") }
                } label: {
                    CardRow(
                        title: "Metrics History",
                        leadingIcon: "chart.xyaxis.line",
                        leadingIconColor: DS.textSecondary
                    )
                }
                .accessibilityIdentifier("settings.metricsHistory")
            case .knownHosts:
                NavigationLink {
                    KnownHostsAuditView()
                } label: {
                    CardRow(
                        title: SettingsPlace.knownHostsTitle,
                        subtitle: "Trusted host keys and recent trust decisions.",
                        leadingIcon: "checkmark.shield",
                        leadingIconColor: DS.textSecondary
                    )
                }
                .accessibilityIdentifier("settings.knownHosts")
            case .sshKeys:
                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: SettingsPlace.sshKeysTitle,
                        value: count == 0 ? "None" : "\(count)",
                        leadingIcon: "key.horizontal",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .tmuxWorkspace:
                NavigationLink {
                    TmuxWorkspaceView(settings: settings)
                } label: {
                    let server = selectedServer
                    CardRow(
                        title: "tmux Workspace",
                        subtitle: "Remote-only resumable shell session.",
                        value: server?.tmuxEnabled == true ? "On" : "Off",
                        leadingIcon: "terminal",
                        leadingIconColor: DS.textSecondary
                    )
                }
                .accessibilityIdentifier("settings.tmuxWorkspace")
            case .diagnostics:
                NavigationLink {
                    DiagnosticsToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Diagnostics",
                        subtitle: "Local report with SSH logs and command timing.",
                        leadingIcon: "stethoscope",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .sshConfigImport:
                NavigationLink {
                    SSHConfigImportToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "SSH Config Import",
                        subtitle: "Add servers from the Host blocks of an ssh_config.",
                        leadingIcon: "square.and.arrow.down",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .healthRules:
                NavigationLink {
                    HealthRulesToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Health Rules",
                        subtitle: "What raises an alert: thresholds, services, containers, ports and web addresses.",
                        leadingIcon: "heart.text.square",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .backgroundChecks:
                NavigationLink {
                    BackgroundChecksView()
                } label: {
                    CardRow(
                        title: "Background Checks",
                        subtitle: "Notifications, and the last result of each server.",
                        leadingIcon: "bell.badge",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .appLock:
                NavigationLink {
                    AppLockSettingsToolView()
                } label: {
                    CardRow(
                        title: "App Lock",
                        subtitle: AppLockCopy.subtitle,
                        leadingIcon: "lock.shield",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .supportBundle:
                NavigationLink {
                    SupportBundleToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Support Bundle",
                        subtitle: "Download a bounded server support archive.",
                        leadingIcon: "shippingbox",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .snippets:
                NavigationLink {
                    SnippetsToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Snippets",
                        subtitle: "Saved safe commands for the tmux workspace.",
                        leadingIcon: "text.badge.plus",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .shortcuts:
                // The system's own button: it opens Nodex in the Shortcuts app.
                ShortcutsLink()
            default:
                EmptyView()
            }
        }
    }
}

enum SettingsToolRouteKind: String, Hashable, Identifiable {
    case logs
    case healthRules
    case backgroundChecks
    case uptime
    case supportBundle

    var id: String { rawValue }
}

struct SettingsToolRouteDestination: View {
    let route: AppViewModel.SettingsToolRoute
    let settings: SettingsState

    private var routeKind: SettingsToolRouteKind? {
        SettingsToolRouteKind(rawValue: route.identifier)
    }

    /// The server the tool runs on by itself. The selection can still change before the tool starts, so the tool
    /// compares it once more.
    private var autoRunServerID: UUID? { route.autoRun ? route.serverID : nil }

    var body: some View {
        Group {
            switch routeKind {
            case .logs:
                MonitorToolView(kind: .logs, settings: settings, autoRunServerID: autoRunServerID)
            case .healthRules:
                HealthRulesToolView(settings: settings, autoRunServerID: autoRunServerID)
            case .backgroundChecks:
                BackgroundChecksView()
            case .uptime:
                MonitorToolView(kind: .uptime, settings: settings, autoRunServerID: autoRunServerID)
            case .supportBundle:
                SupportBundleToolView(
                    settings: settings,
                    initialIncludeDocker: route.includeDocker,
                    autoRunServerID: autoRunServerID
                )
            case nil:
                EmptyView()
            }
        }
    }
}
