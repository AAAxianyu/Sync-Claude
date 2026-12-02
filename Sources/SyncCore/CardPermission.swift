import Foundation

/// Desktop restores the mode, explicit pick and in-app choices together. Copying
/// just permissionMode can leave a stale lower pick or invent consent on resume.
enum CardPermission {
    private static let ranks = ["plan": 0, "default": 1, "dontAsk": 1, "acceptEdits": 2, "auto": 3, "bypassPermissions": 4]
    static let keys: Set<String> = ["permissionMode", "permissionModePicked", "modeBeforePlan", "bypassChosenInApp", "autoChosenInApp"]

    static func settings(_ value: [String: Any]) throws -> [String: Any] {
        var result: [String: Any] = ["permissionMode": "default"]
        for key in ["permissionMode", "permissionModePicked", "modeBeforePlan"] {
            guard let raw = value[key], !(raw is NSNull) else { continue }
            guard let mode = raw as? String, ranks[mode] != nil else {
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

    // Native reload consumes a lower pending pick and remembers the preceding
    // mode on entry to Plan. That rewrite alone is not another user edit.
    static func resumed(_ settings: [String: Any]) -> [String: Any] {
        var result = settings
        let mode = settings["permissionMode"] as! String
        let pick = result.removeValue(forKey: "permissionModePicked") as? String
        if let pick, ranks[pick]! < ranks[mode]! {
            result["permissionMode"] = pick
            result.removeValue(forKey: "bypassChosenInApp")
            result["modeBeforePlan"] = pick == "plan" ? mode : nil
        } else if mode != "plan" {
            result.removeValue(forKey: "modeBeforePlan")
        }
        return result
    }

    static func fingerprint(_ settings: [String: Any]) throws -> String {
        try sha(jsonData(resumed(settings)))
    }

    static func apply(_ settings: [String: Any], to value: inout [String: Any]) {
        for key in keys { value[key] = settings[key] }
    }

    // Before permissions were tracked, every new import had precisely this field
    // allowlist, an explicit default and remote auto-control disabled. Prefer a
    // surviving native choice over that generated default, even on a reverse switch.
    static func isUnconfirmedDefault(_ value: [String: Any]) -> Bool {
        value["permissionMode"] as? String == "default" && LocalSchedule.bool(value["remoteControlAutoEligible"])
            && value["remoteControlAutoEligible"] as? Bool == false && value["permissionModePicked"] == nil
            && value["bypassChosenInApp"] as? Bool != true && value["modeBeforePlan"] == nil
    }

    static func isLegacyDefault(_ value: [String: Any]) -> Bool {
        let importKeys = History.importKeys.union(SessionLineage.keys).union(["remoteControlAutoEligible", "permissionMode"])
        return isUnconfirmedDefault(value) && Set(value.keys).isSubset(of: importKeys)
    }
}

extension SessionStateLedger {
    mutating func resolvePermission(id: String, copies: [Record], sources: Set<String>,
                                    isImported: ([String: Any]) throws -> Bool, fallback: () throws -> [String: Any]) throws -> [String: Any] {
        var entry = entries[id]!
        var fingerprints = entry["permissionCopies"] as? [String: String] ?? [:]
        let previous = entry["permission"] as? [String: Any]
        var candidates = copies
        if previous == nil {
            candidates = try copies.filter { try !isImported($0.value) }
            let active = candidates.filter { sources.contains($0.owner.key) }
            if !active.isEmpty {
                // A used copy can lose the evidence distinguishing the old forced
                // default from a later Manual choice. Do not overwrite either side.
                let uncertain = active.contains { CardPermission.isUnconfirmedDefault($0.value) }
                if !uncertain { candidates = active }
            }
        }
        var choices: [String: [String: Any]] = [:]
        for record in candidates {
            let settings = try CardPermission.settings(record.value)
            let hash = try CardPermission.fingerprint(settings)
            let baseline = fingerprints[record.owner.key]
            if previous == nil || (baseline != nil && hash != baseline) {
                // Keep a pending pick for Desktop to consume on first reload.
                if choices[hash] == nil || settings["permissionModePicked"] != nil { choices[hash] = settings }
            }
        }
        guard choices.count <= 1 else {
            throw SyncError("会话 \(id) 的权限模式在多个工作区有冲突，请在 Claude 中统一该卡片的权限后重试。")
        }
        if previous == nil, !candidates.isEmpty, candidates.allSatisfy({ CardPermission.isUnconfirmedDefault($0.value) }) {
            // The only surviving records could be used pre-upgrade imports. Verify
            // the archive also agrees before accepting their implicit Manual mode.
            let archived = try fallback()
            guard try choices[CardPermission.fingerprint(archived)] != nil else {
                throw SyncError("会话 \(id) 现有副本的默认权限与历史选择不一致，请在原卡片确认权限后同步。")
            }
        }
        let settings = try choices.values.first ?? previous ?? fallback()
        for record in copies {
            fingerprints[record.owner.key] = try CardPermission.fingerprint(CardPermission.settings(record.value))
        }
        entry["permission"] = settings
        entry["permissionCopies"] = fingerprints
        entries[id] = entry
        return settings
    }

    mutating func forgetPermission(id: String) {
        guard var entry = entries[id], entry.removeValue(forKey: "permission") != nil else { return }
        entry.removeValue(forKey: "permissionCopies")
        entries[id] = entry
    }
}

extension History {
    // After its first reload Desktop may materialize empty approval arrays, false
    // flags, or a focus timestamp. Match the remaining bytes to a verified original
    // import before discounting that default. A positive pick is always evidence.
    func isImportedDefault(_ value: [String: Any]) throws -> Bool {
        if CardPermission.isLegacyDefault(value) { return true }
        guard CardPermission.isUnconfirmedDefault(value), let id = value["sessionId"] as? String else { return false }
        var projection = value
        for key in ["alwaysAllowedReasons", "sessionPermissionUpdates"] {
            if let items = projection[key] as? [Any], items.isEmpty { projection.removeValue(forKey: key) }
        }
        for key in ["bypassChosenInApp", "autoChosenInApp"] {
            if LocalSchedule.bool(projection[key]), projection[key] as? Bool == false { projection.removeValue(forKey: key) }
        }
        projection.removeValue(forKey: "lastFocusedAt")
        guard CardPermission.isLegacyDefault(projection) else { return false }
        let bytes = try jsonData(projection)
        let file = vault.appendingPathComponent("records/\(id)/\(sha(bytes)).json")
        try safePath(file)
        return try exists(file) && Data(contentsOf: file) == bytes
    }

    static func sameCardProject(_ first: [String: Any], _ second: [String: Any]) -> Bool {
        guard let a = first["cwd"] as? String, let b = second["cwd"] as? String else { return false }
        if a == b { return true }
        func project(_ value: [String: Any], cwd: String) -> URL? {
            let folder = URL(fileURLWithPath: cwd).standardizedFileURL
            guard let origin = value["originCwd"] as? String else { return folder }
            guard origin.hasPrefix("/") else { return nil }
            let root = URL(fileURLWithPath: origin).standardizedFileURL
            if folder.path == root.path { return root }
            let worktrees = root.appendingPathComponent(".claude/worktrees")
            return folder.deletingLastPathComponent().path == worktrees.path ? root : nil
        }
        guard let firstRoot = project(first, cwd: a), let secondRoot = project(second, cwd: b) else { return false }
        return firstRoot.path == secondRoot.path
    }

    /// A removed original can survive in the hash-verified archive even when the
    /// index now points to a default imported copy. Never guess between old choices.
    func archivedCardPermission(id: String, cli: String, original: [String: Any], child: Bool) throws -> [String: Any] {
        func eligible(_ value: [String: Any]) throws -> Bool {
            try value["sessionId"] as? String == id && value["cliSessionId"] as? String == cli
                && Self.sameCardProject(value, original) && Self.isLocal(value)
                && (!child || SessionLineage.parent(of: value) != nil) && !isImportedDefault(value)
        }
        let folder = vault.appendingPathComponent("records/" + id)
        var choices: [String: [String: Any]] = [:]
        try safePath(folder)
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try safePath(file)
            let bytes = try Data(contentsOf: file)
            guard file.pathExtension == "json", file.deletingPathExtension().lastPathComponent == sha(bytes),
                  let value = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  value["sessionId"] as? String == id else { throw SyncError("子任务权限的历史归档校验失败，已停止同步。") }
            if try eligible(value) {
                let settings = try CardPermission.settings(value)
                let hash = try CardPermission.fingerprint(settings)
                if choices[hash] == nil || settings["permissionModePicked"] != nil { choices[hash] = settings }
            }
        }
        guard choices.count <= 1 else { throw SyncError("会话 \(id) 的历史权限存在多个选择，请先在 Claude 中明确选择卡片权限。") }
        return choices.values.first ?? ["permissionMode": "default"]
    }
}
