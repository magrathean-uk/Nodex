import Foundation

public struct SystemdServiceDetails: Equatable, Sendable {
    public var unit: String
    public var description: String
    public var loadState: String
    public var activeState: String
    public var subState: String
    public var unitFileState: String?
    public var result: String?
    public var mainPID: Int?
    public var execMainStatus: Int?
    public var execMainCode: String?
    public var fragmentPath: String?
    public var user: String?
    public var activeEnterTimestamp: String?
    public var execMainStartTimestamp: String?
    public var execMainExitTimestamp: String?

    public init(
        unit: String,
        description: String,
        loadState: String,
        activeState: String,
        subState: String,
        unitFileState: String? = nil,
        result: String? = nil,
        mainPID: Int? = nil,
        execMainStatus: Int? = nil,
        execMainCode: String? = nil,
        fragmentPath: String? = nil,
        user: String? = nil,
        activeEnterTimestamp: String? = nil,
        execMainStartTimestamp: String? = nil,
        execMainExitTimestamp: String? = nil
    ) {
        self.unit = unit
        self.description = description
        self.loadState = loadState
        self.activeState = activeState
        self.subState = subState
        self.unitFileState = unitFileState
        self.result = result
        self.mainPID = mainPID
        self.execMainStatus = execMainStatus
        self.execMainCode = execMainCode
        self.fragmentPath = fragmentPath
        self.user = user
        self.activeEnterTimestamp = activeEnterTimestamp
        self.execMainStartTimestamp = execMainStartTimestamp
        self.execMainExitTimestamp = execMainExitTimestamp
    }
}

public enum SystemdServiceDetailsPolicy {
    public static func parse(_ raw: String) -> SystemdServiceDetails? {
        var values: [String: String] = [:]

        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let equalsIndex = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equalsIndex])
            let value = String(line[line.index(after: equalsIndex)...])
            values[key] = value
        }

        let unit = normalized(values["Id"])
        let loadState = normalized(values["LoadState"])
        let activeState = normalized(values["ActiveState"])
        let subState = normalized(values["SubState"])

        guard let unit, let loadState, let activeState, let subState else { return nil }

        return SystemdServiceDetails(
            unit: unit,
            description: normalized(values["Description"]) ?? "",
            loadState: loadState,
            activeState: activeState,
            subState: subState,
            unitFileState: normalized(values["UnitFileState"]),
            result: normalized(values["Result"]),
            mainPID: normalized(values["MainPID"]).flatMap(Int.init),
            execMainStatus: normalized(values["ExecMainStatus"]).flatMap(Int.init),
            execMainCode: normalized(values["ExecMainCode"]),
            fragmentPath: normalized(values["FragmentPath"]),
            user: normalized(values["User"]),
            activeEnterTimestamp: normalized(values["ActiveEnterTimestamp"]),
            execMainStartTimestamp: normalized(values["ExecMainStartTimestamp"]),
            execMainExitTimestamp: normalized(values["ExecMainExitTimestamp"])
        )
    }

    private static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
