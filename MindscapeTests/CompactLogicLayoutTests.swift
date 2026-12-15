import AppKit
import PDFKit
import XCTest
@testable import Mindscape

@MainActor
final class CompactLogicLayoutTests: XCTestCase {
    func testBothModesDeriveGapsFromLocalDimensions() throws {
        for compact in [false, true] {
            for style in [MapLayout.logicLeft, .logicRight] {
                var map = sample()
                map.nodes.removeLast(5)
                map.layout = style
                map.compactLogicLayout = compact
                func gaps() throws -> (horizontal: CGFloat, vertical: CGFloat) {
                    let frames = LayoutEngine.layout(map).frames
                    let root = try XCTUnwrap(frames[map.rootID])
                    let first = try XCTUnwrap(frames[map.nodes[1].id])
                    let last = try XCTUnwrap(frames[map.nodes[2].id])
                    let right = style == .logicRight
                    XCTAssertEqual(right ? first.minX : first.maxX, right ? last.minX : last.maxX)
                    return (right ? first.minX - root.maxX : root.minX - first.maxX, last.minY - first.maxY)
                }
                let original = try gaps()
                map.nodes[1].text = "把一个短标题改为很宽的多行标题\n新的一行"
                let expanded = try gaps()
                XCTAssertGreaterThan(expanded.horizontal, original.horizontal)
                XCTAssertGreaterThan(expanded.vertical, original.vertical)
                map.nodes[0].text = String(repeating: "宽标题", count: 10)
                map.nodes[1].text = String(repeating: "多行标题\n", count: 16)
                let large = try gaps()
                XCTAssertLessThanOrEqual(large.horizontal, 1.25 * original.horizontal)
                XCTAssertLessThanOrEqual(large.vertical, 28)
                try assertClearance(map, example: 0)
            }
        }
    }

    func testInlineEditingReflowsBeforeCommitAndRestoresWhenTextShrinks() throws {
        for compact in [false, true] {
            for layout in [MapLayout.logicLeft, .logicRight] {
                var map = sample()
                map.compactLogicLayout = compact
                map.layout = layout
                try assertInlineReflow(map)
            }
        }
    }

    private func assertInlineReflow(_ map: MindMap) throws {
        let editor = MapEditor(map: map, store: try DocumentStore(inMemory: true))
        let canvas = MindCanvasView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = canvas
        defer { window.contentView = nil }
        canvas.attach(editor: editor, theme: editor.theme)
        canvas.setZoom(1)
        let before = LayoutEngine.layout(map)
        let leaf = map.nodes[2]
        canvas.beginEditing(leaf.id)
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.last)
        let longText = "需要向相邻分支借用空间的长标题\n已经换行的第二行"
        for text in ["C", longText, leaf.text] {
            field.insertText(text, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
            XCTAssertEqual(editor.map.node(leaf.id)?.text, text)
            let layout = LayoutEngine.layout(editor.map)
            let frame = try XCTUnwrap(layout.frames[leaf.id])
            let center = canvas.worldToView(CGPoint(x: frame.midX, y: frame.midY))
            XCTAssertEqual(center.x, canvas.bounds.midX, accuracy: 1)
            XCTAssertEqual(center.y, canvas.bounds.midY, accuracy: 1)
            try assertClearance(editor.map, example: 0)
            if text == longText {
                XCTAssertGreaterThan(layout.bounds.height, before.bounds.height)
            } else {
                XCTAssertEqual(layout.frames, before.frames)
            }
        }
        canvas.commitEditing()
    }

    func testDeepTreeWithALeafBeforeEveryLongBranch() throws {
        var nodes = [MindNode(text: "根")]
        for _ in 0..<320 {
            let parent = try XCTUnwrap(nodes.last)
            nodes.append(MindNode(parentID: parent.id, text: "短"))
            nodes.append(MindNode(parentID: parent.id, text: "长", order: 1))
        }
        let map = MindMap(nodes: nodes, layout: .logicRight)
        let layout = LayoutEngine.layout(map)
        XCTAssertEqual(layout.frames.count, nodes.count)
        for i in stride(from: 1, to: nodes.count, by: 2) {
            let leaf = try XCTUnwrap(layout.frames[nodes[i].id])
            let branch = try XCTUnwrap(layout.frames[nodes[i + 1].id])
            XCTAssertEqual(branch.minY - leaf.maxY, 16, accuracy: 0.01)
        }
    }

