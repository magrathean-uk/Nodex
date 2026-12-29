import Foundation
import Testing

@testable import NodexCore

/// Health rules as the user edits them: what may be saved, how sets are combined, and what a change leaves behind.
struct HealthRuleEditingTests {
    private func anyService(excluding: [String] = []) -> HealthRule {
        .anyServiceFailed(id: UUID(), excluding: excluding, severity: .warning, enabled: true)
    }

    // MARK: - Packs

    @Test func individualPacksKeepTheCatalogueOrderAndRuleIdentities() {
        let catalogue = HealthRulePackPolicy.packs()
        #expect(catalogue.map(\.id) == [.baseline, .webStack, .dockerHost, .gpuWorker])
        for item in catalogue {
            let pack = HealthRulePackPolicy.pack(id: item.id)
            #expect(pack.id == item.id)
            #expect(pack.title == item.title)
            #expect(pack.subtitle == item.subtitle)
            #expect(pack.rules.map(\.subject) == item.rules.map(\.subject))
            if item.id == .baseline {
                #expect(pack.rules == item.rules)
            } else {
                // Applying a new pack creates new rules. Only the baseline has fixed identities.
                #expect(Set(pack.rules.map(\.id)).isDisjoint(with: item.rules.map(\.id)))
            }
        }
    }

    @Test func aSecondPackKeepsTheFirstAndEveryRuleID() {
        let docker = HealthRulePackPolicy.adding(HealthRuleBulkApplyPolicy.ruleSet(for: .dockerHost), to: [])
        let both = HealthRulePackPolicy.adding(HealthRuleBulkApplyPolicy.ruleSet(for: .webStack), to: docker)

        #expect(Array(both.prefix(docker.count)) == docker)
        #expect(both.map(\.subject).contains("service|docker.service"))
        #expect(both.map(\.subject).contains("service|nginx.service"))
        #expect(Set(both.map(\.subject)).count == both.count)
        #expect(HealthRulePackPolicy.missing(HealthRuleBulkApplyPolicy.ruleSet(for: .webStack), in: both).isEmpty)
    }

    @Test func anEditedOrDisabledRuleIsNotAddedAgain() {
        let own: [HealthRule] = [
            .threshold(id: UUID(), metric: .disk, warning: 90, critical: 98, enabled: true),
            .portClosed(id: UUID(), port: 443, severity: .critical, enabled: false),
        ]
        let merged = HealthRulePackPolicy.adding(HealthRuleBulkApplyPolicy.ruleSet(for: .webStack), to: own)
        #expect(merged.filter { $0.subject == "threshold|disk" || $0.subject == "port|443" } == own)
    }

