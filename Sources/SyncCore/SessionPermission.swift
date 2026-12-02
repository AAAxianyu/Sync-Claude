import Foundation

/// The session-level permission mode (Ask / Accept edits / Plan / Auto / Bypass) follows a
/// session between accounts. Individual approvals never do: `sessionPermissionUpdates`,
/// `approvedPermissions`, `alwaysAllowedReasons`, connector and browser grants stay with the
/// account that granted them. Bypass is only written where Claude's own per-account
/// "allow bypass permissions mode" gate is already on; otherwise the copy stays on Ask.
enum SessionPermission {
    static let modes: Set<String> = ["default", "acceptEdits", "plan", "auto", "bypassPermissions"]
    static let bypass = "bypassPermissions"

    /// A missing field is Claude's default. An unknown value is never propagated or replaced.
    static func mode(_ value: [String: Any]) -> String? {
        guard let raw = value["permissionMode"] else { return "default" }
        guard let mode = raw as? String, modes.contains(mode) else { return nil }
        return mode
    }

    /// Mirrors the companion flags Claude writes when the mode is chosen in the app.
    static func apply(_ mode: String, to value: inout [String: Any]) {
        value["permissionMode"] = mode
        switch mode {
        case bypass:
            value["bypassChosenInApp"] = true; value["autoChosenInApp"] = false
        case "auto":
            value["autoChosenInApp"] = true; value.removeValue(forKey: "bypassChosenInApp")
        default:
            value.removeValue(forKey: "bypassChosenInApp"); value.removeValue(forKey: "autoChosenInApp")
        }
    }

    static func validOwnerKey(_ key: String) -> Bool {
        let parts = key.split(separator: "/").map(String.init)
        return parts.count == 3 && ["Claude", "Claude-3p"].contains(parts[0]) && uuid(parts[1]) && uuid(parts[2])
    }
}

/// Baseline of the permission mode last seen in each account copy. It holds IDs and mode
/// names only. Kept apart from `session-state.json` so older releases still read that file.
struct SessionPermissionLedger {
    var entries: [String: [String: Any]]

    init(_ document: [String: Any]) throws {
        guard document.isEmpty || document["version"] as? Int == 1 && document["sessions"] is [String: [String: Any]] else {
            throw SyncError("会话权限同步基线无法识别，已停止同步。")
        }
        entries = document["sessions"] as? [String: [String: Any]] ?? [:]
        for (id, entry) in entries {
            guard validSession(id), let mode = entry["mode"] as? String, SessionPermission.modes.contains(mode),
                  let copies = entry["copies"] as? [String: String],
                  copies.allSatisfy({ SessionPermission.validOwnerKey($0.key) && SessionPermission.modes.contains($0.value) })
            else { throw SyncError("会话权限同步基线损坏，已停止同步。") }
        }
    }

    var document: [String: Any] { ["version": 1, "sessions": entries] }

    /// Picks the mode every account copy should use.
    /// - Tracked session: a copy whose mode differs from its baseline was changed by the user;
    ///   that change wins. Several different changes prefer the account being switched away
    ///   from, then the most recently active copy. No change keeps the tracked mode.
    /// - First sight (including upgrades from releases that forced Ask on every copy): a plain
    ///   Ask copy is indistinguishable from a forced import, so an explicit non-default mode
    ///   wins, again preferring the source account, then the most recent activity.
    mutating func resolve(id: String, copies: [Record], sources: Set<String>, fallback: [String: Any]) -> String {
        let observed = copies.compactMap { record in SessionPermission.mode(record.value).map { (record, $0) } }
        let previous = entries[id]
        let baselines = previous?["copies"] as? [String: String] ?? [:]
        let candidates: [(Record, String)]
        if previous != nil {
            // A copy without a baseline was just discovered or restored; it is not an edit.
            candidates = observed.filter { record, mode in baselines[record.owner.key].map { $0 != mode } ?? false }
        } else {
            candidates = observed.filter { $0.1 != "default" }
        }
        let mode: String
        if let pick = candidates.max(by: { lhs, rhs in
            let l = (sources.contains(lhs.0.owner.key) ? 1 : 0, lhs.0.activity), r = (sources.contains(rhs.0.owner.key) ? 1 : 0, rhs.0.activity)
            return l != r ? l < r : lhs.0.owner.key > rhs.0.owner.key
        }) {
            mode = pick.1
        } else if let tracked = previous?["mode"] as? String {
            mode = tracked
        } else {
            mode = copies.isEmpty ? SessionPermission.mode(fallback) ?? "default" : "default"
        }
        var seen = baselines
        for (record, value) in observed { seen[record.owner.key] = value }
        entries[id] = ["mode": mode, "copies": seen]
        return mode
    }

