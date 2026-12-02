import XCTest
@testable import SyncCore

// Cross-account regressions use isolated homes and a fake Claude process.
extension CoreTests {
    private func auditAccounts() throws -> (source: URL, target: URL, sourceID: String, targetID: String) {
        let source = try owner("Claude", a), target = try owner("Claude", b)
        try selectOfficial(a)
        _ = try engine.saveAccount(name: "Audit A")
        let sourceID = try XCTUnwrap(engine.accounts().first { $0["account"] as? String == a }?["id"] as? String)
        try selectOfficial(b)
        _ = try engine.saveAccount(name: "Audit B")
        let targetID = try XCTUnwrap(engine.accounts().first { $0["account"] as? String == b }?["id"] as? String)
        _ = try engine.switchProfile(id: sourceID)
        return (source, target, sourceID, targetID)
    }

    private func auditChange(_ file: URL, _ fields: [String: Any]) throws {
        var value = try readJSON(file)
        value.merge(fields) { _, new in new }
        try atomicJSON(value, file)
    }

    func testChildBypassSwitchRepairsOldCopyAndImportsNewWorkspace() throws {
        let pair = try auditAccounts()
        let team = try workspace("Claude", b, gateway)
        let parent = try lineageFixture(pair.source, id: sid, extra: ["bypassChosenInApp": true])
        let child = try lineageFixture(pair.source, id: gateway, parent: sid, spawned: true,
                                       extra: ["bypassChosenInApp": true, "sessionPermissionUpdates": ["source-grant"]])
        let old = try lineageFixture(pair.target, id: gateway, parent: sid, spawned: true, time: 999,
                                     extra: ["permissionMode": "default", "permissionModePicked": "plan",
                                             "sessionPermissionUpdates": ["target-grant"], "title": "Target child"])
        _ = try engine.switchProfile(id: pair.targetID)
        let fresh = team.appendingPathComponent(child.lastPathComponent)
        for file in [old, fresh] {
            let copy = try readJSON(file)
            XCTAssertEqual(copy["permissionMode"] as? String, "bypassPermissions")
            XCTAssertEqual(copy["bypassChosenInApp"] as? Bool, true)
            XCTAssertNil(copy["permissionModePicked"], "A stale lower pick changes Desktop's effective mode on reload")
        }
        XCTAssertEqual(try readJSON(old)["title"] as? String, "Target child")
        XCTAssertEqual(try readJSON(old)["sessionPermissionUpdates"] as? [String], ["target-grant"])
        for field in ["sessionPermissionUpdates", "remoteMcpServersConfig", "alwaysAllowedReasons"] {
            XCTAssertNil(try readJSON(fresh)[field])
        }
        let ordinaryParent = try readJSON(team.appendingPathComponent(parent.lastPathComponent))
        XCTAssertEqual(ordinaryParent["permissionMode"] as? String, "default")
        XCTAssertNil(ordinaryParent["bypassChosenInApp"])
        let before = try [child, old, fresh].map { try Data(contentsOf: $0) }
        _ = try engine.switchProfile(id: pair.sourceID)
        _ = try engine.switchProfile(id: pair.targetID)
        XCTAssertEqual(try [child, old, fresh].map { try Data(contentsOf: $0) }, before)
    }

