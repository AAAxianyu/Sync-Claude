import XCTest
@testable import SyncCore

// The session permission mode follows the session; approvals never do.
extension CoreTests {
    private func permissionAccounts() throws -> (source: URL, target: URL, sourceID: String, targetID: String) {
        let source = try owner("Claude", a), target = try owner("Claude", b)
        try selectOfficial(a)
        _ = try engine.saveAccount(name: "Permission A")
        let sourceID = try XCTUnwrap(engine.accounts().first { $0["account"] as? String == a }?["id"] as? String)
        try selectOfficial(b)
        _ = try engine.saveAccount(name: "Permission B")
        let targetID = try XCTUnwrap(engine.accounts().first { $0["account"] as? String == b }?["id"] as? String)
        _ = try engine.switchProfile(id: sourceID)
        return (source, target, sourceID, targetID)
    }

    private var desktopConfig: URL { engine.first.appendingPathComponent("claude_desktop_config.json") }

    private func editPreferences(_ change: (inout [String: Any]) -> Void) throws {
        var config = try readJSON(desktopConfig, optional: true)
        var preferences = config["preferences"] as? [String: Any] ?? [:]
        change(&preferences)
        config["preferences"] = preferences
        try atomicJSON(config, desktopConfig)
    }

    private func allowBypass(_ account: String) throws {
        try editPreferences { preferences in
            var gates = preferences["bypassPermissionsGateByAccount"] as? [String: Any] ?? [:]
            gates[account] = true
            preferences["bypassPermissionsGateByAccount"] = gates
        }
    }

    private func setFolders(_ account: String, modes: [String: String], acks: [String]) throws {
        try editPreferences { preferences in
            var epitaxy = preferences["epitaxyPrefs"] as? [String: Any] ?? [:]
            epitaxy[Engine.folderModesKey(account)] = modes
            epitaxy[Engine.folderAcksKey(account)] = acks
            preferences["epitaxyPrefs"] = epitaxy
        }
    }

    private func folders(_ account: String) throws -> (modes: [String: String], acks: [String]) {
        let epitaxy = try (readJSON(desktopConfig)["preferences"] as? [String: Any])?["epitaxyPrefs"] as? [String: Any] ?? [:]
        return (epitaxy[Engine.folderModesKey(account)] as? [String: String] ?? [:], epitaxy[Engine.folderAcksKey(account)] as? [String] ?? [])
    }

    private func change(_ file: URL, _ fields: [String: Any]) throws {
        var value = try readJSON(file)
        value.merge(fields) { _, new in new }
        try atomicJSON(value, file)
    }

