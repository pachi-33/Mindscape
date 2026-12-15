import Foundation
import CoreGraphics

struct LayoutResult {
    var frames: [UUID: CGRect] = [:]
    var depths: [UUID: Int] = [:]
    var children: [UUID: [UUID]] = [:]
    var drawOrder: [UUID] = []
    var bounds: CGRect = .zero
    /// 所有头部节点，按顺序排列
    var rootIDs: [UUID] = []
}

enum LayoutEngine {
    /// 横向间距
    private static let hGap: CGFloat = 56
    /// 纵向间距
    private static let vGap: CGFloat = 16
    /// 根节点与一级分支的额外间距
    private static let rootGap: CGFloat = 78
    /// 组织架构 / 树形图上下层之间的间距。
    /// 原来沿用 vGap（16pt），父节点到子节点之间几乎只剩一条线，
    /// 折叠控件还会压在子节点上；这里单独给足走线和按钮的空间。
    private static let orgLevelGap: CGFloat = 54
    /// 多个头部节点时，每棵树（岛）之间的垂直间距
    private static let islandGap: CGFloat = 84

    static func layout(_ map: MindMap) -> LayoutResult {
        var result = LayoutResult()
        guard !map.nodes.isEmpty else { return result }

        // 不用 uniqueKeysWithValues：导入/损坏数据里若有重复 ID，那个构造器会直接崩溃
        var byID: [UUID: MindNode] = [:]
        byID.reserveCapacity(map.nodes.count)
        for node in map.nodes { byID[node.id] = node }
        var roots = map.rootIDs

        var childrenMap: [UUID: [UUID]] = [:]
        for node in map.nodes {
            if let parentID = node.parentID {
                childrenMap[parentID, default: []].append(node.id)
            }
        }
        // 保持节点顺序
        for (parent, ids) in childrenMap {
            childrenMap[parent] = ids.sorted { lhs, rhs in
                (byID[lhs]?.order ?? 0) < (byID[rhs]?.order ?? 0)
            }
        }
        result.children = childrenMap

        // 深度 + 绘制顺序（BFS，父节点先画）。所有头部节点都是第 0 层。
        var depths: [UUID: Int] = [:]
        var order: [UUID] = []
        var visited: Set<UUID> = []
        func walk(from start: UUID) {
            var queue: [UUID] = [start]
            depths[start] = 0
            while !queue.isEmpty {
                let current = queue.removeFirst()
                guard visited.insert(current).inserted else { continue }
                order.append(current)
                let depth = depths[current] ?? 0
                for child in childrenMap[current] ?? [] {
                    depths[child] = depth + 1
                    queue.append(child)
                }
            }
        }
        for root in roots { walk(from: root) }
        // 数据损坏 / 环：把没走到的节点也当成独立头部，保证所有节点都有坐标
        for node in map.nodes where !visited.contains(node.id) {
            roots.append(node.id)
            walk(from: node.id)
        }
        result.rootIDs = roots
        result.depths = depths
        result.drawOrder = order

        var sizes: [UUID: CGSize] = [:]
        for node in map.nodes {
            let level = min(depths[node.id] ?? 0, 2)
            sizes[node.id] = NodeMeasurer.size(for: node, level: level)
        }

        let context = Context(
            byID: byID,
            sizes: sizes,
            children: childrenMap,
            collapsed: Set(map.nodes.filter(\.collapsed).map(\.id)),
            mindMapMode: map.resolvedMindMapLayoutMode,
            compactLogicLayout: map.isLogicMap && map.compactLogicLayout,
            frames: [:]
        )

        if roots.count <= 1, let rootID = roots.first {
            var single = context
            layoutIsland(rootID: rootID, style: map.layout, &single)
            result.frames = single.frames
        } else {
            result.frames = layoutForest(roots: roots, style: map.layout, base: context)
        }

        var union: CGRect = .null
        for rect in result.frames.values {
            union = union.union(rect)
        }
        for geometry in NavigationLineGeometry.lines(in: map, frames: result.frames) {
            union = union.union(geometry.bounds)
        }
        result.bounds = union.isNull ? .zero : union.insetBy(dx: -60, dy: -50)
        return result
    }

