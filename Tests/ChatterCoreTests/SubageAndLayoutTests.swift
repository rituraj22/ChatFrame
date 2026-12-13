import XCTest
@testable import ChatterCore

final class SubageAndLayoutTests: XCTestCase {
    func testParseIVRSubageJSON() {
        let json = """
        {
          "followedAt": "2021-03-14T18:22:10Z",
          "founderBadge": { "version": "0" },
          "meta": {
            "type": "gift",
            "tier": "1",
            "endsAt": "2027-01-05T00:00:00Z",
            "giftMeta": {
              "gifter": { "displayName": "GenerousAlice" }
            }
          },
          "cumulative": { "months": 28 },
          "streak": { "months": 14 }
        }
        """
        let rel = ChannelMetadataService.parseSubageJSON(data: Data(json.utf8), username: "bob", channel: "xqc")
        XCTAssertNotNil(rel)
        XCTAssertNotNil(rel?.followedAt)
        XCTAssertEqual(rel?.isSubscribed, true)
        XCTAssertEqual(rel?.isFounder, true)
        XCTAssertEqual(rel?.subType, "gift")
        XCTAssertEqual(rel?.subTier, "1")
        XCTAssertEqual(rel?.cumulativeMonths, 28)
        XCTAssertEqual(rel?.streakMonths, 14)
        XCTAssertEqual(rel?.giftGiverDisplayName, "GenerousAlice")
        XCTAssertNotNil(rel?.subEndsAt)
    }

