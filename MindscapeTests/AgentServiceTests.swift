import AppKit
import Foundation
import XCTest
@testable import Mindscape

@MainActor
final class AgentServiceTests: XCTestCase {
    private var directory: URL!
    private var store: DocumentStore!
    private var service: AgentService!
    private var changes: [UUID?] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MindscapeAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try DocumentStore(directory: directory)
        changes = []
        service = AgentService(
            store: store,
            appVersion: "test",
            skillInstaller: nil,
            openAPIData: Data("{}".utf8),
            skillData: Data("# skill".utf8)
        ) { [weak self] id in
            self?.changes.append(id)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testHealth() throws {
        let response = service.handle(request("GET", "/v1/health"))
        XCTAssertEqual(response.status, 200)
        let body = try object(response)
        XCTAssertEqual((body["data"] as? [String: Any])?["status"] as? String, "ok")
    }

    func testOpenAPIIsServed() throws {
        let response = service.handle(request("GET", "/v1/openapi.json"))
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(String(data: response.body, encoding: .utf8), "{}")
    }

    func testPaperThemeIsAdjustedOnCreateAndRejectedOnUpdateInDark() throws {
        let previous = NSApplication.shared.appearance
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        defer { NSApplication.shared.appearance = previous }

        let created = try object(service.handle(request("POST", "/v1/maps", [
            "title": "深色测试",
            "theme": "paper"
        ])))
        let map = try XCTUnwrap(created["data"] as? [String: Any])
        XCTAssertEqual(map["theme"] as? String, "midnight")
        let id = try XCTUnwrap(map["id"] as? String)

        let updated = service.handle(request("PATCH", "/v1/maps/\(id)", ["theme": "paper"]))
        XCTAssertEqual(updated.status, 400)
        XCTAssertTrue(String(data: updated.body, encoding: .utf8)?.contains("当前外观") == true)
    }

    func testFolderLifecycle() throws {
        let created = try object(service.handle(request("POST", "/v1/folders", ["name": "项目"])))
        let folder = created["data"] as? [String: Any]
        let id = try XCTUnwrap(folder?["id"] as? String)

        let list = try object(service.handle(request("GET", "/v1/folders")))
        XCTAssertEqual((list["data"] as? [[String: Any]])?.count, 1)

        let renamed = service.handle(request("PATCH", "/v1/folders/\(id)", ["name": "改名"]))
        XCTAssertEqual(renamed.status, 200)

        let deleted = service.handle(request("DELETE", "/v1/folders/\(id)"))
        XCTAssertEqual(deleted.status, 200)
        let after = try object(service.handle(request("GET", "/v1/folders")))
        XCTAssertEqual((after["data"] as? [[String: Any]])?.count, 0)
    }

    func testMapAndNodeLifecycle() throws {
        let created = try object(service.handle(request("POST", "/v1/maps", ["title": "测试导图"])))
        let map = try XCTUnwrap(created["data"] as? [String: Any])
        let mapID = try XCTUnwrap(map["id"] as? String)
        let rootID = try XCTUnwrap((map["rootIds"] as? [String])?.first)

        let added = try object(service.handle(request(
            "POST", "/v1/maps/\(mapID)/nodes",
            ["parentId": rootID, "text": "子节点", "note": "备注"]
        )))
        let node = try XCTUnwrap(added["data"] as? [String: Any])
        let nodeID = try XCTUnwrap(node["id"] as? String)

        let updated = try object(service.handle(request(
            "PATCH", "/v1/maps/\(mapID)/nodes/\(nodeID)",
            ["text": "改名节点", "color": "#C26A4A"]
        )))
        let updatedNode = try XCTUnwrap(updated["data"] as? [String: Any])
        XCTAssertEqual(updatedNode["text"] as? String, "改名节点")
        XCTAssertEqual(updatedNode["colorHex"] as? String, "#C26A4A")

        let full = try object(service.handle(request("GET", "/v1/maps/\(mapID)")))
        let fullMap = try XCTUnwrap(full["data"] as? [String: Any])
        XCTAssertEqual((fullMap["nodes"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(changes.count, 3, "创建、加节点、改节点各触发一次界面刷新")

        let deleted = service.handle(request("DELETE", "/v1/maps/\(mapID)/nodes/\(nodeID)"))
        XCTAssertEqual(deleted.status, 200)
    }

    func testNavigationLineRoutesPreservePendingNodesAndRemoveDanglingReferences() throws {
        let map = MindMap.blank(layout: .logicRight)
        try store.save(map)
        let editor = MapEditor(map: map, store: store)
        let targetID = try XCTUnwrap(editor.addChild(to: map.rootID))
        XCTAssertNil(try store.load(id: map.id)?.node(targetID))
        let service = AgentService(store: store, flushPendingDocument: { _ in
            try editor.flushPendingSave()
        }, onNavigationLinesChange: { map in
            editor.applySavedNavigationLines(map.navigationLines, updatedAt: map.updatedAt)
        }) { _ in }
        let path = "/v1/maps/\(map.id)/navigation-lines"
        let endpoints: [String: Any] = ["sourceId": map.rootID.uuidString, "targetId": targetID.uuidString]
        let creation = service.handle(request("POST", path, endpoints))
        XCTAssertEqual(creation.status, 201)
        let line = try XCTUnwrap(try object(creation)["data"] as? [String: Any])
        let id = try XCTUnwrap(line["id"] as? String)
        XCTAssertEqual(editor.map.navigationLines.first?.id.uuidString, id)
        XCTAssertEqual(editor.selection, [targetID])
        XCTAssertEqual(line["direction"] as? String, "forward")
        XCTAssertEqual(line["sourceId"] as? String, map.rootID.uuidString)
        XCTAssertEqual(line["targetId"] as? String, targetID.uuidString)
        let item = path + "/" + id
        XCTAssertEqual(service.handle(request("PATCH", item, [
            "direction": "reverse", "label": "再读例子", "bendOffset": -36
        ])).status, 200)
        XCTAssertEqual(service.handle(request("PATCH", item, ["direction": "both"])).status, 200)
        let listed = try XCTUnwrap(try object(service.handle(request("GET", path)))["data"] as? [[String: Any]])
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed.first?["direction"] as? String, "both")
        XCTAssertEqual(listed.first?["label"] as? String, "再读例子")
        XCTAssertEqual(listed.first?["bendOffset"] as? Double, -36)
        let full = try XCTUnwrap(try object(service.handle(request("GET", "/v1/maps/\(map.id)")))["data"] as? [String: Any])
        XCTAssertEqual((full["navigationLines"] as? [[String: Any]])?.first?["id"] as? String, id)

        XCTAssertEqual(service.handle(request("GET", item)).status, 200)
        XCTAssertEqual(service.handle(request("DELETE", item)).status, 200)
        XCTAssertEqual(service.handle(request("GET", item)).status, 404)
        XCTAssertEqual(service.handle(request("POST", path, endpoints)).status, 201)
        let batch = ["operations": [["op": "deleteNode", "nodeId": targetID.uuidString]]]
        XCTAssertEqual(service.handle(request("POST", "/v1/maps/\(map.id)/batch", batch)).status, 200)
        XCTAssertEqual(try store.load(id: map.id)?.navigationLines.count, 0)
    }

    func testNavigationLineCLIRejectsMalformedMutationsBeforeContactingGateway() throws {
        let cli = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("mindscape")
        let badCommands = [
            (["line", "add", "map", "--from", "A", "--to", "B", "--direction"], "缺少"),
            (["line", "add", "map", "--from", "A", "--to", "B", "--diretion", "reverse"], "不支持"),
            (["line", "add", "map", "extra", "--from", "A", "--to", "B"], "位置参数"),
            (["line", "delete", "map", "line", "--label", "text"], "不支持")
        ]
        for (arguments, message) in badCommands {
            let process = Process()
            process.executableURL = cli
            process.arguments = ["--no-launch", "--gateway", "/dev/null"] + arguments
            let errors = Pipe()
            process.standardError = errors
            try process.run()
            process.waitUntilExit()
            XCTAssertNotEqual(process.terminationStatus, 0)
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(message), arguments.joined(separator: " "))
        }
    }

    func testNavigationLineFailuresPreserveStoredMap() throws {
        var map = MindMap.blank(layout: .logicLeft)
        let child = MindNode(parentID: map.rootID, text: "例子", order: 0)
        map.nodes.append(child)
        try store.save(map)
        let path = "/v1/maps/\(map.id)/navigation-lines"
        let source = map.rootID.uuidString
        let target = child.id.uuidString
        XCTAssertEqual(service.handle(request("POST", path, ["sourceId": source, "targetId": source])).status, 400)
        XCTAssertEqual(service.handle(request("POST", path, ["sourceId": source, "targetId": UUID().uuidString])).status, 404)
        XCTAssertEqual(service.handle(request("POST", path, ["sourceId": source, "targetId": target, "direction": "up"])).status, 400)
        XCTAssertEqual(service.handle(request("POST", path, ["sourceId": source, "targetId": target, "bendOffset": 5000])).status, 400)
        XCTAssertEqual(try store.load(id: map.id)?.navigationLines.count, 0)
        XCTAssertEqual(service.handle(request("PATCH", "/v1/maps/\(map.id)", ["layout": "mindMap"])).status, 200)
        XCTAssertEqual(service.handle(request("POST", path, ["sourceId": source, "targetId": target])).status, 400)
        XCTAssertEqual(try store.load(id: map.id)?.navigationLines.count, 0)
    }

    func testDeleteLastNodeIsRejected() throws {
        let created = try object(service.handle(request("POST", "/v1/maps", ["title": "只有一个节点"])))
        let map = try XCTUnwrap(created["data"] as? [String: Any])
        let mapID = try XCTUnwrap(map["id"] as? String)
        let rootID = try XCTUnwrap((map["rootIds"] as? [String])?.first)

        let response = service.handle(request("DELETE", "/v1/maps/\(mapID)/nodes/\(rootID)"))
        XCTAssertEqual(response.status, 409)
    }

    func testMoveRejectsCycle() throws {
        let created = try object(service.handle(request("POST", "/v1/maps", ["title": "循环测试"])))
        let map = try XCTUnwrap(created["data"] as? [String: Any])
        let mapID = try XCTUnwrap(map["id"] as? String)
        let rootID = try XCTUnwrap((map["rootIds"] as? [String])?.first)

        let child = try object(service.handle(request(
            "POST", "/v1/maps/\(mapID)/nodes", ["parentId": rootID, "text": "子节点"]
        )))
        let childID = try XCTUnwrap((child["data"] as? [String: Any])?["id"] as? String)

        let response = service.handle(request(
            "POST", "/v1/maps/\(mapID)/nodes/\(rootID)/move", ["parentId": childID]
        ))
        XCTAssertEqual(response.status, 409)
    }

    func testBatchAndExport() throws {
        let created = try object(service.handle(request("POST", "/v1/maps", ["title": "批量"])))
        let map = try XCTUnwrap(created["data"] as? [String: Any])
        let mapID = try XCTUnwrap(map["id"] as? String)
        let rootID = try XCTUnwrap((map["rootIds"] as? [String])?.first)

        let start = Date()
        for offset in stride(from: 0, to: 1000, by: 500) {
            let operations = (offset..<(offset + 500)).map { index -> [String: Any] in
                ["op": "addNode", "parentId": rootID, "text": "节点 \(index)"]
            }
            let batched = service.handle(request("POST", "/v1/maps/\(mapID)/batch", ["operations": operations]))
            XCTAssertEqual(batched.status, 200)
        }
        // 共享 CI 运行器的磁盘和 CPU 速度波动较大，本机保留更严格的性能目标。
        let timeLimit: TimeInterval = ProcessInfo.processInfo.environment["CI"] == "true" ? 10 : 2
        XCTAssertLessThan(Date().timeIntervalSince(start), timeLimit, "1000 个节点应在 \(timeLimit) 秒内完成")

        let body = try object(service.handle(request("GET", "/v1/maps/\(mapID)")))
        let batchData = body["data"] as? [String: Any]
        XCTAssertEqual((batchData?["nodes"] as? [[String: Any]])?.count, 1001)

        let path = "/tmp/mindscape-agent-\(UUID().uuidString).md"
        let exported = service.handle(request(
            "POST", "/v1/maps/\(mapID)/export", ["format": "markdown", "path": path]
        ))
        XCTAssertEqual(exported.status, 200)
        let markdown = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(markdown.contains("# 批量"))
        XCTAssertTrue(markdown.contains("节点 999"))
        try? FileManager.default.removeItem(atPath: path)
    }

    func testOversizedNavigationPNGReturnsImageTooLargeWithoutWritingAFile() throws {
        var map = MindMap.blank(layout: .logicRight)
        let first = MindNode(parentID: map.rootID, text: "概念", order: 0)
        let second = MindNode(parentID: map.rootID, text: "例子", order: 1)
        map.nodes += [first, second]
        for _ in 0..<100 {
            map.navigationLines.append(NavigationLine(sourceID: map.rootID, targetID: first.id))
            map.navigationLines.append(NavigationLine(sourceID: first.id, targetID: second.id))
        }
        try store.save(map)
        let path = "/tmp/mindscape-navigation-\(UUID().uuidString).png"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let response = service.handle(request("POST", "/v1/maps/\(map.id)/export", [
            "format": "png", "path": path, "scale": 3
        ]))
        XCTAssertEqual(response.status, 400)
        let envelope = try object(response)
        XCTAssertEqual((envelope["error"] as? [String: String])?["code"], "image_too_large")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testExportOutsideAllowedRootsIsForbidden() throws {
        let created = try object(service.handle(request("POST", "/v1/maps", ["title": "越界"])))
        let mapID = try XCTUnwrap((created["data"] as? [String: Any])?["id"] as? String)
        let response = service.handle(request(
            "POST", "/v1/maps/\(mapID)/export", ["format": "markdown", "path": "/etc/evil.md"]
        ))
        XCTAssertEqual(response.status, 403)
    }

    func testInvalidUUIDReturnsBadRequest() throws {
        let response = service.handle(request("GET", "/v1/maps/nope"))
        XCTAssertEqual(response.status, 400)
    }

    private func request(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> AgentHTTPRequest {
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        return AgentHTTPRequest(
            method: method,
            path: path,
            query: [:],
            headers: [:],
            body: data
        )
    }

    private func object(_ response: AgentHTTPResponse) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }
}
