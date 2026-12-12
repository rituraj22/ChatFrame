import Foundation

public enum SplitAxis: String, Codable, Hashable, Sendable {
    case horizontal // side by side (left | right)
    case vertical   // stacked (top / bottom)
}

public enum SplitDropPlacement: String, Hashable, Sendable {
    case swap
    case left          // Dock Left: split target pane locally 50/50
    case right         // Dock Right: split target pane locally 50/50
    case top           // Dock Above: split target pane locally 50/50
    case bottom        // Dock Below: split target pane locally 50/50
    case leftPane      // Left Pane: insert left of target & equalize horizontal panes
    case rightPane     // Right Pane: insert right of target & equalize horizontal panes
    case rootLeftPane  // Workspace Left Pane: full-height leftmost column, equally resized
    case rootRightPane // Workspace Right Pane: full-height rightmost column, equally resized

    public var label: String {
        switch self {
        case .swap: return "Swap"
        case .left: return "Move Left"
        case .right: return "Move Right"
        case .top: return "Stack Above"
        case .bottom: return "Stack Below"
        case .leftPane: return "Move Here"
        case .rightPane: return "Move Here"
        case .rootLeftPane: return "Move to Left"
        case .rootRightPane: return "Move to Right"
        }
    }
}

public struct SplitLeaf: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var channel: String
    public var kind: ChannelKind

    public init(id: UUID = UUID(), channel: String, kind: ChannelKind? = nil) {
        self.id = id
        let normalized = TwitchChannel.normalize(channel)
        if let kind = kind {
            self.kind = kind
            self.channel = (kind == .mentions) ? "/mentions" : normalized
        } else if normalized == "/mentions" || normalized == "mentions" {
            self.kind = .mentions
            self.channel = "/mentions"
        } else {
            self.kind = .twitch
            self.channel = normalized
        }
    }

    public var displayTitle: String {
        switch kind {
        case .mentions: return "Mentions"
        case .twitch: return channel
        }
    }
}