    func testBypassFollowsNewCopyOnlyWhereTargetAllowsIt() throws {
        let pair = try permissionAccounts()
        try allowBypass(b)
        let source = try fixture(pair.source)
        try change(source, ["bypassChosenInApp": true, "sessionPermissionUpdates": [["rule": "account-only"]]])
        let result = try engine.switchProfile(id: pair.targetID)
        XCTAssertTrue(result.message.contains("切换配置完成"))
        let copy = try readJSON(pair.target.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(copy["permissionMode"] as? String, "bypassPermissions")
        XCTAssertEqual(copy["bypassChosenInApp"] as? Bool, true)
        for key in ["sessionPermissionUpdates", "alwaysAllowedReasons", "remoteMcpServersConfig"] {
            XCTAssertNil(copy[key], "\(key) is an account-local approval and must not travel")
        }
    }

    func testBypassStaysAskWithoutTargetGateButOtherModesTravel() throws {
        let pair = try permissionAccounts()
        let bypass = try fixture(pair.source)
        let plan = try fixture(pair.source, id: gateway)
        try change(plan, ["permissionMode": "acceptEdits"])
        _ = try engine.switchProfile(id: pair.targetID)
        let bypassCopy = try readJSON(pair.target.appendingPathComponent(bypass.lastPathComponent))
        XCTAssertEqual(bypassCopy["permissionMode"] as? String, "default")
        XCTAssertNil(bypassCopy["bypassChosenInApp"])
        XCTAssertEqual(try readJSON(pair.target.appendingPathComponent(plan.lastPathComponent))["permissionMode"] as? String, "acceptEdits")
    }

    func testCopiesForcedToAskByOlderReleasesRecoverTheExplicitMode() throws {
        let pair = try permissionAccounts()
        try allowBypass(a); try allowBypass(b)
        let source = try fixture(pair.source)
        // What an older release left behind: the existing B copy was forced onto Ask.
        let legacy = pair.target.appendingPathComponent(source.lastPathComponent)
        try atomicJSON(try readJSON(source).merging(["permissionMode": "default"]) { _, new in new }, legacy)
        let result = try engine.switchProfile(id: pair.targetID)
        XCTAssertTrue(result.message.contains("权限模式"))
        XCTAssertEqual(try readJSON(legacy)["permissionMode"] as? String, "bypassPermissions")
        // Coming back must not demote the source to the forced Ask either.
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertEqual(try readJSON(source)["permissionMode"] as? String, "bypassPermissions")
    }

    func testFirstSightOfForcedAskFromTheOtherSideAlsoRecovers() throws {
        let pair = try permissionAccounts()
        try allowBypass(a); try allowBypass(b)
        let legacy = try fixture(pair.source)
        try change(legacy, ["permissionMode": "default"])
        let explicit = pair.target.appendingPathComponent(legacy.lastPathComponent)
        try atomicJSON(try readJSON(legacy).merging(["permissionMode": "bypassPermissions"]) { _, new in new }, explicit)
        // Switching away from the Ask copy still prefers the explicit mode on first sight.
        _ = try engine.switchProfile(id: pair.targetID)
        XCTAssertEqual(try readJSON(explicit)["permissionMode"] as? String, "bypassPermissions")
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertEqual(try readJSON(legacy)["permissionMode"] as? String, "bypassPermissions")
    }

    func testPermissionChangesPropagateInBothDirections() throws {
        let pair = try permissionAccounts()
        try allowBypass(a); try allowBypass(b)
        let source = try fixture(pair.source)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        _ = try engine.switchProfile(id: pair.targetID)
        XCTAssertEqual(try readJSON(target)["permissionMode"] as? String, "bypassPermissions")
        // Lowering the mode in B is a deliberate change and reaches A.
        try change(target, ["permissionMode": "default", "bypassChosenInApp": NSNull()])
        _ = try engine.switchProfile(id: pair.sourceID)
        let lowered = try readJSON(source)
        XCTAssertEqual(lowered["permissionMode"] as? String, "default")
        XCTAssertNil(lowered["bypassChosenInApp"])
        // And raising it again in A reaches B.
        try change(source, ["permissionMode": "plan"])
        _ = try engine.switchProfile(id: pair.targetID)
        XCTAssertEqual(try readJSON(target)["permissionMode"] as? String, "plan")
        let stable = try Data(contentsOf: target)
        _ = try engine.sync()
        XCTAssertEqual(try Data(contentsOf: target), stable, "An unchanged mode is not rewritten")
    }

    func testBypassChangeLeavesCopyAloneWhereNotAllowed() throws {
        let pair = try permissionAccounts()
        let source = try fixture(pair.source)
        try change(source, ["permissionMode": "plan"])
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        try change(source, ["permissionMode": "bypassPermissions", "lastActivityAt": 200])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        XCTAssertEqual(try readJSON(target)["permissionMode"] as? String, "plan")
        // Enabling the gate later lets the tracked choice through on the next sync.
        try allowBypass(b)
        _ = try engine.sync()
        XCTAssertEqual(try readJSON(target)["permissionMode"] as? String, "bypassPermissions")
    }

    func testUnknownPermissionModeIsNeitherCopiedNorOverwritten() throws {
        let pair = try permissionAccounts()
        let source = try fixture(pair.source)
        try change(source, ["permissionMode": "futureMode"])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        XCTAssertEqual(try readJSON(target)["permissionMode"] as? String, "default")
        try change(target, ["permissionMode": "anotherFutureMode"])
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertEqual(try readJSON(source)["permissionMode"] as? String, "futureMode")
    }

    func testFolderDefaultsFillOnlyUnconfiguredFoldersOfTarget() throws {
        let pair = try permissionAccounts()
        try allowBypass(b)
        try setFolders(a, modes: ["/work/bypass": "bypassPermissions", "/work/edits": "acceptEdits", "/work/mine": "bypassPermissions"],
                       acks: ["/work/bypass:bypassPermissions", "/work/mine:bypassPermissions"])
        try setFolders(b, modes: ["/work/mine": "default"], acks: [])
        let result = try engine.switchProfile(id: pair.targetID)
        XCTAssertTrue(result.message.contains("2 个文件夹默认权限"))
        let target = try folders(b)
        XCTAssertEqual(target.modes, ["/work/bypass": "bypassPermissions", "/work/edits": "acceptEdits", "/work/mine": "default"])
        XCTAssertEqual(target.acks, ["/work/bypass:bypassPermissions"], "An ack only applies to the exact folder and mode")
        XCTAssertEqual(try folders(a).modes.count, 3, "The source account is untouched")
    }

    func testFolderBypassDefaultNeedsTargetGate() throws {
        let pair = try permissionAccounts()
        try setFolders(a, modes: ["/work/bypass": "bypassPermissions", "/work/plan": "plan"], acks: ["/work/bypass:bypassPermissions"])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = try folders(b)
        XCTAssertEqual(target.modes, ["/work/plan": "plan"])
        XCTAssertTrue(target.acks.isEmpty)
    }

    func testPermissionBaselineForgetsDeletedSessions() throws {
        let pair = try permissionAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        XCTAssertNotNil(try SessionPermissionLedger(readJSON(engine.history.permissionStateFile)).entries["local_" + sid])
        try atomicData(Data("200".utf8), pair.source.appendingPathComponent("deleted_" + sid))
        try fm.removeItem(at: source)
        _ = try engine.sync()
        XCTAssertNil(try SessionPermissionLedger(readJSON(engine.history.permissionStateFile)).entries["local_" + sid])
    }
}
