import AppKit
import PDFKit
import XCTest
@testable import Mindscape

@MainActor
final class NavigationLineGeometryTests: XCTestCase {
    private let root = MindNode(text: "Root")

    private func makeMap() -> MindMap {
        let first = MindNode(parentID: root.id, text: "First")
        let second = MindNode(parentID: root.id, text: "Second", order: 1)
        return MindMap(nodes: [root, first, second], layout: .logicRight,
                       navigationLines: [NavigationLine(sourceID: first.id, targetID: second.id, label: "Read next")])
    }

    func testSameColumnLineAndParallelReturnRouteUseOppositeSides() throws {
        var map = makeMap()
        let line = map.navigationLines[0]
        map.navigationLines.append(NavigationLine(sourceID: line.targetID, targetID: line.sourceID))
        for layout in [MapLayout.logicRight, .logicLeft] {
            map.layout = layout
            let result = LayoutEngine.layout(map)
            let paths = NavigationLineGeometry.lines(in: map, frames: result.frames)
            XCTAssertEqual(paths.count, 2)
            let first = try XCTUnwrap(paths.first)
            let second = try XCTUnwrap(paths.last)
            let source = try XCTUnwrap(result.frames[line.sourceID])
            XCTAssertTrue(layout == .logicRight ? first.midpoint.x > source.maxX : first.midpoint.x < source.minX)
            XCTAssertTrue(layout == .logicRight ? second.midpoint.x < source.minX : second.midpoint.x > source.maxX)
            XCTAssertTrue(first.contains(first.midpoint, tolerance: 2))
            XCTAssertTrue(first.containsHandle(first.handleCenter, tolerance: 2))
            XCTAssertTrue(second.contains(second.midpoint, tolerance: 2))
            XCTAssertFalse(first.contains(second.midpoint, tolerance: 2))
            XCTAssertTrue(result.bounds.contains(first.bounds))
        }
    }

    func testBendDragMovesMidpointByProjectedDistanceAndUpdatesFit() throws {
        var map = makeMap()
        let initial = LayoutEngine.layout(map)
        let curve = try XCTUnwrap(NavigationLineGeometry.lines(in: map, frames: initial.frames).first)
        let delta = CGSize(width: 300, height: 27)
        map.navigationLines[0].bendOffset = curve.bendOffset(after: delta)
        let after = LayoutEngine.layout(map)
        let bent = try XCTUnwrap(NavigationLineGeometry.lines(in: map, frames: after.frames).first)
        let projected = delta.width * curve.bendNormal.dx + delta.height * curve.bendNormal.dy
        XCTAssertEqual(bent.midpoint.x, curve.midpoint.x + projected * curve.bendNormal.dx, accuracy: 0.001)
        XCTAssertEqual(bent.midpoint.y, curve.midpoint.y + projected * curve.bendNormal.dy, accuracy: 0.001)
        XCTAssertEqual(after.frames, initial.frames)
        XCTAssertTrue(after.bounds.contains(bent.bounds))
        XCTAssertGreaterThan(after.bounds.width, initial.bounds.width)
        let pdf = try ExportService.makeData(map: map, format: .pdf)
        let page = try XCTUnwrap(PDFDocument(data: pdf)?.page(at: 0))
        XCTAssertTrue(page.string?.contains("Read next") == true)
        XCTAssertGreaterThanOrEqual(page.bounds(for: .mediaBox).width + 1, after.bounds.width)
    }

    func testArrowheadsFollowDirectionAndHiddenEndpointsProduceNoGeometry() throws {
        var map = makeMap()
        let line = map.navigationLines[0]
        let frames = LayoutEngine.layout(map).frames
        let source = try XCTUnwrap(frames[line.sourceID])
        let target = try XCTUnwrap(frames[line.targetID])
        for direction in NavigationLineDirection.allCases {
            map.navigationLines[0].direction = direction
            let geometry = try XCTUnwrap(NavigationLineGeometry.lines(in: map, frames: frames).first)
            let heads = geometry.arrowheads.boundingBoxOfPath
            XCTAssertEqual(heads.intersects(source.insetBy(dx: -1, dy: -1)), direction != .forward)
            XCTAssertEqual(heads.intersects(target.insetBy(dx: -1, dy: -1)), direction != .reverse)
        }
        map.nodes[0].collapsed = true
        XCTAssertTrue(NavigationLineGeometry.lines(in: map, frames: LayoutEngine.layout(map).frames).isEmpty)
        map.layout = .mindMap
        XCTAssertTrue(NavigationLineGeometry.lines(in: map, frames: frames).isEmpty)
    }

    func testNavigationPNGIncludesBendAndRejectsExcessiveRasterAllocation() throws {
        var map = makeMap()
        map.navigationLines[0].bendOffset = -320
        let visible = LayoutEngine.layout(map)
        let image = try XCTUnwrap(NSBitmapImageRep(data: ExportService.makeData(map: map, format: .png, scale: 2)))
        XCTAssertEqual(image.pixelsWide, Int(ceil(max(420, visible.bounds.width) * 2)))
        XCTAssertEqual(image.pixelsHigh, Int(ceil(max(320, visible.bounds.height) * 2)))

        let first = map.nodes[1], second = map.nodes[2]
        for _ in 0..<100 {
            map.navigationLines.append(NavigationLine(sourceID: root.id, targetID: first.id, label: "Read this alternative"))
            map.navigationLines.append(NavigationLine(sourceID: first.id, targetID: second.id, label: "Read this comparison"))
        }
        XCTAssertThrowsError(try ExportService.makeData(map: map, format: .png, scale: 2)) { error in
            guard case ExportError.navigationImageTooLarge = error else { return XCTFail("Unexpected error: \(error)") }
        }
        let pdf = try ExportService.makeData(map: map, format: .pdf)
        XCTAssertEqual(PDFDocument(data: pdf)?.pageCount, 1)
    }

    func testStrokeHitToleranceUsesScreenPointsInBothLogicLayouts() throws {
        var map = makeMap()
        map.navigationLines[0].label = ""
        let line = map.navigationLines[0]
        let frames = [line.sourceID: CGRect(x: 0, y: 0, width: 80, height: 32),
                      line.targetID: CGRect(x: 0, y: 120, width: 80, height: 32)]
        let tool = NavigationLineTool()
        for style in [MapLayout.logicLeft, .logicRight] {
            map.layout = style
            let shape = try XCTUnwrap(NavigationLineGeometry.lines(in: map, frames: frames).first)
            let side: CGFloat = style == .logicLeft ? -1 : 1
            for zoom in [CanvasCamera.minZoom, 1, CanvasCamera.maxZoom] {
                let near = CGPoint(x: shape.midpoint.x + side * 5 / zoom, y: shape.midpoint.y)
                let far = CGPoint(x: shape.midpoint.x + side * 8 / zoom, y: shape.midpoint.y)
                XCTAssertEqual(tool.hit(at: near, map: map, frames: frames, zoom: zoom)?.line.id, line.id)
                XCTAssertNil(tool.hit(at: far, map: map, frames: frames, zoom: zoom))
            }
        }
    }
}
