import XCTest
@testable import SyncCore

extension CoreTests {
    private func folderModes(_ account: String) -> String { "epitaxy-folder-permission-mode-v2." + account }
    private func folderAcks(_ account: String) -> String { "epitaxy-perm-mode-acks-v2." + account }

    private func configureFolderSwitch() throws {
        _ = try owner("Claude", a)
        _ = try owner("Claude-3p", b)
        try selectOfficial(a)
        try atomicJSON(["lastKnownAccountUuid": b], engine.third.appendingPathComponent("config.json"))
    }

    private func prepareOfficialFolderSwitch() throws -> String {
        _ = try owner("Claude", a)
        _ = try owner("Claude", b)
        try selectOfficial(b)
        _ = try engine.saveAccount(name: "Target")
        let target = try XCTUnwrap(engine.accounts().first { $0["account"] as? String == b }?["id"] as? String)
        try selectOfficial(a)
        _ = try engine.saveAccount(name: "Source")
        return target
    }

    private func setFolderPreferences(_ value: Any, in profile: URL) throws {
        let file = profile.appendingPathComponent("claude_desktop_config.json")
        var config = try readJSON(file, optional: true)
        config["preferences"] = value
        try atomicJSON(config, file)
    }

    private func folderPreferences(in profile: URL) throws -> Data {
        let config = try readJSON(profile.appendingPathComponent("claude_desktop_config.json"))
        return try jsonData(config.filter { $0.key == "preferences" })
    }

    func testFolderDefaultsAcrossProfilesFillOnlyMissingModesAndLeaveConsentInPlace() throws {
        try configureFolderSwitch()
        _ = try workspace("Claude-3p", b, gateway)
        let sourceModes = ["/project/new": "default", "/project/edits": "acceptEdits",
                           "/project/existing": "acceptEdits", "/project/future-target": "default",
                           "/project/future-source": "futureMode"]
        let source: [String: Any] = [
            "epitaxyPrefs": [
                folderModes(a): sourceModes,
                folderAcks(a): ["/project/edits:acceptEdits", "/project/existing:default"],
                folderModes(b): ["/wrong-profile": "acceptEdits"]
            ] as [String: Any],
            "bypassPermissionsGateByAccount": [a: true], "theme": "source"
        ]
        let existing = ["/project/existing": "default", "/project/future-target": "futureMode",
                        "/target/only": "acceptEdits"]
        var native: [String: Any] = [
            folderModes(b): existing, folderAcks(b): ["/target/only:acceptEdits"],
            folderModes(a): ["/stale-account": "acceptEdits"], "sidebarState": ["keep": true]
        ]
        var destination: [String: Any] = [
            "epitaxyPrefs": native, "theme": "destination",
            "bypassPermissionsGateByAccount": [b: false, a: true], "bypassPermissionsOptInByAccount": [b: false],
            "bypassPermissionsGateWithoutDeviceLockByAccount": [b: false]
        ]
        try setFolderPreferences(source, in: engine.first)
        try setFolderPreferences(destination, in: engine.third)
        let sourceBefore = try folderPreferences(in: engine.first)
        let destinationBefore = try folderPreferences(in: engine.third)

        process.workers = 1
        XCTAssertThrowsError(try engine.switchProfile(id: gateway))
        XCTAssertEqual(try folderPreferences(in: engine.third), destinationBefore)
        XCTAssertEqual(try engine.mode(), "1p")
        process.workers = 0
        let result = try engine.switchProfile(id: gateway)
        XCTAssertTrue(result.message.contains("2 个项目文件夹的默认权限模式"), result.message)

        var expected = existing
        expected["/project/new"] = "default"
        expected["/project/edits"] = "acceptEdits"
        native[folderModes(b)] = expected
        destination["epitaxyPrefs"] = native
        let after = try folderPreferences(in: engine.third)
        XCTAssertEqual(after, try jsonData(["preferences": destination]))
        XCTAssertEqual(try folderPreferences(in: engine.first), sourceBefore)
        _ = try engine.sync()
        XCTAssertEqual(try folderPreferences(in: engine.third), after)

        // A reverse switch reads the active API account. Subsequent switches add nothing.
        _ = try engine.switchProfile(id: "official")
        let reversed = try readJSON(engine.first.appendingPathComponent("claude_desktop_config.json"))
        let prefs = try XCTUnwrap(reversed["preferences"] as? [String: Any])
        let folders = try XCTUnwrap(prefs["epitaxyPrefs"] as? [String: Any])
        let modes = try XCTUnwrap(folders[folderModes(a)] as? [String: String])
        XCTAssertEqual(modes["/target/only"], "acceptEdits")
        XCTAssertNil(modes["/stale-account"])
        let sourceAfterReverse = try folderPreferences(in: engine.first)
        _ = try engine.switchProfile(id: gateway)
        _ = try engine.switchProfile(id: "official")
        XCTAssertEqual(try folderPreferences(in: engine.first), sourceAfterReverse)
        XCTAssertEqual(try folderPreferences(in: engine.third), after)
    }

