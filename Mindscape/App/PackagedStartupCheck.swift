import AppKit

/// Exercises the shipped executable, native drawing and database before creating any SwiftUI scenes.
@MainActor
enum PackagedStartupCheck {
    enum Failure: Error { case activationPolicy, fixture, geometry, rendering }

    static func run() throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited && !app.setActivationPolicy(.prohibited) {
            throw Failure.activationPolicy
        }

        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("Mindscape-QA-\(UUID())", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }

        let root = MindNode(text: "Start")
        let first = MindNode(parentID: root.id, text: "First")
        let next = MindNode(parentID: root.id, text: "Next", order: 1)
        let line = NavigationLine(sourceID: first.id, targetID: next.id, label: "Read next")
        let fixture = MindMap(title: "Packaged startup check", nodes: [root, first, next],
                              layout: .logicRight, navigationLines: [line])
        try DocumentStore(directory: directory).save(fixture)
        let reopenedStore = try DocumentStore(directory: directory)
        guard let reopened = try reopenedStore.load(id: fixture.id), reopened == fixture else {
            throw Failure.fixture
        }
        let editor = MapEditor(map: reopened, store: reopenedStore)
        let layout = LayoutEngine.layout(editor.map)
        guard layout.frames.count == 3, NavigationLineGeometry.lines(in: editor.map, frames: layout.frames).count == 1 else {
            throw Failure.geometry
        }
        let pdf = try ExportService.makeData(map: editor.map, layout: layout, format: .pdf)
        guard pdf.starts(with: Data("%PDF-".utf8)), !app.windows.contains(where: \.isVisible) else {
            throw Failure.rendering
        }
    }
}