    private func assertClearance(_ map: MindMap, example: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        let layout = LayoutEngine.layout(map)
        let frames = layout.frames
        let context = "example \(example), \(map.layout), compact=\(map.compactLogicLayout)"
        var visible = Set<UUID>()
        var stack = map.rootIDs
        while let id = stack.popLast(), visible.insert(id).inserted {
            if map.node(id)?.collapsed == false {
                stack.append(contentsOf: layout.children[id] ?? [])
            }
        }
        XCTAssertEqual(Set(frames.keys), visible, context, file: file, line: line)

        for node in map.nodes {
            guard let frame = frames[node.id] else { continue }
            for (id, other) in frames where node.id != id && other.minX < frame.maxX && other.maxX > frame.minX {
                let clearance = max(other.minY - frame.maxY, frame.minY - other.maxY)
                XCTAssertGreaterThanOrEqual(clearance, 16 - 0.001, context, file: file, line: line)
            }
            if let center = NodeControlGeometry.collapseControlCenter(for: node.id, in: map, layout: layout) {
                let r = NodeControlGeometry.hitRadius
                let control = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
                XCTAssertFalse(frames.values.contains { $0.intersects(control) }, context, file: file, line: line)
            }
            let children = (layout.children[node.id] ?? []).compactMap { frames[$0] }
            for (a, b) in zip(children, children.dropFirst()) {
                XCTAssertLessThan(a.midY, b.midY, context, file: file, line: line)
            }
            guard let parentID = node.parentID, let parent = frames[parentID] else { continue }
            let stroke = MapRenderer.beamPath(from: parent, to: frame).cgPath.copy(
                strokingWithWidth: 2.2, lineCap: .round, lineJoin: .round, miterLimit: 10
            )
            let bounds = stroke.boundingBoxOfPath
            for (id, rect) in frames where id != node.id && id != parentID && bounds.intersects(rect) {
                XCTAssertFalse(stroke.intersects(CGPath(rect: rect, transform: nil)), context, file: file, line: line)
            }
        }
    }

    func testDeepBranchesSeparatedByALeafAndVariableWidthNodes() throws {
        var map = sample()
        let c = MindNode(parentID: map.rootID, text: "C", order: 2)
        map.nodes.append(c)
        for i in 0..<7 {
            let node = MindNode(parentID: c.id, text: i == 3 ? "多行\n标题\n测试" : "子主题", order: i)
            map.nodes.append(node)
            map.nodes.append(MindNode(parentID: node.id, text: "较长的后代节点标题"))
        }
        for layout in [MapLayout.logicRight, .logicLeft] {
            map.layout = layout
            map.nodes[2].text = "B"
            try assertClearance(map, example: 0)
            map.nodes[2].text = "这个兄弟节点足够宽，会伸到相邻分支的子节点下方"
            try assertClearance(map, example: 1)
        }
    }

    func testLeafAboveTallBranchAlsoUsesAvailableSpace() throws {
        var map = sample()
        map.nodes[1].order = 2
        let layout = LayoutEngine.layout(map)
        let leaf = try XCTUnwrap(layout.frames[map.nodes[2].id])
        let branch = try XCTUnwrap(layout.frames[map.nodes[1].id])
        XCTAssertEqual(branch.minY - leaf.maxY, 16, accuracy: 0.01)
        try assertClearance(map, example: 0)
    }