    func testFolderDefaultsUseOutgoingAndRestoredOfficialIdentitiesInSameFile() throws {
        let target = try prepareOfficialFolderSwitch()
        var native: [String: Any] = [
            folderModes(a): ["/source": "acceptEdits"], folderAcks(a): ["/source:acceptEdits"],
            folderModes(b): ["/destination": "default"], folderAcks(b): [],
            folderModes(org): ["/another-account": "default"]
        ]
        try setFolderPreferences(["epitaxyPrefs": native], in: engine.first)
        _ = try engine.switchProfile(id: target)
        native[folderModes(b)] = ["/destination": "default", "/source": "acceptEdits"]
        XCTAssertEqual(try engine.accountID(), b)
        XCTAssertEqual(try folderPreferences(in: engine.first), try jsonData(["preferences": ["epitaxyPrefs": native]]))
    }

    func testFolderDefaultsRollBackWithAccountIfLaterScheduledTaskMergeFails() throws {
        let target = try prepareOfficialFolderSwitch()
        let source = try owner("Claude", a)
        let native: [String: Any] = [folderModes(a): ["/new": "acceptEdits"], folderModes(b): ["/keep": "default"]]
        try setFolderPreferences(["epitaxyPrefs": native], in: engine.first)
        _ = try taskFixture(source, changes: ["futureAuthorization": "unrecognized"])
        let before = try Data(contentsOf: engine.first.appendingPathComponent("claude_desktop_config.json"))
        XCTAssertThrowsError(try engine.switchProfile(id: target)) { error in
            XCTAssertTrue(error.localizedDescription.contains("futureAuthorization"), error.localizedDescription)
        }
        XCTAssertEqual(try Data(contentsOf: engine.first.appendingPathComponent("claude_desktop_config.json")), before)
        XCTAssertEqual(try engine.accountID(), a)
        XCTAssertEqual(try engine.mode(), "1p")
        XCTAssertFalse(engine.hasPendingOperation)
        XCTAssertTrue(process.running)
    }

    func testFolderDefaultsReadTheSettingsFlushedWhenClaudeStops() throws {
        try configureFolderSwitch()
        try setFolderPreferences(["epitaxyPrefs": [folderModes(a): ["/project": "default"]]], in: engine.first)
        process.onStop = {
            try self.setFolderPreferences(["epitaxyPrefs": [self.folderModes(self.a): ["/project": "acceptEdits"]]],
                                          in: self.engine.first)
        }
        defer { process.onStop = nil }
        _ = try engine.switchProfile(id: gateway)
        let config = try readJSON(engine.third.appendingPathComponent("claude_desktop_config.json"))
        let preferences = try XCTUnwrap(config["preferences"] as? [String: Any])
        let folders = try XCTUnwrap(preferences["epitaxyPrefs"] as? [String: Any])
        XCTAssertEqual(folders[folderModes(b)] as? [String: String], ["/project": "acceptEdits"])
    }

    func testFolderDefaultsCarryOnlyOrdinaryLocalModesEvenWithGatesAndAcks() throws {
        try configureFolderSwitch()
        let sourceModes = ["/project/new": "default", "/project/edits": "acceptEdits",
                           "/project/bypass": "bypassPermissions", "/project/auto": "auto",
                           "/project/plan": "plan", "/project/dontAsk": "dontAsk", "/project/later": "futureMode",
                           "ssh://example.invalid/srv/project": "acceptEdits", "wsl://Ubuntu/home/test/project": "default",
                           "/existing/bypass": "default"]
        let source: [String: Any] = [
            folderModes(a): sourceModes,
            folderAcks(a): ["/project/auto:auto", "/project/bypass:bypassPermissions", "/project/edits:acceptEdits"]
        ]
        try setFolderPreferences(["epitaxyPrefs": source], in: engine.first)
        let acknowledgments = ["/existing/bypass:bypassPermissions", "/project/auto:auto", "/project/bypass:bypassPermissions"]
        var native: [String: Any] = [folderModes(b): ["/existing/bypass": "bypassPermissions"], folderAcks(b): acknowledgments]
        var destination: [String: Any] = [
            "epitaxyPrefs": native, "bypassPermissionsGateByAccount": [b: true],
            "bypassPermissionsOptInByAccount": [b: true], "bypassPermissionsGateWithoutDeviceLockByAccount": [b: true]
        ]
        try setFolderPreferences(destination, in: engine.third)
        let sourceBefore = try folderPreferences(in: engine.first)

        _ = try engine.switchProfile(id: gateway)
        native[folderModes(b)] = ["/existing/bypass": "bypassPermissions", "/project/new": "default", "/project/edits": "acceptEdits"]
        destination["epitaxyPrefs"] = native
        XCTAssertEqual(try folderPreferences(in: engine.third), try jsonData(["preferences": destination]))
        XCTAssertEqual(try folderPreferences(in: engine.first), sourceBefore)
    }

