import Foundation
import Testing

struct FeatureExpansionSourceTests {
    @Test
    func settingsExposeExpandedTools() throws {
        let text = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")

        for required in [
            "Diagnostics",
            "SSH Config Import",
            "Health Rules",
            "App Lock",
            "Support Bundle",
            "Snippets",
            "Log Explorer",
            "Processes",
            "Storage Health",
            "Security & Updates",
            "Discovery",
            "Anomalies",
            "Uptime Checks",
            "Integrations",
            "ShortcutsLink()"
        ] {
            #expect(text.contains(required), "Missing settings tool: \(required)")
        }
        // The Containers tab opens a container's log; a second reader here asked for its name to be typed.
        #expect(!text.contains("Docker Logs"))
    }

    @Test
    func appLockUsesLocalAuthenticationAndTheLockScreenRecordsNothing() throws {
        let text = try SourceHarness.text("Nodex/UI/Navigation/ContentGate.swift")

        #expect(text.contains("LocalAuthentication"))
        #expect(text.contains("AppLockState"))
        #expect(!text.contains("Sentry") && !text.contains("Telemetry"))
    }

    /// `AppLockState` only locks if the gate reports every scene change to it.
    @Test
    func appLockReceivesEverySceneChange() throws {
        let text = try SourceHarness.text("Nodex/UI/Navigation/ContentGate.swift")

        #expect(text.contains("case .inactive, .background:"))
        #expect(text.contains("appLock.sceneDidLeaveActive(toBackground: phase == .background, at: .now)"))
        #expect(text.contains("if appLock.sceneDidBecomeActive(at: .now) {"))
    }

    @Test
    func networkStreamingUsesBoundedParser() throws {
        let text = try SourceHarness.text("Nodex/Models/Stores/Stores.swift")

        #expect(text.contains("NetworkStreamFrameParser"))
        #expect(!text.contains("buffer += chunk"))
    }

    @Test
    func sshExecutorRecordsCommandMetrics() throws {
        let text = try SourceHarness.text("Nodex/Services/SSH/Client/RealSSHExecutor.swift")

        #expect(text.contains("CommandMetricsRecorder"))
        #expect(text.contains("recordCommandMetric"))
    }

    @Test
    func appUsesSharedFreshnessPolicyInsteadOfLocalCopy() throws {
        let text = try SourceHarness.text("Nodex/App/PollingService.swift")

        #expect(text.contains("import NodexCore"))
        #expect(!text.contains("enum PollingFreshnessState"))
        #expect(!text.contains("enum PollingLifecyclePolicy"))
    }

    @Test
    func servicesPreferJSONOutputAndSharedStatePolicy() throws {
        let commands = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")
        let parsers = try SourceHarness.text("Nodex/Services/SSH/Parsers/Parsers.swift")

        #expect(commands.contains("--output=json"))
        #expect(parsers.contains("SystemdServiceStatePolicy"))
    }

