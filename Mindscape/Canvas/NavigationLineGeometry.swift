import AppKit

/// World-space geometry shared by the canvas, hit testing, zoom-to-fit, and export.
struct NavigationLineGeometry {
    let line: NavigationLine
    let curve: CGPath
    let arrowheads: CGPath
    let midpoint: CGPoint
    let bendNormal: CGVector
    private let automaticNormal: CGVector
    let labelBounds: CGRect
    let bounds: CGRect

    private static let labelFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let textOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]

    var handleCenter: CGPoint {
        labelBounds.isNull ? midpoint : CGPoint(x: midpoint.x, y: labelBounds.maxY + 5)
    }

    static func lines(in map: MindMap, frames: [UUID: CGRect]) -> [Self] {
        guard map.supportsNavigationLines, !map.navigationLines.isEmpty else { return [] }
        var lanes: [Set<UUID>: (count: Int, firstNormal: CGVector)] = [:]
        return map.navigationLines.compactMap { line in
            guard line.sourceID != line.targetID,
                  let source = frames[line.sourceID], let target = frames[line.targetID] else { return nil }
            let pair: Set<UUID> = [line.sourceID, line.targetID]
            let previous = lanes[pair]
            let lane = previous?.count ?? 0
            let geometry = Self(line: line, source: source, target: target, lane: lane,
                                firstNormal: previous?.firstNormal, layout: map.layout, nodeFrames: frames.values)
            lanes[pair] = (lane + 1, previous?.firstNormal ?? geometry.automaticNormal)
            return geometry
        }
    }

    private init(line: NavigationLine, source: CGRect, target: CGRect, lane: Int, firstNormal: CGVector?, layout: MapLayout,
                 nodeFrames: Dictionary<UUID, CGRect>.Values) {
        self.line = line
        let from = CGPoint(x: source.midX, y: source.midY)
        let to = CGPoint(x: target.midX, y: target.midY)
        let dx = to.x - from.x
        let dy = to.y - from.y
        let distance = hypot(dx, dy)
        let normal = distance > 0.001 ? CGVector(dx: -dy / distance, dy: dx / distance) : CGVector(dx: 0, dy: -1)
        bendNormal = normal

        // Start from the open space between the two node borders. This also
        // works when a long title makes one endpoint much wider than the other.
        let straightStart = Self.border(of: source, toward: to)
        let straightEnd = Self.border(of: target, toward: from)
        let center = CGPoint(x: (straightStart.x + straightEnd.x) / 2, y: (straightStart.y + straightEnd.y) / 2)
        let labelSize = Self.labelSize(line.label)
        let nodeClearance = max(source.width, target.width) * abs(normal.dx) / 2 +
            max(source.height, target.height) * abs(normal.dy) / 2
        let labelClearance = (labelSize.width * abs(normal.dx) + labelSize.height * abs(normal.dy)) / 2
        let firstSide: CGFloat
        if let firstNormal {
            firstSide = firstNormal.dx * normal.dx + firstNormal.dy * normal.dy
        } else if abs(normal.dx) > abs(normal.dy) {
            firstSide = layout == .logicRight ? normal.dx : -normal.dx
        } else {
            firstSide = -normal.dy
        }
        let side: CGFloat = (firstSide >= 0) == lane.isMultiple(of: 2) ? 1 : -1
        let baseBend = nodeClearance + labelClearance + min(64, 16 + distance * 0.08) +
            CGFloat(lane / 2) * max(42, 2 * labelClearance + 12)
        // Give the label room among nearby topics. Keep this automatic offset
        // independent of the user's drag so the bend handle stays under the mouse.
        var automaticBend = side * baseBend
        search: for extra: CGFloat in [0, 18, 42, 76, 124, 186] {
            for candidateSide in lane == 0 ? [side, -side] : [side] {
                let candidate = candidateSide * (baseBend + extra)
                let region = CGRect(x: center.x + candidate * normal.dx - labelSize.width / 2,
                                    y: center.y + candidate * normal.dy - labelSize.height / 2,
                                    width: labelSize.width, height: labelSize.height).insetBy(dx: -5, dy: -5)
                if !nodeFrames.contains(where: { $0.intersects(region) }) {
                    automaticBend = candidate
                    break search
                }
            }
        }
        automaticNormal = CGVector(dx: normal.dx * (automaticBend >= 0 ? 1 : -1),
                                   dy: normal.dy * (automaticBend >= 0 ? 1 : -1))
        let bend = automaticBend + CGFloat(NavigationLine.clampedBendOffset(line.bendOffset))
        midpoint = CGPoint(x: center.x + bend * normal.dx, y: center.y + bend * normal.dy)

        let guide = CGPoint(x: center.x + 2 * bend * normal.dx, y: center.y + 2 * bend * normal.dy)
        let start = Self.border(of: source, toward: guide)
        let end = Self.border(of: target, toward: guide)
        // A quadratic Bézier passes through its midpoint at t=0.5 when its
        // control is 2M − (A+B)/2. Dragging M tracks the cursor normal exactly.
        let control = CGPoint(x: 2 * midpoint.x - (start.x + end.x) / 2,
                              y: 2 * midpoint.y - (start.y + end.y) / 2)
        let path = CGMutablePath()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        curve = path
        let arrows = CGMutablePath()
        if line.direction != .forward { Self.addArrow(to: arrows, tip: start, from: control) }
        if line.direction != .reverse { Self.addArrow(to: arrows, tip: end, from: control) }
        arrowheads = arrows
        labelBounds = labelSize == .zero ? .null : CGRect(
            x: midpoint.x - labelSize.width / 2, y: midpoint.y - labelSize.height / 2,
            width: labelSize.width, height: labelSize.height
        )
        bounds = path.boundingBoxOfPath.union(arrows.boundingBoxOfPath).union(labelBounds).insetBy(dx: -4, dy: -4)
    }

    private static func border(of rect: CGRect, toward point: CGPoint) -> CGPoint {
        let dx = point.x - rect.midX, dy = point.y - rect.midY
        let scaleX = dx == 0 ? CGFloat.infinity : rect.width / (2 * abs(dx))
        let scaleY = dy == 0 ? CGFloat.infinity : rect.height / (2 * abs(dy))
        let scale = min(scaleX, scaleY)
        guard scale.isFinite else { return CGPoint(x: rect.midX, y: rect.minY) }
        // Keep arrow tips on a flat edge of the rounded node.
        let inset = min(12, min(rect.width, rect.height) / 3)
        var x = rect.midX + dx * scale, y = rect.midY + dy * scale
        if scaleX < scaleY {
            y = min(max(y, rect.minY + inset), rect.maxY - inset)
        } else {
            x = min(max(x, rect.minX + inset), rect.maxX - inset)
        }
        return CGPoint(x: x, y: y)
    }

    private static func addArrow(to path: CGMutablePath, tip: CGPoint, from control: CGPoint) {
        let dx = tip.x - control.x, dy = tip.y - control.y
        let length = hypot(dx, dy)
        guard length > 0.001 else { return }
        let ux = dx / length, uy = dy / length
        let back = CGPoint(x: tip.x - ux * 10, y: tip.y - uy * 10)
        path.move(to: tip)
        path.addLine(to: CGPoint(x: back.x - uy * 4.5, y: back.y + ux * 4.5))
        path.addLine(to: CGPoint(x: back.x + uy * 4.5, y: back.y - ux * 4.5))
        path.closeSubpath()
    }

    private static func labelSize(_ text: String) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: 180, height: 60), options: textOptions,
            attributes: [.font: labelFont]
        )
        return CGSize(width: ceil(min(180, measured.width)) + 12, height: ceil(min(60, measured.height)) + 6)
    }

    func bendOffset(after translation: CGSize) -> Double {
        NavigationLine.clampedBendOffset(line.bendOffset + Double(translation.width * bendNormal.dx + translation.height * bendNormal.dy))
    }

    func containsHandle(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        hypot(point.x - handleCenter.x, point.y - handleCenter.y) <= max(5, tolerance)
    }

    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        guard bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return false }
        if labelBounds.contains(point) || arrowheads.contains(point) { return true }
        return curve.copy(strokingWithWidth: max(3, tolerance * 2), lineCap: .round, lineJoin: .round,
                          miterLimit: 1).contains(point)
    }

    func drawCurve(in context: CGContext, theme: MapTheme, selected: Bool, alpha: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(alpha)
        context.setLineCap(.round)
        if selected {
            context.setStrokeColor(theme.accent.withAlphaComponent(0.22).cgColor)
            context.setLineWidth(7)
            context.addPath(curve)
            context.strokePath()
        }
        context.setStrokeColor(theme.accent.cgColor)
        context.setLineWidth(selected ? 2.5 : 1.8)
        context.addPath(curve)
        context.strokePath()
        context.setFillColor(theme.accent.cgColor)
        context.addPath(arrowheads)
        context.fillPath()
    }

    func drawLabel(in context: CGContext, theme: MapTheme, selected: Bool, alpha: CGFloat) {
        guard !labelBounds.isNull || selected else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(alpha)
        if !labelBounds.isNull {
            let background = NSBezierPath(roundedRect: labelBounds, xRadius: 6, yRadius: 6)
            theme.background.setFill()
            background.fill()
            theme.accent.withAlphaComponent(selected ? 0.8 : 0.45).setStroke()
            background.lineWidth = 1
            background.stroke()
            (line.label as NSString).draw(with: labelBounds.insetBy(dx: 6, dy: 3),
                                         options: Self.textOptions,
                                         attributes: [.font: Self.labelFont, .foregroundColor: theme.nodeText])
        }
        if selected {
            let handle = CGRect(x: handleCenter.x - 4, y: handleCenter.y - 4, width: 8, height: 8)
            context.setFillColor(theme.background.cgColor)
            context.fillEllipse(in: handle)
            context.setStrokeColor(theme.accent.cgColor)
            context.setLineWidth(1.8)
            context.strokeEllipse(in: handle)
        }
    }
}