    private static func layoutIsland(rootID: UUID, style: MapLayout, _ ctx: inout Context) {
        switch style {
        case .mindMap:
            layoutMindMap(rootID: rootID, &ctx)
        case .logicRight, .logicLeft:
            layoutLogic(rootID: rootID, direction: style == .logicRight ? 1 : -1, &ctx)
        case .braceMap:
            layoutFixedRight(rootID: rootID, &ctx)
        case .orgChart, .tree:
            layoutOrg(rootID: rootID, &ctx)
        case .timeline:
            layoutTimeline(rootID: rootID, &ctx)
        case .free:
            layoutFree(rootID: rootID, &ctx)
        }
    }

    /// 多个头部节点：每棵树独立布局，然后按顺序垂直堆叠，水平居中对齐。
    private static func layoutForest(roots: [UUID], style: MapLayout, base: Context) -> [UUID: CGRect] {
        var frames: [UUID: CGRect] = [:]
        var cursorY: CGFloat = 0

        for root in roots {
            var island = base
            layoutIsland(rootID: root, style: style, &island)
            guard let bounds = union(of: island.frames.values) else { continue }

            let dx = -bounds.midX
            let dy = cursorY - bounds.minY
            for (id, rect) in island.frames {
                // 自由布局里用户摆好的位置是绝对坐标，不能被堆叠偏移改掉
                if style == .free, let position = base.byID[id]?.position {
                    frames[id] = CGRect(origin: position, size: rect.size)
                } else {
                    frames[id] = rect.offsetBy(dx: dx, dy: dy)
                }
            }
            cursorY += bounds.height + islandGap
        }
        return frames
    }

    private static func union(of rects: Dictionary<UUID, CGRect>.Values) -> CGRect? {
        var union: CGRect = .null
        for rect in rects { union = union.union(rect) }
        return union.isNull ? nil : union
    }

    // MARK: - Context

    private struct Context {
        let byID: [UUID: MindNode]
        let sizes: [UUID: CGSize]
        let children: [UUID: [UUID]]
        let collapsed: Set<UUID>
        let mindMapMode: MindMapLayoutMode
        let compactLogicLayout: Bool
        var frames: [UUID: CGRect]

        func size(_ id: UUID) -> CGSize { sizes[id] ?? CGSize(width: 100, height: 40) }
        func kids(_ id: UUID) -> [UUID] { children[id] ?? [] }
        func isCollapsed(_ id: UUID) -> Bool { collapsed.contains(id) }
    }

    private static func nodeHeight(_ id: UUID, _ ctx: inout Context) -> CGFloat {
        ctx.size(id).height
    }

    private static func subtreeHeight(_ id: UUID, _ ctx: inout Context, depth: Int = 0) -> CGFloat {
        let own = nodeHeight(id, &ctx)
        let kids = ctx.kids(id)
        guard !kids.isEmpty, !ctx.isCollapsed(id), depth < 256 else { return own }
        let total = kids.reduce(CGFloat(0)) {
            $0 + subtreeHeight($1, &ctx, depth: depth + 1)
        } + vGap * CGFloat(kids.count - 1)
        return max(own, total)
    }

    /// 忽略折叠状态的高度：只用于给一级分支分左右侧，保证结构稳定
    private static func expandedSubtreeHeight(_ id: UUID, _ ctx: inout Context, depth: Int = 0) -> CGFloat {
        let own = nodeHeight(id, &ctx)
        let kids = ctx.kids(id)
        guard !kids.isEmpty, depth < 256 else { return own }
        let total = kids.reduce(CGFloat(0)) {
            $0 + expandedSubtreeHeight($1, &ctx, depth: depth + 1)
        } + vGap * CGFloat(kids.count - 1)
        return max(own, total)
    }

    private static func subtreeWidth(_ id: UUID, _ ctx: inout Context, depth: Int = 0) -> CGFloat {
        let own = ctx.size(id).width
        let kids = ctx.kids(id)
        guard !kids.isEmpty, !ctx.isCollapsed(id), depth < 256 else { return own }
        let total = kids.reduce(CGFloat(0)) {
            $0 + subtreeWidth($1, &ctx, depth: depth + 1)
        } + hGap * CGFloat(kids.count - 1)
        return max(own, total)
    }

