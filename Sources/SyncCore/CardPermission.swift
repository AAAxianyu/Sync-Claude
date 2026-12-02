import Foundation

/// Desktop restores the mode, explicit pick and in-app choices together. Copying
/// just permissionMode can leave a stale lower pick or invent consent on resume.
enum CardPermission {
    private static let modes: Set<String> = ["default", "plan", "dontAsk", "acceptEdits", "auto", "bypassPermissions"]
    static let keys: Set<String> = ["permissionMode", "permissionModePicked", "modeBeforePlan", "bypassChosenInApp", "autoChosenInApp"]

    static func settings(_ value: [String: Any]) throws -> [String: Any] {
        var result: [String: Any] = ["permissionMode": "default"]
        for key in ["permissionMode", "permissionModePicked", "modeBeforePlan"] {
            guard let raw = value[key], !(raw is NSNull) else { continue }
            guard let mode = raw as? String, modes.contains(mode) else {
                throw SyncError("Claude 的卡片权限模式无法识别（\(key)），已保留原设置。")
            }
            result[key] = mode
        }
        if LocalSchedule.bool(value["bypassChosenInApp"]), value["bypassChosenInApp"] as? Bool == true {
            result["bypassChosenInApp"] = true
        }
        if LocalSchedule.bool(value["autoChosenInApp"]) { result["autoChosenInApp"] = value["autoChosenInApp"] }
        if value["autoChosenInApp"] as? String == "adopted" { result["autoChosenInApp"] = "adopted" }
        return result
    }

    static func apply(_ settings: [String: Any], to value: inout [String: Any]) {
        for key in keys { value[key] = settings[key] }
    }

    // Before permissions were tracked, every new import had precisely this field
    // allowlist, an explicit default and remote auto-control disabled. Prefer a
    // surviving native choice over that generated default, even on a reverse switch.
    static func isLegacyDefault(_ value: [String: Any]) -> Bool {
        let importKeys = History.importKeys.union(SessionLineage.keys).union(["remoteControlAutoEligible", "permissionMode"])
        return value["permissionMode"] as? String == "default" && LocalSchedule.bool(value["remoteControlAutoEligible"])
            && value["remoteControlAutoEligible"] as? Bool == false && Set(value.keys).isSubset(of: importKeys)
    }
}

extension SessionStateLedger {
    mutating func resolvePermission(id: String, copies: [Record], sources: Set<String>,
                                    fallback: () throws -> [String: Any]) throws -> [String: Any] {
        var entry = entries[id]!
        var fingerprints = entry["copies"] as! [String: [String: String]]
        let previous = entry["permission"] as? [String: Any]
        var candidates = copies
        if previous == nil {
            candidates = copies.filter { !CardPermission.isLegacyDefault($0.value) }
            let active = candidates.filter { sources.contains($0.owner.key) }
            if !active.isEmpty { candidates = active }
        }
        var choices: [String: [String: Any]] = [:]
        for record in candidates {
            let settings = try CardPermission.settings(record.value)
            let hash = try sha(jsonData(settings))
            let baseline = fingerprints[record.owner.key]?["permission"]
            if previous == nil || (baseline != nil && hash != baseline) { choices[hash] = settings }
        }
        guard choices.count <= 1 else {
            throw SyncError("会话 \(id) 的权限模式在多个工作区有冲突，请在 Claude 中统一该卡片的权限后重试。")
        }
        let settings = try choices.values.first ?? previous ?? fallback()
        for record in copies {
            fingerprints[record.owner.key, default: [:]]["permission"] = try sha(jsonData(CardPermission.settings(record.value)))
        }
        entry["permission"] = settings
        entry["copies"] = fingerprints
        entries[id] = entry
        return settings
    }

    mutating func forgetPermission(id: String) {
        guard var entry = entries[id], entry.removeValue(forKey: "permission") != nil else { return }
        var copies = entry["copies"] as! [String: [String: String]]
        for owner in copies.keys { copies[owner]?.removeValue(forKey: "permission") }
        entry["copies"] = copies
        entries[id] = entry
    }
}

extension History {
    /// A removed original can survive in the hash-verified archive even when the
    /// index now points to a default imported copy. Never guess between old choices.
    func archivedCardPermission(id: String, cli: String, original: [String: Any], child: Bool) throws -> [String: Any] {
        func eligible(_ value: [String: Any]) -> Bool {
            value["sessionId"] as? String == id && value["cliSessionId"] as? String == cli
                && value["cwd"] as? String == original["cwd"] as? String && Self.isLocal(value)
                && (!child || SessionLineage.parent(of: value) != nil) && !CardPermission.isLegacyDefault(value)
        }
        if eligible(original) { return try CardPermission.settings(original) }
        let folder = vault.appendingPathComponent("records/" + id)
        var choices: [String: [String: Any]] = [:]
        try safePath(folder)
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try safePath(file)
            let bytes = try Data(contentsOf: file)
            guard file.pathExtension == "json", file.deletingPathExtension().lastPathComponent == sha(bytes),
                  let value = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  value["sessionId"] as? String == id else { throw SyncError("子任务权限的历史归档校验失败，已停止同步。") }
            if eligible(value) {
                let settings = try CardPermission.settings(value)
                choices[try sha(jsonData(settings))] = settings
            }
        }
        guard choices.count <= 1 else { throw SyncError("会话 \(id) 的历史权限存在多个选择，请先在 Claude 中明确选择卡片权限。") }
        return choices.values.first ?? ["permissionMode": "default"]
    }
}
