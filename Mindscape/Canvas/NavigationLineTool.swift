import AppKit
import Observation

/// Transient canvas interactions. Only a completed connection or bend enters undo history.
@MainActor @Observable
final class NavigationLineTool {
    enum Placement: Equatable {
        case idle, chooseSource, chooseTarget(UUID)
    }

    private(set) var placement: Placement = .idle
    private(set) var selectedID: UUID?
    var isEditing = false
    private var connectionPreview: NavigationLine?
    private var bendDrag: (geometry: NavigationLineGeometry, start: CGPoint)?
    private var previewBend: Double?

    var isBending: Bool { bendDrag != nil }
    var highlightedID: UUID? { connectionPreview?.id ?? selectedID }

    func reset() {
        placement = .idle
        selectedID = nil
        isEditing = false
        connectionPreview = nil
        bendDrag = nil
        previewBend = nil
    }

    func start(from source: UUID?, editor: MapEditor) {
        guard editor.map.supportsNavigationLines else { return }
        reset()
        editor.clearSelection()
        placement = source.map { .chooseTarget($0) } ?? .chooseSource
    }

    func pick(_ node: UUID?, editor: MapEditor) {
        guard let node else { return }
        switch placement {
        case .idle: break
        case .chooseSource:
            placement = .chooseTarget(node)
        case .chooseTarget(let source):
            guard let id = editor.addNavigationLine(from: source, to: node) else { return }
            reset()
            selectedID = id
        }
    }

    func hover(_ node: UUID?) {
        guard case .chooseTarget(let source) = placement, let node, node != source else {
            connectionPreview = nil
            return
        }
        if connectionPreview?.targetID != node {
            connectionPreview = NavigationLine(sourceID: source, targetID: node)
        }
    }

    func hit(at point: CGPoint, map: MindMap, frames: [UUID: CGRect], zoom: CGFloat) -> NavigationLineGeometry? {
        let tolerance = 6 / zoom
        let shapes = NavigationLineGeometry.lines(in: map, frames: frames).reversed()
        return shapes.first {
            ($0.line.id == selectedID && $0.containsHandle(point, tolerance: tolerance))
                || $0.labelBounds.contains(point)
        } ?? shapes.first { $0.contains(point, tolerance: tolerance) }
    }

    func select(_ geometry: NavigationLineGeometry, at point: CGPoint, editor: MapEditor, edit: Bool) {
        reset()
        editor.clearSelection()
        selectedID = geometry.line.id
        if edit {
            isEditing = true
        } else {
            bendDrag = (geometry, point)
        }
    }

    func drag(to point: CGPoint, zoom: CGFloat) {
        guard let bendDrag else { return }
        let delta = CGSize(width: point.x - bendDrag.start.x, height: point.y - bendDrag.start.y)
        guard previewBend != nil || hypot(delta.width, delta.height) * zoom >= 3 else { return }
        previewBend = bendDrag.geometry.bendOffset(after: delta)
    }

    func finishDrag(at point: CGPoint, zoom: CGFloat, editor: MapEditor) {
        drag(to: point, zoom: zoom)
        if let bendDrag, let previewBend {
            editor.setNavigationLineBend(bendDrag.geometry.line.id, bendOffset: previewBend)
        }
        bendDrag = nil
        previewBend = nil
    }

    func preview(of map: MindMap) -> MindMap {
        var map = map
        if let connectionPreview {
            map.navigationLines.append(connectionPreview)
        } else if let id = selectedID, let previewBend,
                  let index = map.navigationLines.firstIndex(where: { $0.id == id }) {
            map.navigationLines[index].bendOffset = previewBend
        }
        return map
    }

    func reconcile(editor: MapEditor, frames: [UUID: CGRect], readOnly: Bool) {
        guard placement != .idle || selectedID != nil else { return }
        if !editor.map.supportsNavigationLines || readOnly || !editor.selection.isEmpty {
            reset()
        } else if case .chooseTarget(let id) = placement, frames[id] == nil {
            reset()
        } else if let id = selectedID {
            let line = editor.map.navigationLines.first { $0.id == id }
            if line.map({ frames[$0.sourceID] != nil && frames[$0.targetID] != nil }) != true {
                reset()
            }
        }
    }

    func deleteSelected(in editor: MapEditor) {
        if let selectedID { editor.deleteNavigationLine(selectedID) }
        reset()
    }
}