public indirect enum SplitNode: Identifiable, Codable, Hashable, Sendable {
    case leaf(SplitLeaf)
    case branch(id: UUID, axis: SplitAxis, ratio: Double, first: SplitNode, second: SplitNode)

    public var id: UUID {
        switch self {
        case .leaf(let leaf): return leaf.id
        case .branch(let id, _, _, _, _): return id
        }
    }

    public var allLeaves: [SplitLeaf] {
        switch self {
        case .leaf(let leaf):
            return [leaf]
        case .branch(_, _, _, let first, let second):
            return first.allLeaves + second.allLeaves
        }
    }

    public func leaf(withID targetID: UUID) -> SplitLeaf? {
        switch self {
        case .leaf(let leaf):
            return leaf.id == targetID ? leaf : nil
        case .branch(_, _, _, let first, let second):
            return first.leaf(withID: targetID) ?? second.leaf(withID: targetID)
        }
    }

    /// Splits a leaf node into a branch with the original leaf and a new leaf.
    public func splitting(leafID: UUID, axis: SplitAxis, newLeaf: SplitLeaf) -> SplitNode {
        switch self {
        case .leaf(let leaf):
            if leaf.id == leafID {
                return .branch(id: UUID(), axis: axis, ratio: 0.5, first: .leaf(leaf), second: .leaf(newLeaf))
            }
            return self
        case .branch(let id, let existingAxis, let ratio, let first, let second):
            return .branch(
                id: id,
                axis: existingAxis,
                ratio: ratio,
                first: first.splitting(leafID: leafID, axis: axis, newLeaf: newLeaf),
                second: second.splitting(leafID: leafID, axis: axis, newLeaf: newLeaf)
            )
        }
    }

    /// Removes a leaf node, collapsing its parent branch to the sibling. Returns nil if the root itself was removed.
    public func removing(leafID: UUID) -> SplitNode? {
        switch self {
        case .leaf(let leaf):
            return leaf.id == leafID ? nil : self
        case .branch(let id, let axis, let ratio, let first, let second):
            let newFirst = first.removing(leafID: leafID)
            let newSecond = second.removing(leafID: leafID)
            switch (newFirst, newSecond) {
            case (nil, nil):
                return nil
            case (let f?, nil):
                return f
            case (nil, let s?):
                return s
            case (let f?, let s?):
                let rebuilt = SplitNode.branch(id: id, axis: axis, ratio: ratio, first: f, second: s)
                // If removing a leaf shortened a same-axis chain (e.g. 3 equal cols -> 2), rebalance cleanly
                if self.linearChain(along: axis).count != rebuilt.linearChain(along: axis).count {
                    return rebuilt.equalizedAlong(axis: axis)
                }
                return rebuilt
            }
        }
    }

    /// Collects contiguous subtrees along the same `axis` (e.g. `[A | B | C]` -> `[A, B, C]`).
    public func linearChain(along axis: SplitAxis) -> [SplitNode] {
        switch self {
        case .leaf:
            return [self]
        case .branch(_, let branchAxis, _, let first, let second):
            guard branchAxis == axis else { return [self] }
            return first.linearChain(along: axis) + second.linearChain(along: axis)
        }
    }

    /// Builds a balanced chain of equal-sized subtrees along `axis` (2 -> 50/50, 3 -> 33/33/33, 4 -> 25/25/25/25).
    public static func balancedChain(_ nodes: [SplitNode], axis: SplitAxis) -> SplitNode {
        precondition(!nodes.isEmpty)
        return balancedChainSlice(nodes[...], axis: axis)
    }

    private static func balancedChainSlice(_ slice: ArraySlice<SplitNode>, axis: SplitAxis) -> SplitNode {
        if slice.count == 1 { return slice[slice.startIndex] }
        let ratio = 1.0 / Double(slice.count)
        let nextIndex = slice.index(after: slice.startIndex)
        let tail = balancedChainSlice(slice[nextIndex...], axis: axis)
        return .branch(id: UUID(), axis: axis, ratio: ratio, first: slice[slice.startIndex], second: tail)
    }

    /// Appends a new pane along `axis` at the workspace level and distributes sizes equally!
    /// Example: `[A | B]` + `addingPane(axis: .horizontal, newLeaf: C)` -> `[A (33%) | B (33%) | C (33%)]`.
    public func addingPane(axis: SplitAxis, newLeaf: SplitLeaf) -> SplitNode {
        var chain = linearChain(along: axis)
        chain.append(.leaf(newLeaf))
        return Self.balancedChain(chain, axis: axis)
    }

    /// Equalizes only the top-level chain along `axis`.
    public func equalizedAlong(axis: SplitAxis) -> SplitNode {
        let chain = linearChain(along: axis)
        guard chain.count > 1 else { return self }
        return Self.balancedChain(chain, axis: axis)
    }

    /// Recursively equalizes ALL sibling panes along every horizontal & vertical chain in the tree.
    public func equalized() -> SplitNode {
        switch self {
        case .leaf:
            return self
        case .branch(_, let axis, _, _, _):
            let chain = linearChain(along: axis).map { $0.equalized() }
            return Self.balancedChain(chain, axis: axis)
        }
    }

    /// Updates a branch's split ratio (clamped between 0.15 and 0.85).
    public func updatingRatio(branchID: UUID, ratio: Double) -> SplitNode {
        let clamped = max(0.15, min(0.85, ratio))
        switch self {
        case .leaf:
            return self
        case .branch(let id, let axis, let existingRatio, let first, let second):
            if id == branchID {
                return .branch(id: id, axis: axis, ratio: clamped, first: first, second: second)
            }
            let nextFirst = first.updatingRatio(branchID: branchID, ratio: clamped)
            if nextFirst != first {
                return .branch(id: id, axis: axis, ratio: existingRatio, first: nextFirst, second: second)
            }
            let nextSecond = second.updatingRatio(branchID: branchID, ratio: clamped)
            if nextSecond != second {
                return .branch(id: id, axis: axis, ratio: existingRatio, first: first, second: nextSecond)
            }
            return self
        }
    }

    /// Replaces the channel of a specific leaf.
    public func updatingLeaf(leafID: UUID, channel: String, kind: ChannelKind? = nil) -> SplitNode {
        switch self {
        case .leaf(let leaf):
            if leaf.id == leafID {
                return .leaf(SplitLeaf(id: leaf.id, channel: channel, kind: kind))
            }
            return self
        case .branch(let id, let axis, let ratio, let first, let second):
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.updatingLeaf(leafID: leafID, channel: channel, kind: kind),
                second: second.updatingLeaf(leafID: leafID, channel: channel, kind: kind)
            )
        }
    }

    /// Inserts `newLeaf` on a specific side (`left`, `right`, `top`, `bottom`) of `targetLeafID`.
    public func inserting(_ newLeaf: SplitLeaf, relativeTo targetLeafID: UUID, placement: SplitDropPlacement) -> SplitNode {
        switch self {
        case .leaf(let existing):
            guard existing.id == targetLeafID else { return self }
            switch placement {
            case .left, .leftPane, .rootLeftPane:
                return .branch(id: UUID(), axis: .horizontal, ratio: 0.5, first: .leaf(newLeaf), second: .leaf(existing))
            case .right, .rightPane, .rootRightPane:
                return .branch(id: UUID(), axis: .horizontal, ratio: 0.5, first: .leaf(existing), second: .leaf(newLeaf))
            case .top:
                return .branch(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(newLeaf), second: .leaf(existing))
            case .bottom:
                return .branch(id: UUID(), axis: .vertical, ratio: 0.5, first: .leaf(existing), second: .leaf(newLeaf))
            case .swap:
                return .leaf(newLeaf)
            }
        case .branch(let id, let axis, let ratio, let first, let second):
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.inserting(newLeaf, relativeTo: targetLeafID, placement: placement),
                second: second.inserting(newLeaf, relativeTo: targetLeafID, placement: placement)
            )
        }
    }

    /// Finds the maximal contiguous `.horizontal` chain directly containing `targetID` and rebalances every column in that chain to equal width.
    public func equalizingHorizontalChain(containing targetID: UUID) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case .branch(let id, let axis, let ratio, let first, let second):
            guard leaf(withID: targetID) != nil else { return self }
            if axis == .horizontal {
                let chain = linearChain(along: .horizontal)
                let isDirectInChain = chain.contains { element in
                    if case .leaf(let l) = element, l.id == targetID { return true }
                    return false
                }
                if isDirectInChain {
                    return Self.balancedChain(chain, axis: .horizontal)
                }
            }
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.equalizingHorizontalChain(containing: targetID),
                second: second.equalizingHorizontalChain(containing: targetID)
            )
        }
    }

    /// Detaches `sourceLeafID` and moves it to the far-left or far-right of the entire workspace as a full-height equally-sized column.
    public func movingToRootEdge(sourceLeafID: UUID, placement: SplitDropPlacement) -> SplitNode {
        guard allLeaves.count > 1,
              let sourceLeaf = leaf(withID: sourceLeafID),
              let withoutSource = removing(leafID: sourceLeafID) else {
            return self
        }
        var chain = withoutSource.linearChain(along: .horizontal)
        switch placement {
        case .rootLeftPane, .leftPane:
            chain.insert(.leaf(sourceLeaf), at: 0)
        case .rootRightPane, .rightPane:
            chain.append(.leaf(sourceLeaf))
        default:
            return self
        }
        return Self.balancedChain(chain, axis: .horizontal)
    }

    /// Swaps two arbitrary leaves anywhere in the split tree cleanly.
    public func swappingLeaves(_ firstID: UUID, _ secondID: UUID) -> SplitNode {
        guard firstID != secondID,
              let firstLeaf = leaf(withID: firstID),
              let secondLeaf = leaf(withID: secondID) else {
            return self
        }
        func replace(_ node: SplitNode) -> SplitNode {
            switch node {
            case .leaf(let l):
                if l.id == firstID { return .leaf(secondLeaf) }
                if l.id == secondID { return .leaf(firstLeaf) }
                return node
            case .branch(let id, let axis, let ratio, let a, let b):
                return .branch(id: id, axis: axis, ratio: ratio, first: replace(a), second: replace(b))
            }
        }
        return replace(self)
    }

    /// Rearranges `sourceLeafID` relative to `targetLeafID` via mouse drag-and-drop:
    /// - `.swap` exchanges the two panes anywhere in the tree.
    /// - `.left`/`.right`/`.top`/`.bottom` detaches `sourceLeafID` from its old position and docks it locally beside `targetLeafID`.
    /// - `.leftPane`/`.rightPane` inserts `sourceLeafID` beside `targetLeafID` AND equally resizes all sibling horizontal panes in that chain.
    /// - `.rootLeftPane`/`.rootRightPane` places `sourceLeafID` as a full-height leftmost/rightmost workspace column and equally resizes all root columns.
    public func rearranging(sourceLeafID: UUID, targetLeafID: UUID, placement: SplitDropPlacement) -> SplitNode {
        if placement == .rootLeftPane || placement == .rootRightPane {
            return movingToRootEdge(sourceLeafID: sourceLeafID, placement: placement)
        }
        guard sourceLeafID != targetLeafID,
              let sourceLeaf = leaf(withID: sourceLeafID),
              leaf(withID: targetLeafID) != nil else {
            return self
        }
        if placement == .swap {
            return swappingLeaves(sourceLeafID, targetLeafID)
        }
        guard let withoutSource = removing(leafID: sourceLeafID) else {
            return self
        }
        let inserted = withoutSource.inserting(sourceLeaf, relativeTo: targetLeafID, placement: placement)
        if placement == .leftPane || placement == .rightPane {
            return inserted.equalizingHorizontalChain(containing: sourceLeaf.id)
        }
        return inserted
    }

    /// Structural equivalence ignoring random branch UUIDs and divider ratios:
    /// two trees have the same structure iff every axis chain contains the exact same leaves in the exact same order.
    public func hasSameStructure(as other: SplitNode) -> Bool {
        switch (self, other) {
        case (.leaf(let a), .leaf(let b)):
            return a.id == b.id
        case (.branch(_, let axisA, _, _, _), .branch(_, let axisB, _, _, _)):
            guard axisA == axisB else { return false }
            let chainA = linearChain(along: axisA)
            let chainB = other.linearChain(along: axisB)
            guard chainA.count == chainB.count else { return false }
            return zip(chainA, chainB).allSatisfy { $0.hasSameStructure(as: $1) }
        default:
            return false
        }
    }

    /// Detaches `sourceLeafID` and inserts it into the horizontal chain at `horizontalDepth` containing `beforeLeafID`
    /// right before the sibling element that contains `beforeLeafID`, equalizing all columns in that chain.
    public func movingToHorizontalSeam(sourceLeafID: UUID, beforeLeafID: UUID, horizontalDepth: Int = 0) -> SplitNode {
        guard sourceLeafID != beforeLeafID,
              let sourceLeaf = leaf(withID: sourceLeafID),
              leaf(withID: beforeLeafID) != nil,
              let withoutSource = removing(leafID: sourceLeafID) else {
            return self
        }
        if let updated = withoutSource.insertingIntoHorizontalChain(
            .leaf(sourceLeaf),
            beforeSubtreeContaining: beforeLeafID,
            remainingDepth: max(0, horizontalDepth)
        ) {
            return updated
        }
        return Self.balancedChain([.leaf(sourceLeaf), withoutSource], axis: .horizontal)
    }

    private func insertingIntoHorizontalChain(
        _ newNode: SplitNode,
        beforeSubtreeContaining targetLeafID: UUID,
        remainingDepth: Int
    ) -> SplitNode? {
        switch self {
        case .leaf:
            return nil
        case .branch(let id, let axis, let ratio, let first, let second):
            guard leaf(withID: targetLeafID) != nil else { return nil }
            if axis == .horizontal {
                var chain = linearChain(along: .horizontal)
                if let idx = chain.firstIndex(where: { $0.leaf(withID: targetLeafID) != nil }) {
                    if remainingDepth > 0 {
                        if let updatedFirst = first.insertingIntoHorizontalChain(
                            newNode,
                            beforeSubtreeContaining: targetLeafID,
                            remainingDepth: remainingDepth - 1
                        ) {
                            return .branch(id: id, axis: axis, ratio: ratio, first: updatedFirst, second: second)
                        }
                        if let updatedSecond = second.insertingIntoHorizontalChain(
                            newNode,
                            beforeSubtreeContaining: targetLeafID,
                            remainingDepth: remainingDepth - 1
                        ) {
                            return .branch(id: id, axis: axis, ratio: ratio, first: first, second: updatedSecond)
                        }
                    }
                    chain.insert(newNode, at: idx)
                    return Self.balancedChain(chain, axis: .horizontal)
                }
            }
            if let updatedFirst = first.insertingIntoHorizontalChain(
                newNode,
                beforeSubtreeContaining: targetLeafID,
                remainingDepth: remainingDepth
            ) {
                return .branch(id: id, axis: axis, ratio: ratio, first: updatedFirst, second: second)
            }
            if let updatedSecond = second.insertingIntoHorizontalChain(
                newNode,
                beforeSubtreeContaining: targetLeafID,
                remainingDepth: remainingDepth
            ) {
                return .branch(id: id, axis: axis, ratio: ratio, first: first, second: updatedSecond)
            }
            return nil
        }
    }

    /// True if performing `rearranging` / `movingToRootEdge` would leave the split tree structurally unchanged.
    public func wouldBeNoOp(sourceLeafID: UUID, targetLeafID: UUID?, placement: SplitDropPlacement) -> Bool {
        if placement == .rootLeftPane || placement == .rootRightPane {
            let next = movingToRootEdge(sourceLeafID: sourceLeafID, placement: placement)
            return hasSameStructure(as: next)
        }
        guard let targetLeafID, sourceLeafID != targetLeafID else { return true }
        let next = rearranging(sourceLeafID: sourceLeafID, targetLeafID: targetLeafID, placement: placement)
        return hasSameStructure(as: next)
    }

    /// True if moving `sourceLeafID` onto the horizontal seam before `beforeLeafID` would leave the tree unchanged.
    public func wouldSeamMoveBeNoOp(sourceLeafID: UUID, beforeLeafID: UUID, horizontalDepth: Int = 0) -> Bool {
        guard sourceLeafID != beforeLeafID else { return true }
        let next = movingToHorizontalSeam(sourceLeafID: sourceLeafID, beforeLeafID: beforeLeafID, horizontalDepth: horizontalDepth)
        return hasSameStructure(as: next)
    }

    /// Toggles the split axis (horizontal <-> vertical) of the parent branch containing `leafID` (or root).
    public func rotatingParentBranch(of leafID: UUID) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case .branch(let id, let axis, let ratio, let first, let second):
            let directChildMatches: Bool = {
                if case .leaf(let l) = first, l.id == leafID { return true }
                if case .leaf(let l) = second, l.id == leafID { return true }
                return false
            }()
            if directChildMatches {
                let nextAxis: SplitAxis = (axis == .horizontal) ? .vertical : .horizontal
                return .branch(id: id, axis: nextAxis, ratio: ratio, first: first, second: second)
            }
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.rotatingParentBranch(of: leafID),
                second: second.rotatingParentBranch(of: leafID)
            )
        }
    }

    /// Swaps the first and second subtrees of the parent branch containing `leafID`.
    public func swappingSibling(of leafID: UUID) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case .branch(let id, let axis, let ratio, let first, let second):
            let directChildMatches: Bool = {
                if case .leaf(let l) = first, l.id == leafID { return true }
                if case .leaf(let l) = second, l.id == leafID { return true }
                return false
            }()
            if directChildMatches {
                return .branch(id: id, axis: axis, ratio: 1.0 - ratio, first: second, second: first)
            }
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.swappingSibling(of: leafID),
                second: second.swappingSibling(of: leafID)
            )
        }
    }

    /// Builds a clean multi-pane split layout tree from a dynamic layout mode (`Smart`, `Columns Only`, `Rows Only`, `Main + Stack`)
    /// for ANY number of channels (1, 2, 3, 4, 5, 6, 8, 9, ...).
    public static func fromPreset(_ preset: SplitLayoutPreset, channels: [String]) -> SplitNode {
        let safeChannels = channels.isEmpty ? ["/mentions"] : channels
        let leafNodes = safeChannels.map { SplitNode.leaf(SplitLeaf(channel: $0)) }
        if leafNodes.count == 1 {
            return leafNodes[0]
        }

        switch preset {
        case .smart:
            return autoLayout(channels: safeChannels)
        case .columns:
            return balancedChain(leafNodes, axis: .horizontal)
        case .rows:
            return balancedChain(leafNodes, axis: .vertical)
        case .mainAndStack:
            let primary = leafNodes[0]
            let sideStack = balancedChain(Array(leafNodes.dropFirst()), axis: .vertical)
            return .branch(id: UUID(), axis: .horizontal, ratio: 0.60, first: primary, second: sideStack)
        }
    }

    /// Computes balanced row column counts for Smart layout (`1...∞`):
    /// - 1...3 panes: single row of equal columns (`[1]`, `[2]`, `[3]`)
    /// - 4...8 panes: 2 rows up to 2×4 (`4 -> [2,2]`, `5 -> [3,2]`, `6 -> [3,3]`, `7 -> [4,3]`, `8 -> [4,4]`)
    /// - 9+ panes: 3×3 and beyond (`9 -> [3,3,3]`, `10 -> [4,3,3]`, `11 -> [4,4,3]`, `12 -> [4,4,4]`, `16 -> [4,4,4,4]`, ...)
    public static func autoLayoutRowCounts(for count: Int) -> [Int] {
        guard count > 0 else { return [] }
        if count <= 3 { return [count] }
        let rows = max(2, Int(floor(sqrt(Double(count)))))
        let base = count / rows
        let extra = count % rows
        return (0..<rows).map { rowIdx in
            base + (rowIdx < extra ? 1 : 0)
        }
    }

    /// Human-readable summary of the Smart layout for `count` channels.
    public static func autoLayoutDescription(for count: Int) -> String {
        layoutDescription(preset: .smart, count: count)
    }

    /// Human-readable summary for any dynamic layout mode + channel count.
    public static func layoutDescription(preset: SplitLayoutPreset, count: Int) -> String {
        guard count > 0 else { return "" }
        if count == 1 { return "Single pane" }
        switch preset {
        case .smart:
            let rows = autoLayoutRowCounts(for: count)
            if rows.count == 1 { return "\(count) equal columns" }
            if let first = rows.first, rows.allSatisfy({ $0 == first }) {
                return "\(rows.count)×\(first) grid"
            }
            return rows.map(String.init).joined(separator: " + ") + " grid"
        case .columns:
            return "\(count) equal columns"
        case .rows:
            return "\(count) equal rows"
        case .mainAndStack:
            return "Main + \(count - 1) stacked"
        }
    }

    /// Builds a balanced, equal-proportioned Smart layout for ANY number of channels (1, 2, 3, 4, 5, 6, 8, 9, ...).
    /// Channels are arranged left-to-right, top-to-bottom with zero truncation.
    public static func autoLayout(channels: [String]) -> SplitNode {
        let safeChannels = channels.isEmpty ? ["/mentions"] : channels
        let rowCounts = autoLayoutRowCounts(for: safeChannels.count)

        var offset = 0
        var rowNodes: [SplitNode] = []
        rowNodes.reserveCapacity(rowCounts.count)

        for colsInRow in rowCounts {
            let slice = safeChannels[offset..<(offset + colsInRow)]
            offset += colsInRow
            let leafNodes = slice.map { SplitNode.leaf(SplitLeaf(channel: $0)) }
            rowNodes.append(SplitNode.balancedChain(leafNodes, axis: .horizontal))
        }

        return SplitNode.balancedChain(rowNodes, axis: .vertical)
    }
}