    func testChildPermissionDowngradeAndSubsequentExplicitPickSurviveRoundTrip() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid)
        let source = try lineageFixture(pair.source, id: gateway, parent: sid, extra: ["bypassChosenInApp": true])
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        _ = try engine.switchProfile(id: pair.targetID)
        // Desktop may persist a pending downgrade before it changes the running mode.
        try auditChange(target, ["permissionModePicked": "plan"])
        _ = try engine.switchProfile(id: pair.sourceID)
        let downgraded = try readJSON(source)
        XCTAssertTrue(downgraded["permissionMode"] as? String == "plan" ||
                      downgraded["permissionModePicked"] as? String == "plan")

        // Selecting Manual changes no transcript, message timestamp or parent link.
        var manual = downgraded
        manual["permissionMode"] = "default"
        manual.removeValue(forKey: "permissionModePicked")
        manual.removeValue(forKey: "bypassChosenInApp")
        try atomicJSON(manual, source)
        _ = try engine.switchProfile(id: pair.targetID)
        let restored = try readJSON(target)
        XCTAssertEqual(restored["permissionMode"] as? String, "default")
        XCTAssertNil(restored["permissionModePicked"])
        XCTAssertNil(restored["bypassChosenInApp"])
    }

    func testChildExplicitModeIsIndependentOfParentAndDetachedCardsKeepLocalPermissions() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid, extra: ["bypassChosenInApp": true])
        let attached = try lineageFixture(pair.source, id: a, parent: sid, extra: ["permissionMode": "plan"])
        let detached = try lineageFixture(pair.source, id: b, parent: sid, spawned: true,
                                          extra: ["lineageDetached": true, "bypassChosenInApp": true])
        _ = try engine.switchProfile(id: pair.targetID)
        let plan = try readJSON(pair.target.appendingPathComponent(attached.lastPathComponent))
        XCTAssertEqual(plan["permissionMode"] as? String, "plan")
        XCTAssertNil(plan["bypassChosenInApp"])
        let topLevel = try readJSON(pair.target.appendingPathComponent(detached.lastPathComponent))
        XCTAssertEqual(topLevel["permissionMode"] as? String, "default")
        XCTAssertNil(topLevel["bypassChosenInApp"])
    }

    func testChildNativeChoiceMarkersPreserveExplicitFalseAndNeverCoerceNumericConsent() throws {
        let pair = try auditAccounts()
        let manualAuto = try lineageFixture(pair.source, id: a, parent: sid,
                                            extra: ["permissionMode": "auto", "autoChosenInApp": false])
        let adoptedAuto = try lineageFixture(pair.source, id: b, parent: sid,
                                             extra: ["permissionMode": "auto", "autoChosenInApp": "adopted"])
        let bypass = try lineageFixture(pair.source, id: gateway, parent: sid, extra: ["bypassChosenInApp": 1])
        _ = try engine.switchProfile(id: pair.targetID)
        let manual = try readJSON(pair.target.appendingPathComponent(manualAuto.lastPathComponent))
        XCTAssertEqual(manual["permissionMode"] as? String, "auto")
        XCTAssertEqual(manual["autoChosenInApp"] as? Bool, false)
        let adopted = try readJSON(pair.target.appendingPathComponent(adoptedAuto.lastPathComponent))
        XCTAssertEqual(adopted["autoChosenInApp"] as? String, "adopted")
        let copied = try readJSON(pair.target.appendingPathComponent(bypass.lastPathComponent))
        XCTAssertEqual(copied["permissionMode"] as? String, "bypassPermissions")
        XCTAssertNil(copied["bypassChosenInApp"], "Desktop only recognizes the JSON boolean true as consent")
    }

    func testConflictingSourceWorkspaceChildModesRollbackSwitch() throws {
        let pair = try auditAccounts()
        let secondSource = try workspace("Claude", a, gateway)
        _ = try lineageFixture(pair.source, id: sid)
        let source = try lineageFixture(pair.source, id: b, parent: sid, extra: ["bypassChosenInApp": true])
        let other = try lineageFixture(secondSource, id: b, parent: sid, time: 999, extra: ["permissionMode": "plan"])
        let files = [source, other]
        let before = try files.map { try Data(contentsOf: $0) }
        XCTAssertThrowsError(try engine.switchProfile(id: pair.targetID))
        XCTAssertEqual(try engine.accountID(), a)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
        XCTAssertFalse(exists(pair.target.appendingPathComponent(source.lastPathComponent)))
        XCTAssertFalse(engine.hasPendingOperation)
    }

    func testChildBypassSideChatKeepsOriginalParentModeForNativeReload() throws {
        let pair = try auditAccounts()
        let team = try workspace("Claude", b, gateway)
        let parent = try lineageFixture(pair.source, id: sid, extra: ["bypassChosenInApp": true])
        let link: [String: Any] = ["sessionId": "local_" + sid, "sideSession": true, "userFork": true, "btw": true]
        let child = try lineageFixture(pair.source, id: b, parent: sid,
                                       extra: ["spawnedFrom": link, "bypassChosenInApp": true])
        _ = try lineageFixture(pair.target, id: sid, extra: ["permissionMode": "default"])
        _ = try lineageFixture(pair.target, id: b, parent: sid, extra: ["spawnedFrom": link, "permissionMode": "default"])
        _ = try engine.switchProfile(id: pair.targetID)
        for directory in [pair.target, team] {
            for name in [parent.lastPathComponent, child.lastPathComponent] {
                let copy = try readJSON(directory.appendingPathComponent(name))
                XCTAssertEqual(copy["permissionMode"] as? String, "bypassPermissions")
                XCTAssertEqual(copy["bypassChosenInApp"] as? Bool, true)
            }
        }
        _ = try engine.switchProfile(id: pair.sourceID)
        try auditChange(parent, ["permissionMode": "plan", "modeBeforePlan": "bypassPermissions"])
        _ = try engine.switchProfile(id: pair.targetID)
        for directory in [pair.target, team] {
            let copy = try readJSON(directory.appendingPathComponent(parent.lastPathComponent))
            XCTAssertEqual(copy["permissionMode"] as? String, "plan")
            XCTAssertEqual(copy["modeBeforePlan"] as? String, "bypassPermissions")
            XCTAssertEqual(try readJSON(directory.appendingPathComponent(child.lastPathComponent))["permissionMode"] as? String,
                           "bypassPermissions")
        }
    }

    private func legacyDefaultCopy(_ original: [String: Any], to file: URL) throws {
        // The metadata written by 0.1.10, independent of today's import whitelist.
        let oldKeys: Set<String> = ["sessionId", "cliSessionId", "cwd", "originCwd", "title", "titleSource",
                                    "createdAt", "lastActivityAt", "model", "effort", "isArchived", "completedTurns",
                                    "priorCliSessionIds", "scheduledTaskId"]
        var copy = original.filter { oldKeys.contains($0.key) }
        let id = try XCTUnwrap(original["sessionId"] as? String)
        copy.merge(try SessionLineage.portable(original, session: id)) { _, new in new }
        copy["permissionMode"] = "default"
        copy["remoteControlAutoEligible"] = false
        try atomicJSON(copy, file)
    }

    private func legacyPermissionMigration(archiveOnly: Bool) throws {
        let pair = try auditAccounts()
        let realFile = try lineageFixture(pair.target, id: gateway, parent: sid, spawned: true,
                                          extra: ["bypassChosenInApp": true])
        let original = try readJSON(realFile)
        let oldFile = pair.source.appendingPathComponent(realFile.lastPathComponent)
        _ = try engine.archive()
        try legacyDefaultCopy(original, to: oldFile)
        if archiveOnly { try legacyDefaultCopy(original, to: realFile) }
        let childID = "local_" + gateway
        let state = try SessionStateLedger.state(original, session: childID)
        let fields = try SessionStateLedger.fingerprints(state)
        let oldCopies = ["Claude/\(a)/\(org)": fields, "Claude/\(b)/\(org)": fields]
        let entry: [String: Any] = ["cli": gateway, "archived": false, "lineage": state["lineage"]!, "copies": oldCopies]
        try atomicJSON(["version": 1, "sessions": [childID: entry]], engine.history.sessionStateFile)
        // The first switch is *away* from the account damaged by the previous importer.
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        for file in [oldFile, realFile] {
            let copy = try readJSON(file)
            XCTAssertEqual(copy["permissionMode"] as? String, "bypassPermissions")
            XCTAssertEqual(copy["bypassChosenInApp"] as? Bool, true)
        }
    }

    func testChildLegacyDefaultCannotDowngradeOriginalOnFirstSwitchAfterUpgrade() throws {
        try legacyPermissionMigration(archiveOnly: false)
    }

    func testChildLegacyDefaultsRecoverFromVerifiedArchiveWithOldLedger() throws {
        try legacyPermissionMigration(archiveOnly: true)
    }

    func testChildConflictingArchivedChoicesCannotBeDecidedByIndexOrder() throws {
        let pair = try auditAccounts()
        let rich = try lineageFixture(pair.source, id: gateway, parent: sid, extra: ["bypassChosenInApp": true])
        _ = try engine.archive()
        var plan = try readJSON(rich)
        plan["permissionMode"] = "plan"
        plan.removeValue(forKey: "bypassChosenInApp")
        try atomicJSON(plan, rich)
        _ = try engine.archive()
        try fm.removeItem(at: rich)
        XCTAssertThrowsError(try engine.switchProfile(id: pair.targetID))
        XCTAssertFalse(exists(pair.target.appendingPathComponent(rich.lastPathComponent)))
        XCTAssertEqual(try engine.accountID(), a)
        XCTAssertFalse(engine.hasPendingOperation)
    }

    private func switchFromRewrittenLegacyCopy(explicitManualPick: Bool) throws {
        let pair = try auditAccounts()
        let original = try lineageFixture(pair.target, id: gateway, parent: sid, extra: ["bypassChosenInApp": true])
        let clone = pair.source.appendingPathComponent(original.lastPathComponent)
        try legacyDefaultCopy(readJSON(original), to: clone)
        _ = try engine.archive()
        // Desktop reserializes arrays absent from the initial 0.1.10 import.
        var fields: [String: Any] = ["alwaysAllowedReasons": [String](), "sessionPermissionUpdates": [String]()]
        if explicitManualPick { fields["permissionModePicked"] = "default" }
        try auditChange(clone, fields)
        _ = try engine.switchProfile(id: pair.targetID)
        let copy = try readJSON(original)
        XCTAssertEqual(copy["permissionMode"] as? String, explicitManualPick ? "default" : "bypassPermissions")
        XCTAssertEqual(copy["bypassChosenInApp"] as? Bool, explicitManualPick ? nil : true)
    }

    func testChildNativeResaveOfKnownLegacyDefaultDoesNotEraseOriginalBypass() throws {
        try switchFromRewrittenLegacyCopy(explicitManualPick: false)
    }

    func testChildExplicitManualPickTakesPrecedenceOverHistoricDefaultCopy() throws {
        try switchFromRewrittenLegacyCopy(explicitManualPick: true)
    }

    func testMatchingDestinationKeepsItsPendingNativeDowngrade() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: gateway, parent: sid, extra: ["permissionMode": "default"])
        let child = try lineageFixture(pair.target, id: gateway, parent: sid, extra: [
            "permissionMode": "bypassPermissions", "permissionModePicked": "default",
            "bypassChosenInApp": true, "chromePermissionMode": "skip_all_permission_checks"
        ])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = try readJSON(child)
        // Desktop consumes this pick and revokes its own local browser grant on reload.
        XCTAssertEqual(target["permissionModePicked"] as? String, "default")
        XCTAssertEqual(target["permissionMode"] as? String, "bypassPermissions")
    }

    func testChildNativeConsumptionOfPendingPickDoesNotConflictWithARealPermissionEdit() throws {
        let pair = try auditAccounts()
        let source = try lineageFixture(pair.source, id: gateway, parent: sid,
                                       extra: ["permissionModePicked": "plan", "bypassChosenInApp": true])
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        _ = try engine.switchProfile(id: pair.targetID)
        // A merely reopened its pending Bypass -> Plan record. B made a new choice.
        var consumed = try readJSON(source)
        consumed["permissionMode"] = "plan"
        consumed["modeBeforePlan"] = "bypassPermissions"
        consumed.removeValue(forKey: "bypassChosenInApp")
        consumed.removeValue(forKey: "permissionModePicked")
        try atomicJSON(consumed, source)
        var edit = try readJSON(target)
        edit["permissionMode"] = "acceptEdits"
        for key in ["bypassChosenInApp", "permissionModePicked", "modeBeforePlan"] { edit.removeValue(forKey: key) }
        try atomicJSON(edit, target)
        _ = try engine.switchProfile(id: pair.sourceID)
        let updated = try readJSON(source)
        XCTAssertEqual(updated["permissionMode"] as? String, "acceptEdits")
        XCTAssertNil(updated["permissionModePicked"])
        XCTAssertNil(updated["bypassChosenInApp"])
    }

    func testChildPermissionsExcludeCurrentRemoteSessionFormats() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid)
        let remoteFields: [[String: Any]] = [
            ["sshConfig": ["sshHost": "fixture.invalid", "sshPort": 22], "cwd": #"C:\repo"#],
            ["wslConfig": ["distro": "Ubuntu"]],
            ["remoteTarget": ["kind": "ssh", "sshHost": "fixture.invalid"]]
        ]
        var absent: [URL] = [], unchanged: [(URL, Data)] = []
        for fields in remoteFields {
            let remoteSource = try lineageFixture(pair.source, id: UUID().uuidString, parent: sid, extra: fields)
            absent.append(pair.target.appendingPathComponent(remoteSource.lastPathComponent))
            let id = UUID().uuidString
            _ = try lineageFixture(pair.source, id: id, parent: sid, extra: ["bypassChosenInApp": true])
            let remoteTarget = try lineageFixture(pair.target, id: id, parent: sid,
                                                  extra: fields.merging(["permissionMode": "plan"]) { _, new in new })
            unchanged.append((remoteTarget, try Data(contentsOf: remoteTarget)))
        }
        let local = try lineageFixture(pair.source, id: b, parent: sid,
                                       extra: ["sshConfig": NSNull(), "wslConfig": NSNull(), "remoteTarget": NSNull(),
                                               "bypassChosenInApp": true])
        _ = try engine.switchProfile(id: pair.targetID)
        for file in absent { XCTAssertFalse(exists(file)) }
        for (file, before) in unchanged { XCTAssertEqual(try Data(contentsOf: file), before) }
        let imported = try readJSON(pair.target.appendingPathComponent(local.lastPathComponent))
        XCTAssertEqual(imported["permissionMode"] as? String, "bypassPermissions")
        XCTAssertEqual(imported["bypassChosenInApp"] as? Bool, true)
    }

    func testAuditArchiveShouldReachExistingAccountCopy() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        try auditChange(source, ["isArchived": false])
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        // A completed user action, after both accounts already received the session.
        try auditChange(source, ["isArchived": true, "lastActivityAt": 200])
        let result = try engine.switchProfile(id: pair.targetID)
        XCTAssertTrue(result.message.contains("切换配置完成"))
        let target = try readJSON(pair.target.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(target["isArchived"] as? Bool, true, "Existing B copy should reflect A's archive action")
    }

    func testAuditUnarchiveShouldReachExistingAccountCopy() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        try auditChange(source, ["isArchived": true])
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        try auditChange(source, ["isArchived": false, "lastActivityAt": 200])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = try readJSON(pair.target.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(target["isArchived"] as? Bool, false, "Simply OR-ing archived flags would also be wrong")
    }

    func testAuditVerifiedContinuationShouldAdvanceExistingPointer() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        // Same desktop session; a newer CLI transcript explicitly lists the old one.
        try atomicData(Data("{\"type\":\"assistant\",\"message\":\"new transcript\"}\n".utf8),
                       root.appendingPathComponent(".claude/projects/-fixture/\(gateway).jsonl"))
        try auditChange(source, ["cliSessionId": gateway, "priorCliSessionIds": [sid], "lastActivityAt": 200])
        let result = try engine.switchProfile(id: pair.targetID)
        XCTAssertTrue(result.message.contains("切换配置完成"))
        XCTAssertEqual(try transcriptSnapshots(gateway).count, 1, "Backup succeeds even when resume state is stale")
        let target = try readJSON(pair.target.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(target["cliSessionId"] as? String, gateway, "B must resume the verified continuation")
        XCTAssertEqual(target["priorCliSessionIds"] as? [String], [sid], "B must retain the history chain")
    }

    func testAuditMoveToTopLevelShouldReachExistingChildCopy() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid)
        let child = try lineageFixture(pair.source, id: gateway, parent: sid, spawned: true)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        try auditChange(child, ["lineageDetached": true, "lastActivityAt": 200])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = try readJSON(pair.target.appendingPathComponent(child.lastPathComponent))
        XCTAssertNil(SessionLineage.parent(of: target), "Moving a child to the top level should survive switching")
    }

    func testAuditMetadataEditWithoutNewMessageShouldBecomeCurrentSnapshot() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        try auditChange(source, ["isArchived": false])
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        // Archiving does not require a new chat message or a lastActivityAt change.
        try auditChange(source, ["isArchived": true])
        _ = try engine.archive()
        let index = try readJSON(engine.history.vault.appendingPathComponent("index.json"))
        let entry = try XCTUnwrap(index["local_" + sid] as? [String: Any])
        let hash = try XCTUnwrap(entry["hash"] as? String)
        let snapshot = try readJSON(engine.history.vault.appendingPathComponent("records/local_\(sid)/\(hash).json"))
        XCTAssertEqual(snapshot["isArchived"] as? Bool, true, "Later directory ordering must not replace a user edit with a stale copy")
    }

    func testAuditControlNewImportCopiesArchiveAndTopLevelState() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid)
        let child = try lineageFixture(pair.source, id: gateway, parent: sid, spawned: true,
                                       extra: ["isArchived": true, "lineageDetached": true])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = try readJSON(pair.target.appendingPathComponent(child.lastPathComponent))
        XCTAssertEqual(target["isArchived"] as? Bool, true)
        XCTAssertNil(SessionLineage.parent(of: target))
    }

    func testAuditControlUnrelatedTranscriptMustNotReplaceTarget() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        let before = try Data(contentsOf: target)
        try atomicData(Data("{\"type\":\"user\",\"message\":\"unrelated\"}\n".utf8),
                       root.appendingPathComponent(".claude/projects/-fixture/\(gateway).jsonl"))
        try auditChange(source, ["cliSessionId": gateway, "lastActivityAt": 200])
        _ = try engine.switchProfile(id: pair.targetID)
        XCTAssertEqual(try Data(contentsOf: target), before, "No continuation proof: keep the independent conversation")
    }

    func testSharedStateMergesIndependentFieldsWithoutUsingChatTimestamp() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid)
        let source = try lineageFixture(pair.source, id: gateway, parent: sid, spawned: true)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        try auditChange(source, ["isArchived": true])
        try auditChange(target, ["lineageDetached": true])
        _ = try engine.switchProfile(id: pair.targetID)
        let copy = try readJSON(target)
        XCTAssertEqual(copy["isArchived"] as? Bool, true)
        XCTAssertEqual(copy["lineageDetached"] as? Bool, true)
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertEqual(try readJSON(source)["lineageDetached"] as? Bool, true)
        XCTAssertEqual(try readJSON(source)["lastActivityAt"] as? Double, 100)
    }

    func testConflictingRelationshipEditsRollbackCopiesAndBaseline() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid)
        let source = try lineageFixture(pair.source, id: gateway, parent: sid)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        try auditChange(source, ["lineageDetached": true])
        try auditChange(target, ["forkedFromSessionId": "local_" + org])
        let before = try [source, target, engine.history.sessionStateFile].map { try Data(contentsOf: $0) }
        XCTAssertThrowsError(try engine.switchProfile(id: pair.targetID))
        XCTAssertEqual(try [source, target, engine.history.sessionStateFile].map { try Data(contentsOf: $0) }, before)
        XCTAssertEqual(try engine.accountID(), a)
        XCTAssertFalse(engine.hasPendingOperation)
    }

    func testRestoredUntrackedCopyDoesNotUndoCanonicalState() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        try auditChange(source, ["isArchived": true])
        _ = try engine.switchProfile(id: pair.targetID)
        let newWorkspace = try workspace("Claude", b, gateway)
        _ = try fixture(newWorkspace, time: 999)
        _ = try engine.sync()
        XCTAssertEqual(try readJSON(newWorkspace.appendingPathComponent(source.lastPathComponent))["isArchived"] as? Bool, true)
    }

    func testContinuationDoesNotRegressWhenAncestorHasNewerActivity() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        try atomicData(Data("{\"type\":\"assistant\"}\n".utf8), root.appendingPathComponent(".claude/projects/-fixture/\(gateway).jsonl"))
        try auditChange(source, ["cliSessionId": gateway, "priorCliSessionIds": [sid], "lastActivityAt": 200])
        try auditChange(target, ["lastActivityAt": 999, "title": "Local title", "model": "local-model", "permissionMode": "plan"])
        _ = try engine.switchProfile(id: pair.targetID)
        let copy = try readJSON(target)
        XCTAssertEqual(copy["cliSessionId"] as? String, gateway)
        XCTAssertEqual(copy["priorCliSessionIds"] as? [String], [sid])
        XCTAssertEqual(copy["title"] as? String, "Local title")
        XCTAssertEqual(copy["model"] as? String, "local-model")
        XCTAssertEqual(copy["permissionMode"] as? String, "plan")
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertEqual(try readJSON(source)["cliSessionId"] as? String, gateway)
    }

    func testContinuationMissingBodyRollsBackWithoutRetargeting() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        try auditChange(source, ["cliSessionId": gateway, "priorCliSessionIds": [sid], "lastActivityAt": 200])
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        let before = try Data(contentsOf: target)
        XCTAssertThrowsError(try engine.switchProfile(id: pair.targetID))
        XCTAssertEqual(try Data(contentsOf: target), before)
    }

    func testContinuationNewImportRejectsMissingAncestorBody() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        try auditChange(source, ["priorCliSessionIds": [gateway]])
        let before = try Data(contentsOf: source)
        XCTAssertThrowsError(try engine.switchProfile(id: pair.targetID))
        XCTAssertFalse(exists(pair.target.appendingPathComponent(source.lastPathComponent)))
        XCTAssertEqual(try Data(contentsOf: source), before)
        XCTAssertEqual(try engine.accountID(), a)
    }

    func testContinuationNewImportRejectsConflictingProjectPaths() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        let ancestorWorkspace = try owner("Claude-3p", a)
        let ancestor = try fixture(ancestorWorkspace)
        try auditChange(ancestor, ["cwd": root.appendingPathComponent("other-project").path])
        try atomicData(Data("{\"type\":\"assistant\"}\n".utf8),
                       root.appendingPathComponent(".claude/projects/-fixture/\(gateway).jsonl"))
        try auditChange(source, ["cliSessionId": gateway, "priorCliSessionIds": [sid], "lastActivityAt": 200])
        XCTAssertThrowsError(try engine.switchProfile(id: pair.targetID))
        XCTAssertFalse(exists(pair.target.appendingPathComponent(source.lastPathComponent)))
        XCTAssertEqual(try engine.accountID(), a)
    }

    func testContinuationSameTipRejectsAddingMissingHistory() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        try auditChange(source, ["priorCliSessionIds": [gateway]])
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        let before = try [target, engine.history.sessionStateFile].map { try Data(contentsOf: $0) }
        XCTAssertThrowsError(try engine.switchProfile(id: pair.targetID))
        XCTAssertEqual(try [target, engine.history.sessionStateFile].map { try Data(contentsOf: $0) }, before)
        XCTAssertEqual(try engine.accountID(), a)
    }

    func testContinuationNewImportPreservesCompleteHistory() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        try atomicData(Data("{\"type\":\"assistant\"}\n".utf8),
                       root.appendingPathComponent(".claude/projects/-fixture/\(gateway).jsonl"))
        try auditChange(source, ["cliSessionId": gateway, "priorCliSessionIds": [sid]])
        _ = try engine.switchProfile(id: pair.targetID)
        let target = try readJSON(pair.target.appendingPathComponent(source.lastPathComponent))
        XCTAssertEqual(target["cliSessionId"] as? String, gateway)
        XCTAssertEqual(target["priorCliSessionIds"] as? [String], [sid])
        XCTAssertEqual(target["permissionMode"] as? String, "default")
    }

    func testTrackedTopLevelStateIgnoresConflictingUntrackedLineage() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        let oldA = try owner("Claude-3p", a), oldB = try owner("Claude-3p", b)
        _ = try lineageFixture(oldA, id: sid, parent: gateway, time: 999)
        _ = try lineageFixture(oldB, id: sid, parent: org, time: 999)
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertNil(SessionLineage.parent(of: try readJSON(source)))
        let ledger = try SessionStateLedger(readJSON(engine.history.sessionStateFile))
        XCTAssertTrue((ledger.entries["local_" + sid]?["lineage"] as? [String: Any])?.isEmpty == true)
    }

    func testInterruptedStateMergeRestoresWrittenCopiesAndBaseline() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        let files = [target, engine.history.sessionStateFile]
        let before = try files.map { try Data(contentsOf: $0) }
        try auditChange(source, ["isArchived": true])
        _ = try engine.archive()
        let owners = try engine.history.owners()
        let sourceOwner = try XCTUnwrap(owners.first { $0.directory.path == pair.source.path })
        let targetOwner = try XCTUnwrap(owners.first { $0.directory.path == pair.target.path })
        let tx = try Transaction(root: engine.state, operation: "interrupted shared-state merge")
        _ = try engine.history.merge(from: [sourceOwner], into: [targetOwner], transaction: tx)
        XCTAssertEqual(try readJSON(target)["isArchived"] as? Bool, true)
        XCTAssertNotEqual(try Data(contentsOf: engine.history.sessionStateFile), before[1])
        try Transaction.recover(root: engine.state)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, before)
        XCTAssertEqual(try readJSON(source)["isArchived"] as? Bool, true)
        XCTAssertFalse(engine.hasPendingOperation)
    }

    func testTrackedLineageNewWorkspaceRetainsPortableLabels() throws {
        let pair = try auditAccounts()
        _ = try lineageFixture(pair.source, id: sid)
        let child = try lineageFixture(pair.source, id: gateway, parent: sid, spawned: true)
        _ = try engine.switchProfile(id: pair.targetID)
        let team = try workspace("Claude", b, gateway)
        _ = try engine.sync()
        let target = try readJSON(team.appendingPathComponent(child.lastPathComponent))
        let link = try XCTUnwrap(target["spawnedFrom"] as? [String: Any])
        XCTAssertEqual(link["title"] as? String, "Parent task")
        XCTAssertEqual(link["name"] as? String, "child")
        XCTAssertNil(link["wakeParent"])
        XCTAssertNil(link["approvedPermissions"])
    }

    func testSessionPurgeRemovesSelectedStateAndRetainsOtherBaselines() throws {
        let pair = try auditAccounts()
        _ = try fixture(pair.source)
        _ = try fixture(pair.source, id: gateway)
        _ = try engine.switchProfile(id: pair.targetID)
        let before = try SessionStateLedger(readJSON(engine.history.sessionStateFile))
        _ = try deletionMarker(pair.target, id: sid)
        let preview = try engine.previewSessionPurge(ids: ["local_" + sid])
        _ = try engine.purgeDeletedSessions(preview)
        let after = try SessionStateLedger(readJSON(engine.history.sessionStateFile))
        XCTAssertNil(after.entries["local_" + sid])
        XCTAssertEqual(try jsonData(after.entries["local_" + gateway]!), try jsonData(before.entries["local_" + gateway]!))
        _ = try engine.sync()
        XCTAssertFalse(exists(pair.target.appendingPathComponent("local_\(sid).json")))
    }

    func testContinuationRejectsCyclesAndParallelDescendants() throws {
        func value(_ cli: String, prior: [String]) -> [String: Any] { ["cliSessionId": cli, "priorCliSessionIds": prior] }
        XCTAssertThrowsError(try SessionContinuation([value(a, prior: [b]), value(b, prior: [a])]))
        XCTAssertThrowsError(try SessionContinuation([value(a, prior: [a])]))
        let base = value(a, prior: [])
        let fork = try SessionContinuation([base, value(b, prior: [a]), value(gateway, prior: [a])])
        XCTAssertThrowsError(try fork.latest(from: base))
        XCTAssertThrowsError(try fork.latest(from: value(b, prior: [a])))
        let chain = try SessionContinuation([base, value(b, prior: [a]), value(gateway, prior: [b])])
        let tip = try chain.latest(from: base)
        XCTAssertEqual(tip["cliSessionId"] as? String, gateway)
        XCTAssertEqual(tip["priorCliSessionIds"] as? [String], [a, b])
    }

    func testDeletionRemovesStateBaselineAndDoesNotResurrectSession() throws {
        let pair = try auditAccounts()
        _ = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try deletionMarker(pair.target, id: sid)
        _ = try engine.sync()
        let ledger = try SessionStateLedger(readJSON(engine.history.sessionStateFile))
        XCTAssertNil(ledger.entries["local_" + sid])
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertFalse(exists(pair.source.appendingPathComponent("local_\(sid).json")))
    }

    func testCorruptStateBaselineRefusesWrites() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source)
        _ = try engine.switchProfile(id: pair.targetID)
        let target = pair.target.appendingPathComponent(source.lastPathComponent)
        let before = try Data(contentsOf: target)
        try atomicJSON(["version": 99, "sessions": [:]], engine.history.sessionStateFile)
        XCTAssertThrowsError(try engine.sync())
        XCTAssertEqual(try Data(contentsOf: target), before)
    }

    func testRestorationOfTrackedDirectoryDoesNotBecomeNewUserEdit() throws {
        let pair = try auditAccounts()
        let source = try fixture(pair.source), original = try readJSON(source)
        _ = try engine.switchProfile(id: pair.targetID)
        _ = try engine.switchProfile(id: pair.sourceID)
        try auditChange(source, ["isArchived": true])
        _ = try engine.switchProfile(id: pair.targetID)
        let tx = try Transaction(root: engine.state, operation: "isolated directory restoration")
        try tx.write(original, to: source)
        try engine.history.noteRestoredState(ownerKey: "Claude/\(a)/\(org)", transaction: tx)
        try tx.commit()
        _ = try engine.switchProfile(id: pair.sourceID)
        XCTAssertEqual(try readJSON(source)["isArchived"] as? Bool, true)
    }
}