    func testFolderDefaultsAbsentMapPreservesRendererFallbackButExplicitEmptyMapAllowsImport() throws {
        try configureFolderSwitch()
        try setFolderPreferences(["epitaxyPrefs": [folderModes(a): ["/project": "acceptEdits"]]], in: engine.first)
        try setFolderPreferences(["theme": "destination"], in: engine.third)
        // Electron may still own the preference even when its native v2 mirror is absent.
        let renderer = engine.third.appendingPathComponent("Local Storage/leveldb/000003.log")
        let contents = Data("opaque renderer data".utf8)
        try atomicData(contents, renderer)
        let before = try folderPreferences(in: engine.third)
        _ = try engine.switchProfile(id: gateway)
        XCTAssertEqual(try folderPreferences(in: engine.third), before)
        XCTAssertEqual(try Data(contentsOf: renderer), contents)

        _ = try engine.switchProfile(id: "official")
        let explicit: [String: Any] = [folderModes(b): [String: String]()]
        try setFolderPreferences(["epitaxyPrefs": explicit], in: engine.third)
        _ = try engine.switchProfile(id: gateway)
        let expected = ["preferences": ["epitaxyPrefs": [folderModes(b): ["/project": "acceptEdits"]]]]
        XCTAssertEqual(try folderPreferences(in: engine.third), try jsonData(expected))
        XCTAssertEqual(try Data(contentsOf: renderer), contents)
    }

    func testFolderDefaultsAbsentMapPreservesTargetLegacyAndPartitionedRendererSettings() throws {
        try configureFolderSwitch()
        try setFolderPreferences(["epitaxyPrefs": [folderModes(a): ["/source": "default"]]], in: engine.first)
        let legacyKey = "epitaxy-folder-permission-mode." + b
        try setFolderPreferences(["epitaxyPrefs": [legacyKey: ["/legacy": "auto"]]], in: engine.third)
        let legacy = try folderPreferences(in: engine.third)
        _ = try engine.switchProfile(id: gateway)
        XCTAssertEqual(try folderPreferences(in: engine.third), legacy)

        _ = try engine.switchProfile(id: "official")
        try setFolderPreferences(["theme": "unmigrated"], in: engine.third)
        let withoutNativeMap = try folderPreferences(in: engine.third)
        let renderer = engine.third.appendingPathComponent("Partitions/example/Local Storage/leveldb/000003.ldb")
        let bytes = Data(("persisted.epitaxy-folder-permission-mode-v2." + b).utf8)
        try atomicData(bytes, renderer)
        _ = try engine.switchProfile(id: gateway)
        XCTAssertEqual(try folderPreferences(in: engine.third), withoutNativeMap)
        XCTAssertEqual(try Data(contentsOf: renderer), bytes)
    }

    func testFolderDefaultsProtectMalformedDestinationContainers() throws {
        try configureFolderSwitch()
        try setFolderPreferences(["epitaxyPrefs": [folderModes(a): ["/source": "acceptEdits"]]], in: engine.first)
        let malformed: [Any] = [
            ["future-preferences-shape"],
            ["epitaxyPrefs": ["future-epitaxy-shape"]],
            ["epitaxyPrefs": [folderModes(b): ["future-folder-shape"]]]
        ]
        for unsupported in malformed {
            try selectOfficial(a)
            try setFolderPreferences(unsupported, in: engine.third)
            let before = try folderPreferences(in: engine.third)
            _ = try engine.switchProfile(id: gateway)
            XCTAssertEqual(try engine.mode(), "3p")
            XCTAssertFalse(engine.hasPendingOperation)
            XCTAssertEqual(try folderPreferences(in: engine.third), before)
        }
    }
}