    func testGeneratedTreesKeepNodesControlsAndConnectorsClear() throws {
        // 固定种子使每次运行覆盖相同的父子关系、文字宽度和折叠组合。
        var seed: UInt64 = 20261215
        func next(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % limit
        }
        let texts = ["短", "两行\n文字", "这是一段可能换行的很长的文字，用来测试跨列排版", "项目进度", "Review", "Read the documentation"]
        for example in 0..<40 {
            var nodes = [MindNode(text: "中心")]
            for i in 1...60 {
                let parent = nodes[next(i)]
                nodes.append(MindNode(parentID: parent.id, text: texts[next(texts.count)],
                                      icon: next(4) == 0 ? "star" : nil,
                                      collapsed: next(12) == 0, order: i))
            }
            for style in [MapLayout.logicRight, .logicLeft] {
                for compact in [false, true] {
                    let map = MindMap(nodes: nodes, layout: style, compactLogicLayout: compact)
                    try assertClearance(map, example: example)
                }
            }
        }
    }

    func testOtherLayoutsIgnoreCompactSetting() {
        var map = sample()
        for layout in MapLayout.allCases where layout != .logicLeft && layout != .logicRight {
            map.layout = layout
            map.compactLogicLayout = false
            let standard = LayoutEngine.layout(map)
            map.compactLogicLayout = true
            XCTAssertEqual(LayoutEngine.layout(map).frames, standard.frames, layout.rawValue)
        }
    }

    func testGraphicExportsMatchCanvasHeightInBothModes() throws {
        let root = MindNode(text: "旅行计划")
        let branches = ["预算", "行程", "住宿", "交通"].enumerated().map {
            MindNode(parentID: root.id, text: $0.element, order: $0.offset)
        }
        let days = ["第一天 · 抵达", "第二天 · 古城", "第三天 · 洱海", "第四天 · 苍山", "第五天 · 返程"].enumerated().map {
            MindNode(parentID: branches[1].id, text: $0.element, order: $0.offset)
        }
        var map = MindMap(nodes: [root] + branches + days, layout: .logicRight, themeID: "paper")
        for compact in [false, true] {
            map.compactLogicLayout = compact
            let height = LayoutEngine.layout(map).bounds.height
            let png = try ExportService.makeData(map: map, format: .png, scale: 1)
            let image = try XCTUnwrap(NSBitmapImageRep(data: png))
            XCTAssertEqual(image.pixelsHigh, Int(ceil(height)))
            let pdf = try ExportService.makeData(map: map, format: .pdf)
            let page = try XCTUnwrap(PDFDocument(data: pdf)?.page(at: 0))
            XCTAssertEqual(page.bounds(for: .mediaBox).height, height, accuracy: 1)
            let preview = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            preview.name = compact ? "compact.png" : "standard.png"
            preview.lifetime = .keepAlways
            add(preview)
        }
    }

    private func sample() -> MindMap {
        let root = MindNode(text: "中心")
        let a = MindNode(parentID: root.id, text: "A")
        let b = MindNode(parentID: root.id, text: "B", order: 1)
        let leaves = (0..<5).map { MindNode(parentID: a.id, text: "A\($0)", order: $0) }
        return MindMap(nodes: [root, a, b] + leaves, layout: .logicRight)
    }

    func testLeafSharesRowsInBothDirectionsAndStandardLayoutIsRestored() throws {
        var map = sample()
        let a = map.nodes[1].id
        let b = map.nodes[2].id
        let right = LayoutEngine.layout(map)
        for style in [MapLayout.logicRight, .logicLeft] {
            map.layout = style
            let editor = MapEditor(map: map, store: try DocumentStore(inMemory: true))
            let compact = LayoutEngine.layout(editor.map)
            let branch = try XCTUnwrap(compact.frames[a])
            let leaf = try XCTUnwrap(compact.frames[b])
            XCTAssertEqual(leaf.minY - branch.maxY, 16, accuracy: 0.01)
            let row = try XCTUnwrap(compact.frames[map.nodes[6].id])
            XCTAssertLessThan(abs(leaf.midY - row.midY), leaf.height / 2)
            editor.setCompactLogicLayout(false)
            let standard = LayoutEngine.layout(editor.map)
            XCTAssertLessThan(compact.bounds.height, standard.bounds.height)
            let bottom = try XCTUnwrap(standard.frames[map.nodes[7].id])
            XCTAssertEqual(try XCTUnwrap(standard.frames[b]).minY - bottom.maxY, 16, accuracy: 0.01)
            for (id, frame) in compact.frames {
                XCTAssertEqual(frame.size, standard.frames[id]?.size)
                XCTAssertEqual(frame.minX, standard.frames[id]?.minX)
                let original = try XCTUnwrap(right.frames[id])
                XCTAssertEqual(frame.midY, original.midY)
                XCTAssertEqual(frame.midX, style == .logicRight ? original.midX : -original.midX)
            }
            editor.undo()
            XCTAssertEqual(LayoutEngine.layout(editor.map).frames, compact.frames)
            editor.redo()
            XCTAssertEqual(LayoutEngine.layout(editor.map).frames, standard.frames)
        }
    }