    func testSplitLayoutPresetsAndRotateSwap() {
        let smart4 = SplitNode.fromPreset(.smart, channels: ["xqc", "caedrel", "shroud", "lirik"])
        XCTAssertEqual(smart4.allLeaves.count, 4)
        XCTAssertEqual(Set(smart4.allLeaves.map(\.channel)), Set(["xqc", "caedrel", "shroud", "lirik"]))

        let two = SplitNode.fromPreset(.columns, channels: ["alpha", "beta"])
        XCTAssertEqual(two.allLeaves.map(\.channel), ["alpha", "beta"])
        let firstID = two.allLeaves[0].id

        let swapped = two.swappingSibling(of: firstID)
        XCTAssertEqual(swapped.allLeaves.map(\.channel), ["beta", "alpha"])

        let rotated = two.rotatingParentBranch(of: firstID)
        if case .branch(_, let axis, _, _, _) = rotated {
            XCTAssertEqual(axis, .vertical)
        } else {
            XCTFail("Expected branch after rotation")
        }

        // Columns Only for 5 channels -> 5 equal horizontal columns
        let cols5 = SplitNode.fromPreset(.columns, channels: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(cols5.linearChain(along: .horizontal).count, 5)
        XCTAssertEqual(cols5.allLeaves.map(\.channel), ["a", "b", "c", "d", "e"])

        // Rows Only for 5 channels -> 5 equal vertical rows
        let rows5 = SplitNode.fromPreset(.rows, channels: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(rows5.linearChain(along: .vertical).count, 5)
        XCTAssertEqual(rows5.allLeaves.map(\.channel), ["a", "b", "c", "d", "e"])

        // Main + Stack for 5 channels -> 1 main left (60%) + 4 stacked right
        let mainStack5 = SplitNode.fromPreset(.mainAndStack, channels: ["main", "s1", "s2", "s3", "s4"])
        XCTAssertEqual(mainStack5.allLeaves.map(\.channel), ["main", "s1", "s2", "s3", "s4"])
        if case .branch(_, .horizontal, let ratio, .leaf(let primary), let side) = mainStack5 {
            XCTAssertEqual(ratio, 0.60, accuracy: 0.001)
            XCTAssertEqual(primary.channel, "main")
            XCTAssertEqual(side.linearChain(along: .vertical).count, 4)
        } else {
            XCTFail("Expected Main + Stack root horizontal branch")
        }
    }

    @MainActor
    func testTabManagementPinReorderDuplicateRename() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterTabTest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SettingsStore(fileURL: tmp)
        XCTAssertTrue(store.settings.tabs.isEmpty) // Clean default: no demo, no default xqc!

        let engine = ChatEngine(settingsStore: store)
        engine.openChannelInNewTab("alpha")
        engine.openChannelInNewTab("beta")
        engine.openChannelInNewTab("gamma")
        XCTAssertEqual(store.settings.tabs.map(\.displayTitle), ["alpha", "beta", "gamma"])

        // Pin "gamma" -> moves cleanly to the front
        let gammaID = store.settings.tabs[2].id
        engine.togglePinTab(id: gammaID)
        XCTAssertEqual(store.settings.tabs.map(\.displayTitle), ["gamma", "alpha", "beta"])
        XCTAssertTrue(store.settings.tabs[0].isPinned)

        // Rename & duplicate
        engine.renameTab(id: gammaID, title: "Main Hub")
        XCTAssertEqual(store.settings.tabs[0].displayTitle, "Main Hub")
        engine.duplicateTab(id: gammaID)
        XCTAssertEqual(store.settings.tabs.count, 4)
        XCTAssertNotEqual(store.settings.tabs[0].id, store.settings.tabs[1].id)

        // Reorder unpinned tabs
        let alphaID = store.settings.tabs.first(where: { $0.displayTitle == "alpha" })!.id
        let betaID = store.settings.tabs.first(where: { $0.displayTitle == "beta" })!.id
        engine.moveTab(fromID: betaID, toID: alphaID)
        let alphaIdx = store.settings.tabs.firstIndex(where: { $0.id == alphaID })!
        let betaIdx = store.settings.tabs.firstIndex(where: { $0.id == betaID })!
        XCTAssertLessThan(betaIdx, alphaIdx)

        // Close other tabs keeps pinned tabs safe
        engine.closeOtherTabs(keepingID: alphaID)
        XCTAssertTrue(store.settings.tabs.contains(where: { $0.id == gammaID }))
        XCTAssertTrue(store.settings.tabs.contains(where: { $0.id == alphaID }))
    }

    func testSplitRearrangeSwapAndDockPlacements() {
        // Start with 3 horizontal columns: alpha | beta | gamma
        let tree = SplitNode.fromPreset(.columns, channels: ["alpha", "beta", "gamma"])
        let leaves = tree.allLeaves
        XCTAssertEqual(leaves.map(\.channel), ["alpha", "beta", "gamma"])
        let alpha = leaves[0]
        let beta = leaves[1]
        let gamma = leaves[2]

        // 1. Swap alpha and gamma
        let swapped = tree.rearranging(sourceLeafID: alpha.id, targetLeafID: gamma.id, placement: .swap)
        XCTAssertEqual(swapped.allLeaves.map(\.channel), ["gamma", "beta", "alpha"])

        // 2. Dock alpha to the right of gamma
        let dockedRight = tree.rearranging(sourceLeafID: alpha.id, targetLeafID: gamma.id, placement: .right)
        XCTAssertEqual(dockedRight.allLeaves.map(\.channel), ["beta", "gamma", "alpha"])

        // 3. Dock gamma to the left of alpha
        let dockedLeft = tree.rearranging(sourceLeafID: gamma.id, targetLeafID: alpha.id, placement: .left)
        XCTAssertEqual(dockedLeft.allLeaves.map(\.channel), ["gamma", "alpha", "beta"])

        // 4. Dock alpha below beta (creates a vertical branch containing [beta, alpha])
        let dockedBottom = tree.rearranging(sourceLeafID: alpha.id, targetLeafID: beta.id, placement: .bottom)
        XCTAssertEqual(dockedBottom.allLeaves.map(\.channel), ["beta", "alpha", "gamma"])
        if case .branch(_, .horizontal, _, let first, _) = dockedBottom,
           case .branch(_, .vertical, _, let topNode, let bottomNode) = first {
            XCTAssertEqual(topNode.allLeaves.map(\.channel), ["beta"])
            XCTAssertEqual(bottomNode.allLeaves.map(\.channel), ["alpha"])
        } else {
            XCTFail("Expected vertical sub-branch [beta / alpha] on the left")
        }

        // 5. Dock gamma above beta (creates a vertical branch containing [gamma, beta])
        let dockedTop = tree.rearranging(sourceLeafID: gamma.id, targetLeafID: beta.id, placement: .top)
        XCTAssertEqual(dockedTop.allLeaves.map(\.channel), ["alpha", "gamma", "beta"])
        if case .branch(_, .horizontal, _, _, let second) = dockedTop,
           case .branch(_, .vertical, _, let topNode, let bottomNode) = second {
            XCTAssertEqual(topNode.allLeaves.map(\.channel), ["gamma"])
            XCTAssertEqual(bottomNode.allLeaves.map(\.channel), ["beta"])
        } else {
            XCTFail("Expected vertical sub-branch [gamma / beta] on the right")
        }

        // 6. Dropping onto self is a safe no-op
        let noop = tree.rearranging(sourceLeafID: beta.id, targetLeafID: beta.id, placement: .swap)
        XCTAssertEqual(noop.allLeaves.map(\.channel), ["alpha", "beta", "gamma"])
    }

    func testEqualSizedAddPaneAndRebalance() {
        // 1 pane -> add column -> 2 equal columns (50% | 50%)
        let one = SplitNode.leaf(SplitLeaf(channel: "alpha"))
        let two = one.addingPane(axis: .horizontal, newLeaf: SplitLeaf(channel: "beta"))
        if case .branch(_, .horizontal, let r2, _, _) = two {
            XCTAssertEqual(r2, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected horizontal 2-col branch")
        }

        // 2 columns -> add column -> 3 equal columns (33.3% | 33.3% | 33.3%)
        let three = two.addingPane(axis: .horizontal, newLeaf: SplitLeaf(channel: "gamma"))
        XCTAssertEqual(three.allLeaves.map(\.channel), ["alpha", "beta", "gamma"])
        if case .branch(_, .horizontal, let rOuter, _, let rightSub) = three,
           case .branch(_, .horizontal, let rInner, _, _) = rightSub {
            XCTAssertEqual(rOuter, 1.0 / 3.0, accuracy: 0.001)
            XCTAssertEqual(rInner, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected balanced 3-col horizontal tree")
        }

        // 3 columns -> add column -> 4 equal columns (25% | 25% | 25% | 25%)
        let four = three.addingPane(axis: .horizontal, newLeaf: SplitLeaf(channel: "delta"))
        XCTAssertEqual(four.allLeaves.map(\.channel), ["alpha", "beta", "gamma", "delta"])
        if case .branch(_, .horizontal, let r4, _, _) = four {
            XCTAssertEqual(r4, 0.25, accuracy: 0.001)
        } else {
            XCTFail("Expected 0.25 ratio for 4 equal columns")
        }

        // Removing 1 of 3 equal columns auto-rebalances cleanly back to 50% | 50%
        let middleID = three.allLeaves[1].id
        let backToTwo = three.removing(leafID: middleID)
        XCTAssertEqual(backToTwo?.allLeaves.map(\.channel), ["alpha", "gamma"])
        if case .branch(_, .horizontal, let rBack, _, _) = backToTwo {
            XCTAssertEqual(rBack, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected rebalanced 50/50 branch after closing 1 of 3 columns")
        }
    }

    func testLeftPaneAndRightPaneEqualizedDragRearrange() {
        // Start with Main + 2 Stacked: [alpha | (beta / gamma)]
        let alpha = SplitLeaf(channel: "alpha")
        let beta = SplitLeaf(channel: "beta")
        let gamma = SplitLeaf(channel: "gamma")
        let mainPlusStack = SplitNode.branch(
            id: UUID(),
            axis: .horizontal,
            ratio: 0.62,
            first: .leaf(alpha),
            second: .branch(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(beta), second: .leaf(gamma))
        )

        // 1. Workspace Left Pane (rootLeftPane): gamma becomes full-height leftmost column, all 3 columns equal (33.3%)
        let rootLeft = mainPlusStack.movingToRootEdge(sourceLeafID: gamma.id, placement: .rootLeftPane)
        XCTAssertEqual(rootLeft.allLeaves.map(\.channel), ["gamma", "alpha", "beta"])
        if case .branch(_, .horizontal, let rOuter, _, let tail) = rootLeft,
           case .branch(_, .horizontal, let rInner, _, _) = tail {
            XCTAssertEqual(rOuter, 1.0 / 3.0, accuracy: 0.001)
            XCTAssertEqual(rInner, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected 3 equal horizontal columns on rootLeftPane")
        }

        // 2. Workspace Right Pane (rootRightPane): gamma becomes full-height rightmost column, all 3 equal (33.3%)
        let rootRight = mainPlusStack.movingToRootEdge(sourceLeafID: gamma.id, placement: .rootRightPane)
        XCTAssertEqual(rootRight.allLeaves.map(\.channel), ["alpha", "beta", "gamma"])
        if case .branch(_, .horizontal, let rOuter, _, let tail) = rootRight,
           case .branch(_, .horizontal, let rInner, _, _) = tail {
            XCTAssertEqual(rOuter, 1.0 / 3.0, accuracy: 0.001)
            XCTAssertEqual(rInner, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected 3 equal horizontal columns on rootRightPane")
        }

        // 3. Per-pane Left Pane (leftPane) on beta: inserts gamma between alpha and beta AND equalizes to 33.3% each
        let midEqual = mainPlusStack.rearranging(sourceLeafID: gamma.id, targetLeafID: beta.id, placement: .leftPane)
        XCTAssertEqual(midEqual.allLeaves.map(\.channel), ["alpha", "gamma", "beta"])
        if case .branch(_, .horizontal, let rOuter, _, let tail) = midEqual,
           case .branch(_, .horizontal, let rInner, _, _) = tail {
            XCTAssertEqual(rOuter, 1.0 / 3.0, accuracy: 0.001)
            XCTAssertEqual(rInner, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected 3 equal horizontal columns on leftPane")
        }

        // 4. Local Dock Left (.left) on beta preserves alpha's 62% column and splits only beta's slot 50/50
        let localDock = mainPlusStack.rearranging(sourceLeafID: gamma.id, targetLeafID: beta.id, placement: .left)
        XCTAssertEqual(localDock.allLeaves.map(\.channel), ["alpha", "gamma", "beta"])
        if case .branch(_, .horizontal, let rOuter, _, let rightSlot) = localDock,
           case .branch(_, .horizontal, let rInner, _, _) = rightSlot {
            XCTAssertEqual(rOuter, 0.62, accuracy: 0.001)
            XCTAssertEqual(rInner, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected local dock to preserve sibling ratio and split target 50/50")
        }

        // 5. Quad grid [(a / b) | (c / d)] -> drag d to rootLeftPane -> [d (33%) | (a / b) (33%) | c (33%)]
        let delta = SplitLeaf(channel: "delta")
        let quad = SplitNode.branch(
            id: UUID(),
            axis: .horizontal,
            ratio: 0.5,
            first: .branch(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(alpha), second: .leaf(beta)),
            second: .branch(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(gamma), second: .leaf(delta))
        )
        let quadRootLeft = quad.movingToRootEdge(sourceLeafID: delta.id, placement: .rootLeftPane)
        XCTAssertEqual(quadRootLeft.linearChain(along: .horizontal).count, 3)
        if case .branch(_, .horizontal, let rOuter, .leaf(let firstLeaf), let tail) = quadRootLeft,
           case .branch(_, .horizontal, let rInner, _, _) = tail {
            XCTAssertEqual(firstLeaf.channel, "delta")
            XCTAssertEqual(rOuter, 1.0 / 3.0, accuracy: 0.001)
            XCTAssertEqual(rInner, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected 3 equal root columns after dragging from quad grid to rootLeftPane")
        }
    }

    @MainActor
    func testSelectAdjacentTabCyclesForwardAndBackwardWithWrapAround() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterCtrlTab-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SettingsStore(fileURL: tmp)
        let t1 = WorkspaceTab(channel: "alpha")
        let t2 = WorkspaceTab(channel: "beta")
        let t3 = WorkspaceTab(channel: "gamma")
        store.settings.tabs = [t1, t2, t3]
        store.settings.activeTabID = t1.id

        let engine = ChatEngine(settingsStore: store)
        XCTAssertEqual(engine.activeTab?.id, t1.id)

        // Ctrl+Tab forward cycling with wrap-around
        engine.selectAdjacentTab(direction: 1)
        XCTAssertEqual(engine.activeTab?.id, t2.id)
        engine.selectAdjacentTab(direction: 1)
        XCTAssertEqual(engine.activeTab?.id, t3.id)
        engine.selectAdjacentTab(direction: 1)
        XCTAssertEqual(engine.activeTab?.id, t1.id)

        // Ctrl+Shift+Tab backward cycling with wrap-around
        engine.selectAdjacentTab(direction: -1)
        XCTAssertEqual(engine.activeTab?.id, t3.id)
        engine.selectAdjacentTab(direction: -1)
        XCTAssertEqual(engine.activeTab?.id, t2.id)
    }

    @MainActor
    func testOpenChannelsSmartSupportsMoreThanFourCommaSeparatedChannels() {
        // Verify balanced grid row distribution for 1..9 panes
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 1), [1])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 2), [2])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 3), [3])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 4), [2, 2])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 5), [3, 2])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 6), [3, 3])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 7), [4, 3])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 8), [4, 4])
        XCTAssertEqual(SplitNode.autoLayoutRowCounts(for: 9), [3, 3, 3])

        XCTAssertEqual(SplitNode.autoLayoutDescription(for: 5), "3 + 2 grid")
        XCTAssertEqual(SplitNode.autoLayoutDescription(for: 6), "2×3 grid")
        XCTAssertEqual(SplitNode.autoLayoutDescription(for: 8), "2×4 grid")

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterMultiComma-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SettingsStore(fileURL: tmp)
        let engine = ChatEngine(settingsStore: store)

        // 5 space-separated channels (no commas required; handles leading # and extra whitespace)
        engine.openChannelsSmart("#alpha beta  gamma delta epsilon")
        guard let tab5 = engine.activeTab else {
            return XCTFail("Expected active tab for 5 channels")
        }
        XCTAssertEqual(tab5.root.allLeaves.map(\.channel), ["alpha", "beta", "gamma", "delta", "epsilon"])
        let rows5 = tab5.root.linearChain(along: .vertical)
        XCTAssertEqual(rows5.count, 2)
        XCTAssertEqual(rows5[0].linearChain(along: .horizontal).count, 3)
        XCTAssertEqual(rows5[1].linearChain(along: .horizontal).count, 2)

        // 8 space/comma-separated channels -> 2 equal rows of 4 equal columns, zero truncation
        engine.openChannelsSmart("c1 c2 c3 c4, c5 c6 c7 c8", customTitle: "Mega Event")
        guard let tab8 = engine.activeTab else {
            return XCTFail("Expected active tab for 8 channels")
        }
        XCTAssertEqual(tab8.displayTitle, "Mega Event")
        XCTAssertEqual(tab8.root.allLeaves.map(\.channel), ["c1", "c2", "c3", "c4", "c5", "c6", "c7", "c8"])
        let rows8 = tab8.root.linearChain(along: .vertical)
        XCTAssertEqual(rows8.count, 2)
        XCTAssertEqual(rows8[0].linearChain(along: .horizontal).count, 4)
        XCTAssertEqual(rows8[1].linearChain(along: .horizontal).count, 4)
    }

    @MainActor
    func testMoveActiveTabLeftAndRightRespectsPinnedZone() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterMoveTab-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SettingsStore(fileURL: tmp)
        let p1 = WorkspaceTab(channel: "pin1", isPinned: true)
        let p2 = WorkspaceTab(channel: "pin2", isPinned: true)
        let r1 = WorkspaceTab(channel: "reg1", isPinned: false)
        let r2 = WorkspaceTab(channel: "reg2", isPinned: false)
        let r3 = WorkspaceTab(channel: "reg3", isPinned: false)
        store.settings.tabs = [p1, p2, r1, r2, r3]
        store.settings.activeTabID = r1.id

        let engine = ChatEngine(settingsStore: store)

        // Cannot move regular tab left into pinned zone
        engine.moveActiveTab(direction: -1)
        XCTAssertEqual(store.settings.tabs.map(\.displayTitle), ["pin1", "pin2", "reg1", "reg2", "reg3"])

        // Move regular tab right twice cleanly
        engine.moveActiveTab(direction: 1)
        XCTAssertEqual(store.settings.tabs.map(\.displayTitle), ["pin1", "pin2", "reg2", "reg1", "reg3"])
        engine.moveActiveTab(direction: 1)
        XCTAssertEqual(store.settings.tabs.map(\.displayTitle), ["pin1", "pin2", "reg2", "reg3", "reg1"])

        // Move pinned tab within pinned zone, but never across into regular zone
        engine.selectTab(id: p1.id)
        engine.moveActiveTab(direction: 1)
        XCTAssertEqual(store.settings.tabs.map(\.displayTitle), ["pin2", "pin1", "reg2", "reg3", "reg1"])
        engine.moveActiveTab(direction: 1)
        XCTAssertEqual(store.settings.tabs.map(\.displayTitle), ["pin2", "pin1", "reg2", "reg3", "reg1"])
    }

    @MainActor
    func testLiveNotificationFiresOnlyOnOfflineToLiveTransition() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterLiveNotify-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SettingsStore(fileURL: tmp)
        let engine = ChatEngine(settingsStore: store)

        var notifiedChannels: [String] = []
        engine.onChannelWentLive = { channel, _ in
            notifiedChannels.append(channel)
        }

        // Toggle on for "caedrel"
        XCTAssertFalse(engine.isLiveNotificationEnabled(for: "caedrel"))
        engine.toggleLiveNotification(for: "caedrel")
        XCTAssertTrue(engine.isLiveNotificationEnabled(for: "caedrel"))

        // Initial offline poll seeds lastKnownLiveStatus = false -> no notification
        var offline = StreamInfo()
        offline.isLive = false
        engine.processStreamInfoUpdate(offline, for: "caedrel")
        XCTAssertTrue(notifiedChannels.isEmpty)

        // Transition false -> true fires exactly ONCE
        var live = StreamInfo()
        live.isLive = true
        live.displayName = "Caedrel"
        live.title = "LEC Co-Stream"
        live.category = "League of Legends"
        engine.processStreamInfoUpdate(live, for: "caedrel")
        XCTAssertEqual(notifiedChannels, ["caedrel"])

        // Subsequent poll while still live does NOT double-fire
        engine.processStreamInfoUpdate(live, for: "caedrel")
        XCTAssertEqual(notifiedChannels, ["caedrel"])

        // Unwatched channel going live does NOT fire
        var otherOffline = StreamInfo()
        otherOffline.isLive = false
        engine.processStreamInfoUpdate(otherOffline, for: "shroud")
        var otherLive = StreamInfo()
        otherLive.isLive = true
        engine.processStreamInfoUpdate(otherLive, for: "shroud")
        XCTAssertEqual(notifiedChannels, ["caedrel"])

        // Toggle off cleanly removes from persisted settings
        engine.toggleLiveNotification(for: "caedrel")
        XCTAssertFalse(engine.isLiveNotificationEnabled(for: "caedrel"))
    }

    func testUnifiedSeamMovesAndNoOpSuppression() {
        // 1. Flat 3 columns: [ A | B | C ]
        let flat = SplitNode.fromPreset(.columns, channels: ["a", "b", "c"])
        let leaves = flat.allLeaves
        let b = leaves[1], c = leaves[2]

        // Dragging C onto far-right edge or seam between B|C is a no-op
        XCTAssertTrue(flat.wouldBeNoOp(sourceLeafID: c.id, targetLeafID: nil, placement: .rootRightPane))
        XCTAssertTrue(flat.wouldBeNoOp(sourceLeafID: c.id, targetLeafID: b.id, placement: .rightPane))
        XCTAssertTrue(flat.wouldSeamMoveBeNoOp(sourceLeafID: c.id, beforeLeafID: c.id))

        // Dragging C onto far-left edge or seam between A|B is valid
        XCTAssertFalse(flat.wouldBeNoOp(sourceLeafID: c.id, targetLeafID: nil, placement: .rootLeftPane))
        XCTAssertFalse(flat.wouldSeamMoveBeNoOp(sourceLeafID: c.id, beforeLeafID: b.id))

        // Unified seam move: drag C onto A|B seam -> [ A | C | B ] with equal 1/3 widths
        let movedBetween = flat.movingToHorizontalSeam(sourceLeafID: c.id, beforeLeafID: b.id)
        XCTAssertEqual(movedBetween.allLeaves.map(\.channel), ["a", "c", "b"])
        XCTAssertEqual(movedBetween.linearChain(along: .horizontal).count, 3)
        if case .branch(_, .horizontal, let r, _, _) = movedBetween {
            XCTAssertEqual(r, 1.0 / 3.0, accuracy: 0.01)
        } else {
            XCTFail("Expected equalized 3-column horizontal branch")
        }

        // 2. Nested vertical stack: [ A | (B1 / B2) | C ]
        let aNode = SplitNode.leaf(SplitLeaf(channel: "a"))
        let b1 = SplitLeaf(channel: "b1")
        let b2 = SplitLeaf(channel: "b2")
        let bStack = SplitNode.branch(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(b1), second: .leaf(b2))
        let cLeaf = SplitLeaf(channel: "c")
        let nested = SplitNode.balancedChain([aNode, bStack, .leaf(cLeaf)], axis: .horizontal)

        // Dragging C onto seam between A and (B1/B2) inserts C as a full-height column [ A | C | (B1/B2) ]
        let movedFullHeight = nested.movingToHorizontalSeam(sourceLeafID: cLeaf.id, beforeLeafID: b1.id, horizontalDepth: 0)
        let rootCols = movedFullHeight.linearChain(along: .horizontal)
        XCTAssertEqual(rootCols.count, 3)
        XCTAssertEqual(rootCols[0].allLeaves.map(\.channel), ["a"])
        XCTAssertEqual(rootCols[1].allLeaves.map(\.channel), ["c"])
        XCTAssertEqual(rootCols[2].allLeaves.map(\.channel), ["b1", "b2"])

        // 3. Vertical stack [ A / B ]: dragging B below A is a no-op; dragging B above A is valid
        let rows = SplitNode.fromPreset(.rows, channels: ["a", "b"])
        let rowA = rows.allLeaves[0], rowB = rows.allLeaves[1]
        XCTAssertTrue(rows.wouldBeNoOp(sourceLeafID: rowB.id, targetLeafID: rowA.id, placement: .bottom))
        XCTAssertFalse(rows.wouldBeNoOp(sourceLeafID: rowB.id, targetLeafID: rowA.id, placement: .top))
    }

    @MainActor
    func testUndoToastRestoresManualUIChanges() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterUndoTest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SettingsStore(fileURL: tmp)
        let engine = ChatEngine(settingsStore: store)
        engine.openChannelsSmart(["a", "b", "c"])
        XCTAssertEqual(store.settings.tabs.count, 1)

        let tabID = store.settings.tabs[0].id
        let leaves = store.settings.tabs[0].root.allLeaves
        XCTAssertEqual(leaves.map(\.channel), ["a", "b", "c"])

        // 1. Closing a split offers Undo and restores exact split tree
        engine.closeSplit(leafID: leaves[1].id, inTab: tabID)
        XCTAssertEqual(store.settings.tabs[0].root.allLeaves.map(\.channel), ["a", "c"])
        XCTAssertEqual(engine.toastActionLabel, "Undo")
        engine.toastAction?()
        XCTAssertEqual(store.settings.tabs[0].root.allLeaves.map(\.channel), ["a", "b", "c"])

        // 2. Swapping panes offers Undo and restores prior order
        let currentLeaves = store.settings.tabs[0].root.allLeaves
        engine.rearrangeSplit(inTab: tabID, sourceLeafID: currentLeaves[0].id, targetLeafID: currentLeaves[2].id, placement: .swap)
        XCTAssertEqual(store.settings.tabs[0].root.allLeaves.map(\.channel), ["c", "b", "a"])
        XCTAssertEqual(engine.toastActionLabel, "Undo")
        engine.toastAction?()
        XCTAssertEqual(store.settings.tabs[0].root.allLeaves.map(\.channel), ["a", "b", "c"])

        // 3. Closing a tab offers Undo and restores the tab
        engine.closeTab(id: tabID)
        XCTAssertTrue(store.settings.tabs.isEmpty)
        XCTAssertEqual(engine.toastActionLabel, "Undo")
        engine.toastAction?()
        XCTAssertEqual(store.settings.tabs.count, 1)
        XCTAssertEqual(store.settings.tabs[0].root.allLeaves.map(\.channel), ["a", "b", "c"])
    }

    @MainActor
    func testMultiPaneTabRemembersFocusedLeafAcrossTabSwitches() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterFocusMemoryTest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SettingsStore(fileURL: tmp)
        let engine = ChatEngine(settingsStore: store)

        // Tab 1: 3 panes (a, b, c) — defaults to first pane (a)
        engine.openChannelsSmart(["a", "b", "c"])
        let tab1 = store.settings.tabs[0]
        let tab1Leaves = tab1.root.allLeaves
        XCTAssertEqual(engine.focusedLeafID, tab1Leaves[0].id)

        // Focus pane 3 (c) in Tab 1
        engine.focusLeaf(tab1Leaves[2].id, channel: tab1Leaves[2].channel)
        XCTAssertEqual(engine.focusedLeafID, tab1Leaves[2].id)

        // Tab 2: 2 panes (x, y) — defaults to first pane (x)
        engine.openChannelsSmart(["x", "y"])
        let tab2 = store.settings.tabs[1]
        let tab2Leaves = tab2.root.allLeaves
        XCTAssertEqual(engine.focusedLeafID, tab2Leaves[0].id)

        // Switch back to Tab 1 via Ctrl+Tab (selectAdjacentTab) -> restores pane 3 (c) and bumps composerFocusNonce
        let nonceBefore = engine.composerFocusNonce
        engine.selectAdjacentTab(direction: -1)
        XCTAssertEqual(store.settings.activeTabID, tab1.id)
        XCTAssertEqual(engine.focusedLeafID, tab1Leaves[2].id)
        XCTAssertGreaterThan(engine.composerFocusNonce, nonceBefore)

        // Focus pane 2 (y) in Tab 2, switch to Tab 1 and back to Tab 2 -> restores pane 2 (y)
        engine.selectTab(id: tab2.id)
        XCTAssertEqual(engine.focusedLeafID, tab2Leaves[0].id)
        engine.focusLeaf(tab2Leaves[1].id, channel: tab2Leaves[1].channel)
        engine.selectTab(id: tab1.id)
        XCTAssertEqual(engine.focusedLeafID, tab1Leaves[2].id)
        engine.selectTab(id: tab2.id)
        XCTAssertEqual(engine.focusedLeafID, tab2Leaves[1].id)

        // Closing the remembered pane in Tab 1 falls back cleanly to Tab 1's first remaining pane
        engine.selectTab(id: tab1.id)
        engine.closeSplit(leafID: tab1Leaves[2].id, inTab: tab1.id)
        XCTAssertEqual(engine.focusedLeafID, tab1Leaves[0].id)
    }
}