    @Test
    func onboardingUsesSharedPreflightPolicy() throws {
        let flow = try SourceHarness.text("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        let authStep = try SourceHarness.text("Nodex/UI/Screens/Onboarding/OnboardingConnectionAuthStep.swift")

        #expect(flow.contains("OnboardingPreflightPolicy"))
        #expect(authStep.contains("preflight"))
    }

    @Test
    func capabilityProbeV2CoversServiceJournalAndPrivilegeFacts() throws {
        let commands = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")
        // Marker handling lives in NodexCore; Parsers.swift only calls through to it.
        func codeOnly(_ text: String) -> String {
            text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
        }
        let parser = codeOnly(try SourceHarness.text("Packages/NodexCore/Sources/NodexCore/CapabilityProbeParser.swift"))
        let parsers = codeOnly(try SourceHarness.text("Nodex/Services/SSH/Parsers/Parsers.swift"))
        let models = try SourceHarness.text("Nodex/Models/Models.swift")

        #expect(parsers.contains("CapabilityProbeParser.parse(raw)"))

        for marker in [
            "HAS_SYSTEMCTL",
            "HAS_JOURNALCTL",
            "HAS_SUDO",
            "PASSWORDLESS_SUDO",
            "PACKAGE_MANAGER="
        ] {
            #expect(commands.contains(marker), "Missing capability probe marker: \(marker)")
            #expect(parser.contains("\"\(marker.replacingOccurrences(of: "=", with: ""))\""), "Missing parser handling for: \(marker)")
        }

        for field in [
            "hasSystemctl",
            "hasJournalctl",
            "hasSudo",
            "passwordlessSudo",
            "packageManager"
        ] {
            #expect(models.contains(field), "Missing capability field: \(field)")
        }
    }

    @Test
    func logSurfacesUseBoundedWindowPaging() throws {
        let settings = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        let alerts = try SourceHarness.text("Nodex/UI/Common/AlertsView.swift")

        for required in ["windowEnd", "Older", "Latest", "Newer"] {
            #expect(settings.contains(required), "Missing log explorer paging control: \(required)")
            #expect(alerts.contains(required), "Missing service journal paging control: \(required)")
        }
    }

    @Test
    func serviceDetailUsesSystemdShowFacts() throws {
        let stores = try SourceHarness.text("Nodex/Models/Stores/Stores.swift")
        let services = try SourceHarness.text("Nodex/UI/Screens/Services/ServicesView.swift")
        let app = try SourceHarness.text("Nodex/App/AppViewModel+Services.swift")

        #expect(stores.contains("fetchServiceDetails"))
        #expect(stores.contains("HardenedCommandBuilder.serviceDetails"))
        #expect(app.contains("fetchServiceDetails(serviceName:"))
        #expect(services.contains("Unit Facts"))
        #expect(services.contains("Loading systemd facts"))
    }

    @Test
    func actionsRecordLocalTranscriptEvidence() throws {
        let app = try SourceHarness.text("Nodex/App/AppViewModel+Services.swift")
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let services = try SourceHarness.text("Nodex/UI/Screens/Services/ServicesView.swift")

        #expect(app.contains("appendActionTranscript"))
        #expect(app.contains("ActionTranscriptEntry"))
        #expect(helpers.contains("Recent action transcripts"))
        #expect(services.contains("Recorded"))
        #expect(services.contains("recentActionTranscripts"))
    }

    @Test
    func supportBundleMergesLocalEvidenceFiles() throws {
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let core = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore")
        let settings = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")

        #expect(helpers.contains("SupportBundleAttachmentPolicy.attachments"))
        #expect(helpers.contains(".nodexbundle"))
        #expect(helpers.contains("remote-support.tgz"))
        #expect(helpers.contains("CommandMetricScope.samples("))
        // The journal is shared only on request.
        #expect(settings.contains("@State private var includeJournal = false"))
        #expect(core.contains("nodex-local-diagnostics.txt"))
        #expect(core.contains("nodex-action-transcripts.txt"))
        #expect(settings.contains("local evidence") || settings.contains("local diagnostics"))
    }

    @Test
    func alertsSupportLocalAcknowledgeAndSnooze() throws {
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let alerts = try SourceHarness.text("Nodex/UI/Common/AlertsView.swift")
        let models = try SourceHarness.text("Nodex/Models/Models.swift")

        #expect(helpers.contains("acknowledgeAlert("))
        #expect(helpers.contains("snoozeAlert("))
        #expect(helpers.contains("applyAlertOverridesForSelectedServer"))
        #expect(alerts.contains("Acknowledge"))
        #expect(alerts.contains("Snooze 1h"))
        #expect(alerts.contains("Snooze 24h"))
        #expect(alerts.contains("Clear"))
        #expect(models.contains("AlertLocalState"))
        #expect(models.contains("Snoozed"))
        #expect(models.contains("Acked"))
    }

    @Test
    func serversSupportLocalGroupsAndTags() throws {
        let models = try SourceHarness.text("Nodex/Models/Models.swift")
        let records = try SourceHarness.text("Nodex/Models/Data/PersistentModels.swift")
        let detail = try SourceHarness.text("Nodex/UI/Screens/Settings/ServerDetailView.swift")
        let shell = try SourceHarness.text("Nodex/UI/Navigation/RootTabShell.swift")

        #expect(models.contains("groupName"))
        #expect(models.contains("tags"))
        #expect(records.contains("groupName"))
        #expect(records.contains("tags"))
        #expect(detail.contains("Group"))
        #expect(detail.contains("Tags"))
        #expect(shell.contains("Ungrouped"))
        #expect(shell.contains("serverSectionsForSwitcher"))
    }

    @Test
    func fleetBoardSupportsFavoritesGroupsAndTags() throws {
        let overview = try SourceHarness.text("Nodex/UI/Screens/Dashboard/OverviewFleetSnapshot.swift")

        #expect(overview.contains("FleetSnapshotFilter"))
        #expect(overview.contains("Snapshot") && overview.contains("ValueRowPolicy.favouritesLabel"))
        #expect(overview.contains("No group"))
        #expect(overview.contains("\"#\\(tag)\""))
        #expect(overview.contains("filterOptions"))
        #expect(overview.contains("filterSelection"))
    }

    @Test
    func healthRulesOfferSuggestedRolePacks() throws {
        let settings = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        let core = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore")

        #expect(settings.contains("Suggested Packs"))
        #expect(settings.contains("Apply Pack"))
        #expect(settings.contains("HealthRuleBulkApplyPolicy"))
        #expect(settings.contains("com.nodex.healthRulesByServer"))
        #expect(settings.contains("HealthRulePackPolicy"))
        #expect(core.contains("HealthRulePackID"))
        #expect(core.contains("HealthRuleBulkTarget"))
        #expect(core.contains("ruleSet(for packID:"))
        #expect(core.contains("webStack"))
        #expect(core.contains("dockerHost"))
        #expect(core.contains("gpuWorker"))
    }

    @Test
    func containerReadPathGroupsComposeAndPods() throws {
        let docker = try SourceHarness.text("Nodex/UI/Screens/Docker/DockerView.swift")
        let parser = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore/DockerOutputParser.swift")
        let models = try SourceHarness.text("Nodex/Models/Models.swift")
        let core = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore/ContainerGroupingPolicy.swift")

        #expect(docker.contains("ContainerGroupingPolicy"))
        #expect(docker.contains("Compose"))
        #expect(docker.contains("Pod"))
        #expect(docker.contains("Healthy"))
        #expect(docker.contains("Partly running"))
        #expect(docker.contains("group.attentionText"))
        #expect(parser.contains("io.podman.compose.project"))
        #expect(parser.contains("io.podman.pod.name"))
        #expect(models.contains("podName"))
        #expect(core.contains("ContainerGroupKind"))
        #expect(core.contains("ContainerGroupHealth"))
        #expect(core.contains("standalone"))
    }

    @Test
    func containerLogDrillDownUsesBoundedPagingAndSearch() throws {
        let docker = try SourceHarness.text("Nodex/UI/Screens/Docker/DockerView.swift")
        let core = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore")
        let stores = try SourceHarness.text("Nodex/Models/Stores/Stores.swift")

        for required in ["Older", "Latest", "Newer", "windowEnd", "fetchDockerLogExplorer"] {
            #expect(docker.contains(required), "Missing container log drill control: \(required)")
        }
        #expect(core.contains("DockerLogExplorerPolicy"))
        #expect(core.contains("--until"))
        #expect(stores.contains("windowEnd"))
    }

    @Test
    func containerDetailShowsBoundedEventTimeline() throws {
        let docker = try SourceHarness.text("Nodex/UI/Screens/Docker/DockerView.swift")
        let stores = try SourceHarness.text("Nodex/Models/Stores/Stores.swift")
        let parser = try SourceHarness.text("Nodex/Services/SSH/Parsers/Parsers.swift")
        let safety = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore/CommandSafety.swift")

        #expect(docker.contains("Card(title: \"Events\""))
        #expect(docker.contains("fetchDockerTimeline"))
        #expect(docker.contains("Older"))
        #expect(docker.contains("Latest"))
        #expect(docker.contains("Newer"))
        #expect(stores.contains("fetchDockerEvents"))
        #expect(parser.contains("parseDockerEvents"))
        #expect(safety.contains("public static func dockerEvents("))
        #expect(safety.contains("events --filter type=container"))
    }

    @Test
    func savedLogSearchesAppearAcrossJournalAndContainerTools() throws {
        let docker = try SourceHarness.text("Nodex/UI/Screens/Docker/DockerView.swift")
        let tools = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        let settings = try SourceHarness.text("Nodex/Models/Stores/SettingsState.swift")
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let policies = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore")

        #expect(docker.contains("Saved Searches"))
        #expect(docker.contains("saveCurrentSearch"))
        #expect(tools.contains("Saved Searches"))
        #expect(tools.contains("saveCurrentSearch"))
        #expect(settings.contains("savedLogSearches"))
        #expect(settings.contains("saveLogSearch"))
        #expect(helpers.contains("savedLogSearchesByServerID"))
        #expect(helpers.contains("saveSavedLogSearches"))
        #expect(policies.contains("SavedLogSearchPolicy"))
    }

    @Test
    func containerActivityTimelineUsesLogsEventsAndLocalActionEvidence() throws {
        let docker = try SourceHarness.text("Nodex/UI/Screens/Docker/DockerView.swift")
        let appDocker = try SourceHarness.text("Nodex/App/AppViewModel+Docker.swift")
        let policies = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore")

        #expect(docker.contains("Activity Timeline"))
        #expect(docker.contains("fetchDockerTimeline"))
        #expect(appDocker.contains("feature: \"docker."))
        #expect(appDocker.contains("appendActionTranscript"))
        #expect(appDocker.contains("fetchDockerTimeline"))
        #expect(policies.contains("ContainerIncidentTimelinePolicy"))
    }

    @Test
    func serviceActivityTimelineUsesJournalAndLocalActionEvidence() throws {
        let services = try SourceHarness.text("Nodex/UI/Screens/Services/ServicesView.swift")
        let appServices = try SourceHarness.text("Nodex/App/AppViewModel+Services.swift")
        let policies = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore")

        #expect(services.contains("Activity Timeline"))
        #expect(services.contains("fetchServiceTimeline"))
        #expect(appServices.contains("fetchServiceTimeline"))
        #expect(appServices.contains("recentActionTranscripts(for: serviceName"))
        #expect(policies.contains("ServiceIncidentTimelinePolicy"))
    }

    @Test
    func appIntentsExposeOpenTabAndRefreshCurrentServer() throws {
        let intents = try SourceHarness.text("Nodex/App/NodexAppIntents.swift")
        let root = try SourceHarness.text("Nodex/UI/Navigation/RootTabView.swift")
        let app = try SourceHarness.text("Nodex/App/AppViewModel.swift")

        #expect(intents.contains("import AppIntents"))
        #expect(intents.contains("enum NodexTabIntentValue"))
        #expect(intents.contains("struct OpenNodexTabIntent"))
        #expect(intents.contains("struct NodexServerEntity"))
        #expect(intents.contains("struct NodexServerQuery"))
        #expect(intents.contains("struct NodexServiceEntity"))
        #expect(intents.contains("struct NodexServiceQuery"))
        #expect(intents.contains("struct NodexContainerEntity"))
        #expect(intents.contains("struct NodexContainerQuery"))
        #expect(intents.contains("struct OpenServerInNodexIntent"))
        #expect(intents.contains("struct RefreshCurrentServerIntent"))
        #expect(intents.contains("struct RefreshServerInNodexIntent"))
        #expect(intents.contains("struct OpenServiceInNodexIntent"))
        #expect(intents.contains("struct OpenContainerInNodexIntent"))
        #expect(intents.contains("enum NodexServiceShortcutActionValue"))
        #expect(intents.contains("enum NodexContainerShortcutActionValue"))
        #expect(intents.contains("struct RunServiceActionInNodexIntent"))
        #expect(intents.contains("struct RunContainerActionInNodexIntent"))
        #expect(intents.contains("struct RunHealthChecksInNodexIntent"))
        #expect(intents.contains("struct OpenLogsInNodexIntent"))
        #expect(intents.contains("struct RunUptimeChecksInNodexIntent"))
        #expect(intents.contains("struct CreateSupportBundleInNodexIntent"))
        #expect(intents.contains("NodexShortcutServerCatalogStore"))
        #expect(intents.contains("NodexShortcutServiceCatalogStore"))
        #expect(intents.contains("NodexShortcutContainerCatalogStore"))
        #expect(intents.contains("serverID"))
        #expect(intents.contains("serviceID"))
        #expect(intents.contains("containerID"))
        #expect(intents.contains("serviceActionIdentifier"))
        #expect(intents.contains("containerActionIdentifier"))
        #expect(intents.contains("settingsToolIdentifier"))
        #expect(intents.contains("static let supportedModes: IntentModes = .foreground(.immediate)"))
        #expect(intents.contains("struct NodexAppShortcuts"))
        #expect(root.contains("consumePendingIntentRoute"))
        #expect(root.contains("route.serverID"))
        #expect(root.contains("route.serviceID"))
        #expect(root.contains("route.containerID"))
        #expect(root.contains("route.serviceActionIdentifier"))
        #expect(root.contains("route.containerActionIdentifier"))
        #expect(root.contains("pendingSettingsToolRoute"))
        #expect(root.contains("pendingServiceRoute"))
        #expect(root.contains("pendingContainerRoute"))
        #expect(app.contains("userDefaultsIntentRouteKey"))
        #expect(app.contains("ServiceRoute"))
        #expect(app.contains("ContainerRoute"))
    }

    @Test
    func appSyncsServerShortcutCatalogForSystemSurfaces() throws {
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let intents = try SourceHarness.text("Nodex/App/NodexAppIntents.swift")
        let shared = try SourceHarness.text("Nodex/App/NodexSystemSurfaceStore.swift")

        #expect(helpers.contains("updateSystemSurfaceCatalog"))
        #expect(helpers.contains("updateServiceShortcutCatalog"))
        #expect(helpers.contains("updateContainerShortcutCatalog"))
        #expect(helpers.contains("NodexShortcutServerCatalogEntry"))
        #expect(helpers.contains("NodexShortcutServerCatalogStore.save"))
        #expect(helpers.contains("NodexShortcutServiceCatalogEntry"))
        #expect(helpers.contains("NodexShortcutServiceCatalogStore.saveServices"))
        #expect(helpers.contains("NodexShortcutContainerCatalogEntry"))
        #expect(helpers.contains("NodexShortcutContainerCatalogStore.saveContainers"))
        #expect(helpers.contains("selectedServerID"))
        #expect(shared.contains("com.nodex.shortcuts.servers"))
        #expect(shared.contains("com.nodex.shortcuts.selectedServerID"))
        #expect(shared.contains("com.nodex.shortcuts.services"))
        #expect(shared.contains("com.nodex.shortcuts.containers"))
        #expect(intents.contains("NodexSystemSurfaceStorage.defaults"))
    }

    @Test
    func settingsCanOpenAndAutoRunToolRoutesFromSystemSurfaces() throws {
        let settingsView = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsView.swift")
        let tools = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        let models = try SourceHarness.text("Nodex/App/AppViewModel.swift")

        #expect(models.contains("SettingsToolRoute"))
        #expect(models.contains("pendingSettingsToolRoute"))
        #expect(settingsView.contains("SettingsToolRouteDestination"))
        #expect(settingsView.contains("consumePendingToolRoute"))
        #expect(tools.contains("enum SettingsToolRouteKind"))
        #expect(tools.contains("case logs"))
        #expect(tools.contains("case uptime"))
        #expect(tools.contains("initialAutoRun"))
        #expect(tools.contains("await evaluate()"))
        #expect(tools.contains("await createBundle()"))
        #expect(tools.contains("MonitorToolView(kind: .logs"))
        #expect(tools.contains("MonitorToolView(kind: .uptime"))
    }

    @Test
    func servicesCanOpenPendingShortcutRoute() throws {
        let services = try SourceHarness.text("Nodex/UI/Screens/Services/ServicesView.swift")

        #expect(services.contains("consumePendingServiceRoute"))
        #expect(services.contains("viewModel.pendingServiceRoute"))
        #expect(services.contains("$0.name == pending.serviceID"))
        #expect(services.contains("openedRoute = ServiceDetailRoute(serverID: pending.serverID, service: service)"))
        #expect(services.contains("pending.actionIdentifier"))
        #expect(services.contains("armPendingShortcutActionIfNeeded"))
        #expect(services.contains("shortcutActionConfirmation"))
        #expect(services.contains("Run Shortcut Action"))
        #expect(services.contains("navigationDestination"))
    }

    @Test
    func dockerCanOpenPendingShortcutRoute() throws {
        let docker = try SourceHarness.text("Nodex/UI/Screens/Docker/DockerView.swift")

        #expect(docker.contains("consumePendingContainerRoute"))
        #expect(docker.contains("viewModel.pendingContainerRoute"))
        #expect(docker.contains("$0.shortID == pending.containerID"))
        #expect(docker.contains("$0.name == pending.containerID"))
        #expect(docker.contains("selectedContainer = container"))
        #expect(docker.contains("pending.actionIdentifier"))
        #expect(docker.contains("armPendingShortcutActionIfNeeded"))
        #expect(docker.contains("shortcutActionConfirmation"))
        #expect(docker.contains("Run Shortcut Action"))
    }

    @Test
    func expandedLinuxMonitorToolsHaveRemoteCollectionHooks() throws {
        let stores = try SourceHarness.text("Nodex/Models/Stores/Stores.swift")
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let settings = try SourceHarness.text("Nodex/Models/Stores/SettingsState.swift")

        for required in [
            "fetchLogExplorer",
            "fetchProcessInspector",
            "fetchStorageHealth",
            "fetchSecurityUpdateReport",
            "fetchAutoDiscoveryReport",
            "runUptimeChecks",
            "fetchIntegrationMetrics",
            "fetchDockerLogExplorer"
        ] {
            #expect(stores.contains(required) || helpers.contains(required) || settings.contains(required), "Missing hook: \(required)")
        }

        #expect(helpers.contains("ShortcutCatalogPolicy"))
    }
}