    mutating func record(id: String, owner: String, value: [String: Any]) {
        guard var entry = entries[id], let mode = SessionPermission.mode(value) else { return }
        var copies = entry["copies"] as? [String: String] ?? [:]
        copies[owner] = mode
        entry["copies"] = copies; entries[id] = entry
    }
}

extension History {
    var permissionStateFile: URL { vault.appendingPathComponent("permission-state.json") }

    func desktopPreferences(_ profile: String) throws -> [String: Any] {
        try readJSON(support.appendingPathComponent(profile + "/claude_desktop_config.json"), optional: true)["preferences"] as? [String: Any] ?? [:]
    }

    /// Bypass needs the destination account's own Claude setting; other modes need nothing.
    func permits(_ mode: String, in owner: Owner) throws -> Bool {
        guard mode == SessionPermission.bypass else { return true }
        let gates = try desktopPreferences(owner.profile)["bypassPermissionsGateByAccount"] as? [String: Any] ?? [:]
        return gates[owner.account] as? Bool == true
    }

    func dropPermissionState(_ keep: (String) -> Bool, transaction: Transaction) throws {
        guard exists(permissionStateFile) else { return }
        let before = try readJSON(permissionStateFile)
        var ledger = try SessionPermissionLedger(before)
        ledger.entries = ledger.entries.filter { keep($0.key) }
        if try jsonData(before) != jsonData(ledger.document) { try transaction.write(ledger.document, to: permissionStateFile) }
    }
}

extension Engine {
    static func folderModesKey(_ account: String) -> String { "epitaxy-folder-permission-mode-v2." + account }
    static func folderAcksKey(_ account: String) -> String { "epitaxy-perm-mode-acks-v2." + account }

    /// Claude keeps "default permission mode for this folder" per account, and new sessions
    /// (including side sessions started there) begin in it. Fill folders the destination
    /// account has never configured from the account being switched away from. A folder the
    /// destination already configured keeps its own choice.
    func carryFolderPermissionModes(from sources: [Owner], into targets: [Owner], transaction tx: Transaction) throws -> Int {
        guard let source = sources.first, let target = targets.first,
              source.profile != target.profile || source.account != target.account else { return 0 }
        let sourcePrefs = try history.desktopPreferences(source.profile)["epitaxyPrefs"] as? [String: Any] ?? [:]
        guard let sourceModes = sourcePrefs[Self.folderModesKey(source.account)] as? [String: Any], !sourceModes.isEmpty else { return 0 }
        let sourceAcks = sourcePrefs[Self.folderAcksKey(source.account)] as? [String] ?? []

        let file = support.appendingPathComponent(target.profile + "/claude_desktop_config.json")
        var config = try readJSON(file, optional: true)
        var preferences = config["preferences"] as? [String: Any] ?? [:]
        var epitaxy = preferences["epitaxyPrefs"] as? [String: Any] ?? [:]
        let modesKey = Self.folderModesKey(target.account), acksKey = Self.folderAcksKey(target.account)
        if epitaxy[modesKey] != nil && !(epitaxy[modesKey] is [String: Any]) || epitaxy[acksKey] != nil && !(epitaxy[acksKey] is [String]) {
            throw SyncError("Claude 文件夹默认权限设置格式无法识别，已停止同步。")
        }
        var modes = epitaxy[modesKey] as? [String: Any] ?? [:]
        var acks = epitaxy[acksKey] as? [String] ?? []
        var added = 0
        for (folder, raw) in sourceModes.sorted(by: { $0.key < $1.key }) {
            guard folder.hasPrefix("/"), !folder.contains("\n"), modes[folder] == nil,
                  let mode = raw as? String, SessionPermission.modes.contains(mode),
                  try history.permits(mode, in: target) else { continue }
            modes[folder] = mode; added += 1
        }
        // An acknowledgement only applies to the exact folder and mode it was given for.
        for ack in sourceAcks where !acks.contains(ack) {
            guard let split = ack.lastIndex(of: ":") else { continue }
            let folder = String(ack[..<split]), mode = String(ack[ack.index(after: split)...])
            if modes[folder] as? String == mode { acks.append(ack) }
        }
        let original = epitaxy
        if !modes.isEmpty { epitaxy[modesKey] = modes }
        if !acks.isEmpty { epitaxy[acksKey] = acks }
        guard try jsonData(original) != jsonData(epitaxy) else { return 0 }
        preferences["epitaxyPrefs"] = epitaxy; config["preferences"] = preferences
        try tx.write(config, to: file)
        return added
    }
}