    func testCollapsedBranchesReserveNoSpaceAcrossMultipleRoots() throws {
        var map = sample()
        let second = sample()
        map.nodes += second.nodes
        let expanded = LayoutEngine.layout(map)
        let secondY = try XCTUnwrap(expanded.frames[second.rootID]).midY
        map.nodes[1].collapsed = true
        let collapsed = LayoutEngine.layout(map)
        XCTAssertEqual(collapsed.frames.count, map.nodes.count - 5)
        XCTAssertLessThan(try XCTUnwrap(collapsed.frames[second.rootID]).midY, secondY)
        let firstBottom = try XCTUnwrap(map.nodes.prefix(3).compactMap { collapsed.frames[$0.id]?.maxY }.max())
        let secondTop = try XCTUnwrap(second.nodes.compactMap { collapsed.frames[$0.id]?.minY }.min())
        XCTAssertEqual(secondTop - firstBottom, 84, accuracy: 0.01)
        map.nodes[1].collapsed = false
        XCTAssertEqual(LayoutEngine.layout(map).frames, expanded.frames)
    }

    func testDefaultAndLegacyMapsUseCompactLayout() throws {
        for layout in [MapLayout.logicLeft, .logicRight] {
            let map = MindMap.blank(layout: layout)
            XCTAssertTrue(map.compactLogicLayout)
            let data = try JSONEncoder().encode(map)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object.removeValue(forKey: "compactLogicLayout")
            let legacy = try JSONSerialization.data(withJSONObject: object)
            XCTAssertTrue(try JSONDecoder().decode(MindMap.self, from: legacy).compactLogicLayout)
        }
    }

    func testChoiceIsUndoableAndPersistsPerMapAcrossLayoutsAndJSON() throws {
        let store = try DocumentStore(inMemory: true)
        var map = MindMap.blank(layout: .logicRight)
        let child = MindNode(parentID: map.rootID, text: "A")
        map.nodes.append(child)
        map.navigationLines = [NavigationLine(sourceID: map.rootID, targetID: child.id)]
        let editor = MapEditor(map: map, store: store)
        editor.setCompactLogicLayout(false)
        editor.setCompactLogicLayout(false)
        XCTAssertEqual(editor.undoCount, 1)
        XCTAssertFalse(editor.map.compactLogicLayout)
        editor.undo()
        XCTAssertTrue(editor.map.compactLogicLayout)
        editor.redo()
        XCTAssertFalse(editor.map.compactLogicLayout)
        XCTAssertEqual(editor.map.nodes, map.nodes)
        XCTAssertEqual(editor.map.navigationLines, map.navigationLines)

        editor.setLayout(.braceMap)
        editor.setCompactLogicLayout(true)
        editor.setLayout(.logicLeft)
        XCTAssertFalse(editor.map.compactLogicLayout)
        try editor.flushPendingSave()
        let saved = try XCTUnwrap(store.load(id: map.id))
        XCTAssertFalse(saved.compactLogicLayout)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try ExportService.makeData(map: saved, format: .json).write(to: url)
        let imported = try MapImporter.load(url: url, themeID: "paper", layout: .mindMap)
        XCTAssertFalse(imported.compactLogicLayout)
        XCTAssertEqual(imported.layout, .logicLeft)
        XCTAssertTrue(MindMap.blank(layout: .logicLeft).compactLogicLayout)
    }
}