    /// 忽略折叠状态的宽度：组织架构图用它分配水平槽位。
    /// 折叠某个分支后如果按实际宽度重排，根节点和同级分支会整体左右跳；
    /// 保留展开时的槽位，收起/展开位置才稳定。
    private static func expandedSubtreeWidth(_ id: UUID, _ ctx: inout Context, depth: Int = 0) -> CGFloat {
        let own = ctx.size(id).width
        let kids = ctx.kids(id)
        guard !kids.isEmpty, depth < 256 else { return own }
        let total = kids.reduce(CGFloat(0)) {
            $0 + expandedSubtreeWidth($1, &ctx, depth: depth + 1)
        } + hGap * CGFloat(kids.count - 1)
        return max(own, total)
    }

    // MARK: - Mind map

    private static func layoutMindMap(rootID: UUID, _ ctx: inout Context) {
        let rootSize = ctx.size(rootID)
        let rootRect = CGRect(x: -rootSize.width / 2, y: -rootSize.height / 2, width: rootSize.width, height: rootSize.height)
        ctx.frames[rootID] = rootRect

        let kids = ctx.kids(rootID)
        guard !kids.isEmpty, !ctx.isCollapsed(rootID) else { return }

        var right: [UUID] = []
        var left: [UUID] = []
        var rightHeight: CGFloat = 0
        var leftHeight: CGFloat = 0
        for kid in kids {
            // 用“完全展开时”的高度分侧：折叠 / 展开不应让一级分支换边，
            // 否则转场时整个分支会横穿根节点，看起来像糊成一团。
            let height = expandedSubtreeHeight(kid, &ctx)
            let side: MindMapSide
            switch ctx.mindMapMode {
            case .balanced:
                side = rightHeight <= leftHeight ? .right : .left
            case .remember:
                // 记住布局优先使用用户拖动后记录的左右侧；
                // 旧数据 / 新分支还没有记录时，落到当前更空的一侧。
                side = ctx.byID[kid]?.branchSide
                    ?? (rightHeight <= leftHeight ? .right : .left)
            }
            if side == .right {
                right.append(kid)
                rightHeight += height + vGap
            } else {
                left.append(kid)
                leftHeight += height + vGap
            }
        }

        placeColumn(right, x: rootRect.maxX + rootGap, direction: 1, centerY: 0, &ctx)
        placeColumn(left, x: rootRect.minX - rootGap, direction: -1, centerY: 0, &ctx)
    }

    private static func placeColumn(_ ids: [UUID], x: CGFloat, direction: CGFloat, centerY: CGFloat, _ ctx: inout Context) {
        guard !ids.isEmpty else { return }
        let heights = ids.map { subtreeHeight($0, &ctx) }
        let total = heights.reduce(0, +) + vGap * CGFloat(ids.count - 1)
        var top = centerY - total / 2
        for (index, id) in ids.enumerated() {
            let height = heights[index]
            let childCenter = top + height / 2
            if direction > 0 {
                placeRight(id: id, x: x, centerY: childCenter, &ctx)
            } else {
                placeLeft(id: id, x: x, centerY: childCenter, &ctx)
            }
            top += height + vGap
        }
    }

    private static func placeRight(id: UUID, x: CGFloat, centerY: CGFloat, _ ctx: inout Context) {
        guard ctx.frames[id] == nil else { return }
        let size = ctx.size(id)
        let rect = CGRect(x: x, y: centerY - size.height / 2, width: size.width, height: size.height)
        ctx.frames[id] = rect

        let kids = ctx.kids(id)
        guard !kids.isEmpty, !ctx.isCollapsed(id) else { return }

        let heights = kids.map { subtreeHeight($0, &ctx) }
        let total = heights.reduce(0, +) + vGap * CGFloat(kids.count - 1)
        var top = centerY - total / 2
        for (index, kid) in kids.enumerated() {
            let height = heights[index]
            placeRight(id: kid, x: rect.maxX + hGap, centerY: top + height / 2, &ctx)
            top += height + vGap
        }
    }