public enum SplitLayoutPreset: String, CaseIterable, Identifiable, Sendable {
    case smart = "Smart"
    case columns = "Columns Only"
    case rows = "Rows Only"
    case mainAndStack = "Main + Stack"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .smart: return "Smart"
        case .columns: return "Columns"
        case .rows: return "Rows"
        case .mainAndStack: return "Main + Stack"
        }
    }

    public var subtitle: String {
        switch self {
        case .smart: return "Cols to 3, then 2×2…2×4, 3×3+"
        case .columns: return "All panes side-by-side"
        case .rows: return "All panes stacked vertically"
        case .mainAndStack: return "Primary pane + stacked side"
        }
    }

    public var symbolName: String {
        switch self {
        case .smart: return "rectangle.grid.2x2"
        case .columns: return "rectangle.split.3x1"
        case .rows: return "rectangle.split.1x2"
        case .mainAndStack: return "rectangle.lefthalf.inset.filled"
        }
    }
}

public struct WorkspaceTab: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var customTitle: String?
    public var isPinned: Bool
    public var root: SplitNode

    public init(id: UUID = UUID(), customTitle: String? = nil, isPinned: Bool = false, root: SplitNode) {
        self.id = id
        self.customTitle = customTitle
        self.isPinned = isPinned
        self.root = root
    }

    public init(channel: String, kind: ChannelKind? = nil, isPinned: Bool = false) {
        self.id = UUID()
        self.customTitle = nil
        self.isPinned = isPinned
        self.root = .leaf(SplitLeaf(channel: channel, kind: kind))
    }

    private enum CodingKeys: String, CodingKey {
        case id, customTitle, isPinned, root
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.root = try c.decode(SplitNode.self, forKey: .root)
    }

    /// Creates a deep duplicate of this tab with fresh node/leaf UUIDs.
    public func duplicated() -> WorkspaceTab {
        func cloneNode(_ node: SplitNode) -> SplitNode {
            switch node {
            case .leaf(let leaf):
                return .leaf(SplitLeaf(id: UUID(), channel: leaf.channel, kind: leaf.kind))
            case .branch(_, let axis, let ratio, let first, let second):
                return .branch(id: UUID(), axis: axis, ratio: ratio, first: cloneNode(first), second: cloneNode(second))
            }
        }
        return WorkspaceTab(id: UUID(), customTitle: customTitle, isPinned: false, root: cloneNode(root))
    }

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty {
            return customTitle
        }
        let leaves = root.allLeaves
        if leaves.count == 1 {
            return leaves[0].displayTitle
        }
        return leaves.prefix(2).map(\.displayTitle).joined(separator: " · ") + (leaves.count > 2 ? " +\(leaves.count - 2)" : "")
    }
}