    @Test(arguments: ["mail", "main", "email", "html", "domain"])
    func gpuPackIsNotSuggestedForWordsThatContainAShortTerm(tag: String) {
        #expect(!HealthRulePackPolicy.suggestedPacks(groupName: nil, tags: [tag], hasDockerRuntime: false)
            .contains(.gpuWorker))
    }

    @Test(arguments: ["ai", "ML", "ai-worker", "team_ml", "gpu01", "llm"])
    func gpuPackIsSuggestedForGPUHosts(tag: String) {
        #expect(HealthRulePackPolicy.suggestedPacks(groupName: tag, tags: [], hasDockerRuntime: false)
            .contains(.gpuWorker))
    }

    // MARK: - Stored rules

    @Test func rulesOfAnEarlierVersionGetTheServiceRuleOnce() throws {
        let name = "nodex-rule-editing-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let server = UUID()
        let port = HealthRule.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)
        defaults.set(try JSONEncoder().encode([server: [port]]), forKey: HealthRuleStore.key)

        #expect(HealthRuleStore.load(for: server, defaults: defaults).map(\.subject) == ["port|443", "anyService"])

        // Removing it, or every rule, is the user's decision from here on.
        HealthRuleStore.save([port], for: [server], defaults: defaults)
        #expect(HealthRuleStore.load(for: server, defaults: defaults) == [port])
        HealthRuleStore.save([], for: [server], defaults: defaults)
        #expect(HealthRuleStore.load(for: server, defaults: defaults).isEmpty)
    }

    @Test func rulesOfServersThatAreGoneAreDroppedAndTheOthersKept() throws {
        let name = "nodex-rule-editing-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let (kept, gone) = (UUID(), UUID())
        let port = HealthRule.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)
        HealthRuleStore.save([port], for: [kept, gone], defaults: defaults)

        HealthRuleStore.keepOnly([kept], defaults: defaults)

        #expect(HealthRuleStore.load(for: kept, defaults: defaults) == [port])
        let stored = String(decoding: try #require(defaults.data(forKey: HealthRuleStore.key)), as: UTF8.self)
        #expect(!stored.contains(gone.uuidString))
    }

    // MARK: - Failed services

    @Test func baselineReportsEachFailedServiceOnce() {
        let named = HealthRule.serviceFailed(
            id: UUID(), serviceName: "nginx.service", severity: .critical, enabled: true)
        let rules = [anyService(excluding: ["noise.service"]), named]
        let facts = HealthFacts(
            failedServices: ["postgresql.service", "nginx.service", "noise.service", "bad name\u{1B}[2J"])

        let findings = HealthRuleEngine.evaluate(rules: rules, facts: facts)
        #expect(findings.map(\.title) == ["Service failed: postgresql.service", "Service failed: nginx.service"])
        #expect(findings.last?.ruleID == named.id)
        #expect(HealthRulePackPolicy.pack(id: .baseline).rules.contains { $0.subject == "anyService" })
    }

    @Test func serviceRuleIsSkippedWhenTheListWasNotRead() {
        let rule = anyService()
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [rule], facts: HealthFacts(), coverage: .none, unavailable: nil, checkedAt: Date())
        #expect(outcome.unevaluated == [.init(ruleID: rule.id, reason: .servicesNotListed)])
    }

    // MARK: - Containers

    private func containers(_ rows: String, end: Bool = true) -> (HealthFacts, BackgroundFactCoverage) {
        let parsed = BackgroundHostFactsPolicy.parse("[CONTAINERS]\r\n\(rows)\r\n\(end ? "[CONTAINERS_END]\r\n" : "")")
        return (parsed.facts, parsed.coverage)
    }

    private func container(_ name: String) -> HealthRule {
        .containerDown(id: UUID(), name: name, severity: .critical, enabled: true)
    }

    @Test func containerRuleReportsStoppedUnhealthyAndMissing() {
        let (facts, coverage) = containers("""
            {"ID":"a1","Names":"web","State":"running","Status":"Up 2 hours"}
            {"ID":"a2","Names":"api","State":"running","Status":"Up 2 hours (unhealthy)"}
            {"ID":"a3","Names":"db","State":"exited","Status":"Exited (1) 3 minutes ago"}
            {"ID":"a4","Names":"old","Status":"Up 4 days"}
            {"ID":"a5","Names":"odd","State":"?"}
            """)
        #expect(coverage.containersEnumerated)
        let rules = ["web", "api", "db", "old", "odd", "gone"].map(container)
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: rules, facts: facts, coverage: coverage, unavailable: nil, checkedAt: Date())
        #expect(outcome.findings.map(\.title) == [
            "Container problem: api", "Container problem: db", "Container problem: gone",
        ])
        #expect(outcome.unevaluated == [.init(ruleID: rules[4].id, reason: .noReading)])
    }

    @Test func containerRuleIsNotJudgedFromAListThatWasNotReadToItsEnd() throws {
        let (facts, coverage) = containers("", end: false)
        let rule = container("web")
        let outcome = ForegroundHealthEvaluator.evaluate(
            rules: [rule], facts: facts, coverage: coverage, unavailable: nil, checkedAt: Date())
        #expect(outcome.findings.isEmpty)
        #expect(outcome.unevaluated == [.init(ruleID: rule.id, reason: .containersNotListed)])
        // A list that needs sudo is not even asked for.
        #expect(try BackgroundHostFactsPolicy.command(for: [rule], containerRuntime: nil) == nil)
        #expect(try BackgroundHostFactsPolicy.command(for: [rule], containerRuntime: .podman)?.contains("podman ps -a") == true)
    }

    // MARK: - Alert me

    @Test func serviceSwitchUsesTheRuleForAllServicesWhenThereIsOne() {
        let nginx = HealthRuleSwitch.service("nginx.service")
        let rules = [anyService()]
        #expect(nginx.isOn(in: rules))

        let off = nginx.setting(false, in: rules)
        #expect(!nginx.isOn(in: off))
        #expect(HealthRuleSwitch.service("postgresql.service").isOn(in: off))
        #expect(nginx.setting(true, in: off) == rules)
    }

    @Test func switchAddsANamedRuleReenablesItAndRemovesIt() {
        for (subject, expected) in [
            (HealthRuleSwitch.service("nginx.service"), "service|nginx.service"),
            (HealthRuleSwitch.container("web"), "container|web"),
        ] {
            let on = subject.setting(true, in: [])
            #expect(on.map(\.subject) == [expected])
            #expect(subject.setting(true, in: on.map { $0.settingEnabled(false) }) == on)
            #expect(subject.setting(false, in: on).isEmpty)
        }
    }

    /// Whether the switch shows on must match what a check does when the service or container is down.
    private func notifies(_ rules: [HealthRule]) -> Bool {
        let facts = HealthFacts(failedServices: ["nginx.service"], containers: ["web": .down("exited")])
        let findings = HealthRuleEngine.evaluate(rules: rules, facts: facts)
        return !AlertDeliveryPolicy.decide(findings: findings, previouslyFiring: [:], overrides: [:]).notify.isEmpty
    }

    @Test func switchIsOnOnlyWhenTheRuleInForceNotifies() {
        func named(_ severity: HealthRuleSeverity, _ enabled: Bool = true) -> HealthRule {
            .serviceFailed(id: UUID(), serviceName: "nginx.service", severity: severity, enabled: enabled)
        }
        func any(_ severity: HealthRuleSeverity, excluding: [String] = []) -> HealthRule {
            .anyServiceFailed(id: UUID(), excluding: excluding, severity: severity, enabled: true)
        }
        func web(_ severity: HealthRuleSeverity, _ enabled: Bool = true) -> HealthRule {
            .containerDown(id: UUID(), name: "web", severity: severity, enabled: enabled)
        }
        let nginx = HealthRuleSwitch.service("nginx.service")
        let container = HealthRuleSwitch.container("web")
        let cases: [(HealthRuleSwitch, [HealthRule], Bool)] = [
            (nginx, [named(.info)], false),
            (nginx, [named(.warning)], true),
            (nginx, [named(.critical)], true),
            (nginx, [any(.info)], false),
            (nginx, [any(.warning)], true),
            // The rule of its own wins over the rule for all services, but only while it is enabled.
            (nginx, [named(.info), any(.critical)], false),
            (nginx, [named(.warning), any(.info)], true),
            (nginx, [named(.info, false), any(.critical)], true),
            (nginx, [named(.info, false), any(.critical, excluding: ["nginx.service"])], false),
            (container, [web(.info)], false),
            (container, [web(.info, false)], false),
            (container, [web(.warning)], true),
        ]
        for (subject, rules, expected) in cases {
            #expect(notifies(rules) == expected, "\(rules)")
            #expect(subject.isOn(in: rules) == expected, "\(rules)")

            let on = subject.setting(true, in: rules)
            #expect(subject.isOn(in: on) && notifies(on), "\(rules)")
            // Turning it on is no reason to change a rule that notified already.
            if expected { #expect(on == rules) }
            let off = subject.setting(false, in: on)
            #expect(!subject.isOn(in: off) && !notifies(off), "\(rules)")
        }
    }

    @Test func turningTheSwitchOnRaisesOnlyTheRuleOfThatService() {
        let nginx = HealthRuleSwitch.service("nginx.service")
        let id = UUID()
        let all = HealthRule.anyServiceFailed(id: UUID(), excluding: [], severity: .info, enabled: true)

        let raised = nginx.setting(
            true, in: [all, .serviceFailed(id: id, serviceName: "nginx.service", severity: .info, enabled: true)])
        #expect(raised == [
            all, .serviceFailed(id: id, serviceName: "nginx.service", severity: .critical, enabled: true),
        ])

        #expect(notifies(raised))

        // The other services stay informational.
        let added = nginx.setting(true, in: [all])
        #expect(added.first == all)
        #expect(added.map(\.subject) == ["anyService", "service|nginx.service"])
        #expect(notifies(added))
        #expect(!HealthRuleSwitch.service("postgresql.service").isOn(in: added))

        // Off again, the rule for all services still reports this one, without a notification.
        #expect(nginx.setting(false, in: added) == [all])
    }

    // MARK: - Editor

    @Test func draftKeepsTheIDAndEveryValue() throws {
        let rules = HealthRulePackPolicy.mergedRules(for: HealthRulePackID.allCases) + [
            .httpCheck(id: UUID(), name: "Site", url: "https://example.com/", severity: .info, enabled: false),
            .containerDown(id: UUID(), name: "web", severity: .warning, enabled: true),
        ]
        for rule in rules {
            #expect(try HealthRuleDraft(rule).rule(among: rules) == rule)
        }
    }

    @Test func draftCompletesWhatTheUserTyped() throws {
        var service = HealthRuleDraft(kind: .service)
        service.name = " postgresql "
        #expect(try service.rule(among: []).subject == "service|postgresql.service")

        var web = HealthRuleDraft(kind: .web)
        web.url = "example.com/health"
        #expect(try web.rule(among: []) == .httpCheck(
            id: web.id, name: "example.com", url: "https://example.com/health", severity: .critical, enabled: true))

        var all = HealthRuleDraft(kind: .anyService)
        all.excluded = "noise, other.service\nthird"
        guard case .anyServiceFailed(_, let excluding, _, _) = try all.rule(among: []) else {
            Issue.record("wrong kind")
            return
        }
        #expect(excluding == ["noise.service", "other.service", "third.service"])
    }

    @Test func draftRefusesValuesThatCouldNotBeChecked() {
        func error(_ kind: HealthRuleDraft.Kind, among rules: [HealthRule] = [], _ change: (inout HealthRuleDraft) -> Void)
            -> HealthRuleDraftError?
        {
            var draft = HealthRuleDraft(kind: kind)
            change(&draft)
            do {
                _ = try draft.rule(among: rules)
                return nil
            } catch {
                return error as? HealthRuleDraftError
            }
        }
        #expect(error(.cpu) { $0.warning = 96 } == .thresholds)
        #expect(error(.service) { $0.name = "a; reboot" } == .serviceName)
        #expect(error(.service) { $0.name = "backup.timer" } == .serviceName)
        #expect(error(.container) { $0.name = "" } == .containerName)
        #expect(error(.port) { $0.port = "70000" } == .port)
        #expect(error(.port) { $0.port = "99999999999999999999" } == .port)
        #expect(error(.web) { $0.url = "file:///etc/passwd" } == .url)
        #expect(error(.web) { $0.url = "https://example.com/a b" } == .url)
        #expect(error(.web) { $0.url = "https://ops:secret@example.com/" } == .urlCredentials)
        let port = HealthRule.portClosed(id: UUID(), port: 8080, severity: .warning, enabled: false)
        #expect(error(.port, among: [port]) { $0.port = "8080" } == .duplicate)
    }

    // MARK: - Changed rules

    @Test func excludingOneServiceKeepsTheAlertsOfTheOthers() {
        let rule = anyService()
        let firing = Dictionary(uniqueKeysWithValues: ["a.service", "b.service"].map { unit in
            ("\(rule.id)|\(unit)", FiringAlert(ruleID: rule.id, title: "Service failed: \(unit)", severity: .warning))
        })
        let changed = HealthRuleSwitch.service("a.service").setting(false, in: [rule])
        #expect(HealthRuleChange.outdatedFindingIDs(firing: firing, from: [rule], to: changed) == ["\(rule.id)|a.service"])
        #expect(HealthRuleChange.outdatedFindingIDs(firing: firing, from: [rule], to: []).count == 2)
        #expect(HealthRuleChange.rulesToReset(from: [rule], to: changed).isEmpty)
        #expect(HealthRuleChange.rulesToReset(from: [rule], to: []) == [rule.id])
    }
}