    private static func placeLeft(id: UUID, x: CGFloat, centerY: CGFloat, _ ctx: inout Context) {
        guard ctx.frames[id] == nil else { return }
        let size = ctx.size(id)
        let rect = CGRect(x: x - size.width, y: centerY - size.height / 2, width: size.width, height: size.height)
        ctx.frames[id] = rect

        let kids = ctx.kids(id)
        guard !kids.isEmpty, !ctx.isCollapsed(id) else { return }

        let heights = kids.map { subtreeHeight($0, &ctx) }
        let total = heights.reduce(0, +) + vGap * CGFloat(kids.count - 1)
        var top = centerY - total / 2
        for (index, kid) in kids.enumerated() {
            let height = heights[index]
            placeLeft(id: kid, x: rect.minX - hGap, centerY: top + height / 2, &ctx)
            top += height + vGap
        }
    }

    // MARK: - Logic

    private struct LogicEntry {
        let id: UUID
        let x: CGFloat
        let size: CGSize
        var y: CGFloat = 0
        var children = 0..<0

        // 单行节点沿用原有留白，多行节点按实际高度增加，避免长文把分支撑得过散。
        var paddedHeight: CGFloat {
            let margin = min(max(size.height / 5, vGap / 2), 14)
            return size.height + 2 * margin
        }

        func childGap(isRoot: Bool, averageChildWidth: CGFloat) -> CGFloat {
            let base = isRoot ? rootGap : hGap
            let parentExtra = size.width - NodeMeasurer.minimumWidth(level: isRoot ? 0 : 1)
            let childExtra = averageChildWidth - NodeMeasurer.minimumWidth(level: 1)
            return base + min(base / 4, ((parentExtra + childExtra) / 8).rounded())
        }
    }

    /// 同层节点宽度不同，后代可能跨列。用画布上的 8 点宽竖条记录整棵子树的外沿。
    private struct LogicContour {
        private static let bandWidth: CGFloat = 8
        private var bands: [Int: ClosedRange<CGFloat>] = [:]
        // 改变相对原点即可让父节点居中，无需挪动整棵子树。
        var center: CGFloat = 0

        private mutating func include(_ span: ClosedRange<CGFloat>, in column: Int) {
            if let old = bands[column] {
                bands[column] = min(old.lowerBound, span.lowerBound)...max(old.upperBound, span.upperBound)
            } else {
                bands[column] = span
            }
        }

        mutating func reserve(from start: CGFloat, to end: CGFloat, halfHeight: CGFloat) {
            let span = (center - halfHeight)...(center + halfHeight)
            for column in Int(start / Self.bandWidth)..<Int(ceil(end / Self.bandWidth)) {
                include(span, in: column)
            }
        }

        /// 所有子节点共用起点和控制点横坐标。首尾两条曲线包住其余连线。
        /// 两个坐标均单调，分段端点构成的矩形能覆盖整段贝塞尔曲线。
        mutating func reserveConnectors(from x: CGFloat, gap: CGFloat, spread: CGFloat) {
            let control = BeamGeometry.controlDistance(for: gap)
            var previous = x
            for step in 1...8 {
                let t = CGFloat(step) / 8
                let progress = t * t * (3 - 2 * t)
                let next = x + progress * gap + 3 * t * (1 - t) * (1 - 2 * t) * control
                // 留出线条本身的宽度，覆盖恰好落在竖条边界上的笔画。
                reserve(from: previous - 2, to: next + 2, halfHeight: progress * spread + vGap / 2)
                previous = next
            }
        }

        /// 新分支要避开已排的所有分支，尤其是隔着一个短分支的深层节点。
        mutating func append(_ other: inout LogicContour) -> CGFloat {
            // 总是把较小的轮廓并入较大的轮廓，避免每一层都复制最深的分支。
            let insertAbove = bands.count < other.bands.count
            if insertAbove { swap(&self, &other) }
            var shift = center - other.center
            for (column, span) in other.bands {
                guard let existing = bands[column] else { continue }
                if insertAbove {
                    shift = min(shift, existing.lowerBound - span.upperBound)
                } else {
                    shift = max(shift, existing.upperBound - span.lowerBound)
                }
            }
            for (column, span) in other.bands {
                include((span.lowerBound + shift)...(span.upperBound + shift), in: column)
            }
            let distance = abs(other.center + shift - center)
            // 合并后的原点始终是第一个兄弟的中心。
            if insertAbove { center = other.center + shift }
            return distance
        }
    }

