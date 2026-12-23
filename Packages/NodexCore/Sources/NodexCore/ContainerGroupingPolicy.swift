import Foundation

public enum ContainerGroupKind: String, Codable, Equatable, Sendable {
    case compose
    case pod
    case standalone
}

/// What the runtime's own health check says about a container.
public enum ContainerHealthCheck: String, Codable, Equatable, Sendable {
    case starting
    case healthy
    case unhealthy
}

public enum ContainerGroupHealth: String, Codable, Equatable, Sendable {
    /// Every member runs and passes its health check.
    case healthy
    /// Every member runs, but not all of them have a health check that has passed.
    case running
    case partial
    case stopped
}

public struct ContainerGroupMember: Equatable, Sendable {
    public var id: String
    public var name: String
    public var image: String
    public var composeProject: String?
    public var composeService: String?
    public var podName: String?
    public var isRunning: Bool
    public var health: ContainerHealthCheck?
    /// Dead or restarting: unlike a stopped container, never a state somebody chose.
    public var isFailing: Bool

    public init(
        id: String,
        name: String,
        image: String,
        composeProject: String? = nil,
        composeService: String? = nil,
        podName: String? = nil,
        isRunning: Bool,
        health: ContainerHealthCheck? = nil,
        isFailing: Bool = false
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.composeProject = composeProject
        self.composeService = composeService
        self.podName = podName
        self.isRunning = isRunning
        self.health = health
        self.isFailing = isFailing
    }
}

public struct ContainerGroupSummary: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: ContainerGroupKind
    public var health: ContainerGroupHealth
    public var title: String
    public var subtitle: String
    public var memberIDs: [String]
    public var runningCount: Int
    /// Members that are dead, restarting or unhealthy. A stopped container is not a problem by itself.
    public var attentionCount: Int
    public var totalCount: Int
    public var distinctImages: Int
    /// The members a search or filter leaves on screen. Health and counts above always use every member.
    public var visibleMemberIDs: [String]

    public var visibleCount: Int { visibleMemberIDs.count }
    /// True when some members of the group are hidden by a search or filter.
    public var isFiltered: Bool { visibleMemberIDs.count != memberIDs.count }
    /// Nil when no member needs attention.
    public var attentionText: String? {
        guard attentionCount > 0 else { return nil }
        return attentionCount == 1 ? "1 needs attention" : "\(attentionCount) need attention"
    }

    public init(
        id: String,
        kind: ContainerGroupKind,
        health: ContainerGroupHealth,
        title: String,
        subtitle: String,
        memberIDs: [String],
        runningCount: Int,
        attentionCount: Int,
        totalCount: Int,
        distinctImages: Int,
        visibleMemberIDs: [String]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.health = health
        self.title = title
        self.subtitle = subtitle
        self.memberIDs = memberIDs
        self.runningCount = runningCount
        self.attentionCount = attentionCount
        self.totalCount = totalCount
        self.distinctImages = distinctImages
        self.visibleMemberIDs = visibleMemberIDs ?? memberIDs
    }
}

public enum ContainerGroupingPolicy {
    /// Groups every member and judges each group on its whole membership. `visibleIDs` (a search or filter
    /// result) only chooses which rows show; groups with no visible row are left out. nil shows everything.
    public static func summarize(
        _ members: [ContainerGroupMember], visibleIDs: Set<String>?
    ) -> [ContainerGroupSummary] {
        guard let visibleIDs else { return summarize(members) }
        return summarize(members).compactMap { group in
            var group = group
            group.visibleMemberIDs = group.memberIDs.filter { visibleIDs.contains($0) }
            return group.visibleMemberIDs.isEmpty ? nil : group
        }
    }

    public static func summarize(_ members: [ContainerGroupMember]) -> [ContainerGroupSummary] {
        var composeBuckets: [String: [ContainerGroupMember]] = [:]
        var podBuckets: [String: [ContainerGroupMember]] = [:]
        var standalone: [ContainerGroupMember] = []

        for member in members.sorted(by: memberSort) {
            if let composeProject = normalized(member.composeProject) {
                composeBuckets[composeProject, default: []].append(member)
                continue
            }
            if let podName = normalized(member.podName) {
                podBuckets[podName, default: []].append(member)
                continue
            }
            standalone.append(member)
        }

        var summaries: [ContainerGroupSummary] = composeBuckets.keys.sorted().map { project in
            summarizeBucket(
                id: "compose:\(project)",
                kind: .compose,
                title: project,
                subtitle: composeSubtitle(for: composeBuckets[project] ?? []),
                members: composeBuckets[project] ?? []
            )
        }

        summaries += podBuckets.keys.sorted().map { pod in
            summarizeBucket(
                id: "pod:\(pod)",
                kind: .pod,
                title: pod,
                subtitle: podSubtitle(for: podBuckets[pod] ?? []),
                members: podBuckets[pod] ?? []
            )
        }

        if !standalone.isEmpty {
            summaries.append(
                summarizeBucket(
                    id: "standalone",
                    kind: .standalone,
                    title: "Standalone",
                    subtitle: standalone.count == 1 ? "Standalone container" : "Standalone containers",
                    members: standalone
                )
            )
        }

        return summaries
    }

    private static func summarizeBucket(
        id: String,
        kind: ContainerGroupKind,
        title: String,
        subtitle: String,
        members: [ContainerGroupMember]
    ) -> ContainerGroupSummary {
        let sortedMembers = members.sorted(by: memberSort)
        let images = Set(sortedMembers.map(\.image).filter { !$0.isEmpty })
        let runningCount = sortedMembers.filter(\.isRunning).count
        let attentionCount = sortedMembers.filter { $0.isFailing || ($0.isRunning && $0.health == .unhealthy) }.count
        return ContainerGroupSummary(
            id: id,
            kind: kind,
            health: health(of: sortedMembers),
            title: title,
            subtitle: subtitle,
            memberIDs: sortedMembers.map(\.id),
            runningCount: runningCount,
            attentionCount: attentionCount,
            totalCount: sortedMembers.count,
            distinctImages: images.count
        )
    }

    private static func composeSubtitle(for members: [ContainerGroupMember]) -> String {
        let services = Set(members.compactMap { normalized($0.composeService) })
        if services.count == 1, let service = services.first {
            return "Compose stack • \(service)"
        }
        return "Compose stack • \(services.count) services"
    }

    private static func podSubtitle(for members: [ContainerGroupMember]) -> String {
        let images = Set(members.map(\.image).filter { !$0.isEmpty })
        if images.count <= 1 {
            return members.count == 1 ? "Pod • 1 container" : "Pod • \(members.count) containers"
        }
        return "Pod • \(members.count) containers • \(images.count) images"
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private static func health(of members: [ContainerGroupMember]) -> ContainerGroupHealth {
        let running = members.filter(\.isRunning)
        if running.isEmpty { return .stopped }
        if running.count < members.count || running.contains(where: { $0.health == .unhealthy }) { return .partial }
        return running.allSatisfy { $0.health == .healthy } ? .healthy : .running
    }

    private static func memberSort(_ lhs: ContainerGroupMember, _ rhs: ContainerGroupMember) -> Bool {
        if lhs.isRunning != rhs.isRunning {
            return lhs.isRunning && !rhs.isRunning
        }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
}