    private static func layoutLogic(rootID: UUID, direction: CGFloat, _ ctx: inout Context) {
        // 先统一向右展开。按广度优先顺序记录可见节点，兄弟在数组中连续。
        var entries = [LogicEntry(id: rootID, x: 0, size: ctx.size(rootID))]
        var visited: Set<UUID> = [rootID]
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            let children = ctx.isCollapsed(entry.id) ? [] : ctx.kids(entry.id).filter { visited.insert($0).inserted }
            if !children.isEmpty {
                let start = entries.count
                let average = children.reduce(CGFloat.zero) { $0 + ctx.size($1).width } / CGFloat(children.count)
                let x = entry.x + entry.size.width + entry.childGap(isRoot: index == 0, averageChildWidth: average)
                for child in children {
                    entries.append(LogicEntry(id: child, x: x, size: ctx.size(child)))
                }
                entries[index].children = start..<entries.count
            }
            index += 1
        }

        if ctx.compactLogicLayout {
            compactLogicOffsets(&entries, ctx)
        } else {
            standardLogicOffsets(&entries)
        }

        for i in entries.indices {
            let entry = entries[i]
            let size = entry.size
            let x = direction > 0 ? entry.x : -entry.x - size.width
            ctx.frames[entry.id] = CGRect(x: x, y: entry.y - size.height / 2, width: size.width, height: size.height)
            for child in entry.children { entries[child].y += entry.y }
        }
    }

    // 标准模式按含留白的子树总高度分区，兄弟分支在所有层级都独占空间。
    private static func standardLogicOffsets(_ entries: inout [LogicEntry]) {
        var heights = Array(repeating: CGFloat.zero, count: entries.count)
        for i in entries.indices.reversed() {
            let children = entries[i].children
            let total = children.reduce(CGFloat.zero) { $0 + heights[$1] }
            heights[i] = max(entries[i].paddedHeight, total)
            var top = -total / 2
            for child in children {
                entries[child].y = top + heights[child] / 2
                top += heights[child]
            }
        }
    }

    // 自底向上合并已包含留白的轮廓，记录子节点相对父节点的纵向偏移。
    private static func compactLogicOffsets(_ entries: inout [LogicEntry], _ ctx: Context) {
        var contours = Array(repeating: LogicContour(), count: entries.count)
        for i in entries.indices.reversed() {
            let entry = entries[i]
            let edge = entry.x + entry.size.width
            var contour = LogicContour()
            if let first = entry.children.first {
                swap(&contour, &contours[first])
                var lastY: CGFloat = 0
                for child in entry.children.dropFirst() {
                    lastY = contour.append(&contours[child])
                    entries[child].y = lastY
                    contours[child] = LogicContour()
                }
                let spread = lastY / 2
                for child in entry.children { entries[child].y -= spread }
                contour.center += spread
                contour.reserveConnectors(from: edge, gap: entries[first].x - edge, spread: spread)
            }
            contour.reserve(from: entry.x, to: edge, halfHeight: entry.paddedHeight / 2)
            if !ctx.kids(entry.id).isEmpty {
                let end = edge + NodeControlGeometry.horizontalOffset + NodeControlGeometry.hitRadius
                contour.reserve(from: edge, to: end, halfHeight: NodeControlGeometry.hitRadius + vGap / 2)
            }
            contours[i] = contour
        }
    }

    /// 括号图和自由布局仍沿用固定间距。
    private static func layoutFixedRight(rootID: UUID, _ ctx: inout Context) {
        let rootSize = ctx.size(rootID)
        let rootRect = CGRect(x: 0, y: -rootSize.height / 2, width: rootSize.width, height: rootSize.height)
        ctx.frames[rootID] = rootRect
        guard !ctx.isCollapsed(rootID) else { return }

        placeColumn(ctx.kids(rootID), x: rootRect.maxX + rootGap, direction: 1, centerY: 0, &ctx)
    }

    // MARK: - Org / tree

    private static func layoutOrg(rootID: UUID, _ ctx: inout Context) {
        let width = expandedSubtreeWidth(rootID, &ctx)
        placeOrg(id: rootID, centerX: width / 2, top: 0, &ctx)
    }

    @discardableResult
    private static func placeOrg(id: UUID, centerX: CGFloat, top: CGFloat, _ ctx: inout Context) -> CGFloat {
        if let existing = ctx.frames[id] { return existing.maxY }
        let size = ctx.size(id)
        let rect = CGRect(x: centerX - size.width / 2, y: top, width: size.width, height: size.height)
        ctx.frames[id] = rect

        let kids = ctx.kids(id)
        guard !kids.isEmpty, !ctx.isCollapsed(id) else { return rect.maxY }

        let widths = kids.map { expandedSubtreeWidth($0, &ctx) }
        let total = widths.reduce(0, +) + hGap * CGFloat(kids.count - 1)
        var left = centerX - total / 2
        var maxY = rect.maxY
        for (index, kid) in kids.enumerated() {
            let width = widths[index]
            let childMaxY = placeOrg(id: kid, centerX: left + width / 2, top: rect.maxY + orgLevelGap, &ctx)
            maxY = max(maxY, childMaxY)
            left += width + hGap
        }
        return maxY
    }

    // MARK: - Timeline

    private static func layoutTimeline(rootID: UUID, _ ctx: inout Context) {
        let rootSize = ctx.size(rootID)
        let rootRect = CGRect(x: 0, y: -rootSize.height / 2, width: rootSize.width, height: rootSize.height)
        ctx.frames[rootID] = rootRect

        let milestones = ctx.kids(rootID)
        guard !milestones.isEmpty, !ctx.isCollapsed(rootID) else { return }

        var x = rootRect.maxX + 64
        for milestone in milestones {
            let size = ctx.size(milestone)
            let rect = CGRect(x: x, y: -size.height / 2, width: size.width, height: size.height)
            ctx.frames[milestone] = rect

            var columnWidth = size.width
            var descendants: [(UUID, Int)] = ctx.isCollapsed(milestone) ? [] : ctx.kids(milestone).map { ($0, 1) }
            var seen: Set<UUID> = [milestone, rootID]
            var index = 0
            while index < descendants.count {
                let (child, depth) = descendants[index]
                index += 1
                guard seen.insert(child).inserted else { continue }
                columnWidth = max(columnWidth, ctx.size(child).width + CGFloat(depth) * 14)
                if !ctx.isCollapsed(child) {
                    for grandchild in ctx.kids(child) {
                        descendants.append((grandchild, depth + 1))
                    }
                }
            }

            var childTop = rect.maxY + 30
            for (child, depth) in descendants {
                let childSize = ctx.size(child)
                let childX = rect.minX + CGFloat(depth) * 14
                let childRect = CGRect(x: childX, y: childTop, width: childSize.width, height: childSize.height)
                ctx.frames[child] = childRect
                childTop = childRect.maxY + 10
            }

            x += columnWidth + 60
        }
    }

    // MARK: - Free

    private static func layoutFree(rootID: UUID, _ ctx: inout Context) {
        // 先用逻辑图给出默认位置，用户拖动后再覆盖
        layoutFixedRight(rootID: rootID, &ctx)
        for id in subtreeIDs(of: rootID, in: ctx) {
            guard let position = ctx.byID[id]?.position else { continue }
            let size = ctx.size(id)
            ctx.frames[id] = CGRect(x: position.x, y: position.y, width: size.width, height: size.height)
        }
    }

    private static func subtreeIDs(of id: UUID, in ctx: Context) -> Set<UUID> {
        var result: Set<UUID> = []
        var stack: [UUID] = [id]
        while let current = stack.popLast() {
            guard result.insert(current).inserted else { continue }
            stack.append(contentsOf: ctx.kids(current))
        }
        return result
    }
}
