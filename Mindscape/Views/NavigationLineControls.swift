import SwiftUI

struct NavigationLineControls: View {
    let canvas: MindCanvasView
    let editor: MapEditor

    var body: some View {
        @Bindable var tool = canvas.navigationLineTool
        switch tool.placement {
        case .chooseSource:
            placementHint("点击导航线的起点")
        case .chooseTarget:
            placementHint("点击另一个节点作为终点")
        case .idle:
            if let line = editor.map.navigationLines.first(where: { $0.id == tool.selectedID }) {
                HStack(spacing: 10) {
                    Text("拖动曲线调整弧度")
                        .foregroundStyle(.secondary)
                    Divider().frame(height: 15)
                    Button("编辑导航线…") { tool.isEditing = true }
                        .popover(isPresented: $tool.isEditing) {
                            NavigationLineForm(line: line, editor: editor) {
                                tool.isEditing = false
                            }
                            .id(line.id)
                        }
                    Button(role: .destructive) {
                        tool.deleteSelected(in: editor)
                        canvas.needsDisplay = true
                    } label: {
                        Label("删除导航线", systemImage: "trash").labelStyle(.iconOnly)
                    }
                    .help("删除导航线")
                }
                .controlSize(.small)
                .font(.callout)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func placementHint(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Text(text)
            Button("取消") { canvas.dismissNavigationLineTool() }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct NavigationLineForm: View {
    let line: NavigationLine
    let editor: MapEditor
    let close: () -> Void
    @State private var direction: NavigationLineDirection
    @State private var label: String
    @State private var initialLine: NavigationLine
    @FocusState private var labelFocused: Bool

    init(line: NavigationLine, editor: MapEditor, close: @escaping () -> Void) {
        self.line = line
        self.editor = editor
        self.close = close
        _direction = State(initialValue: line.direction)
        _label = State(initialValue: line.label)
        _initialLine = State(initialValue: line)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("编辑导航线").font(.headline)
            if let source = editor.map.node(line.sourceID), let target = editor.map.node(line.targetID) {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("起点", value: NodeMeasurer.displayText(source))
                    LabeledContent("终点", value: NodeMeasurer.displayText(target))
                }
                .lineLimit(1)
                .font(.callout)
            }
            Picker("箭头方向", selection: $direction) {
                Text("正向 →").tag(NavigationLineDirection.forward)
                Text("← 反向").tag(NavigationLineDirection.reverse)
                Text("↔ 双向").tag(NavigationLineDirection.both)
            }
            .pickerStyle(.segmented)
            TextField("导航线注释", text: $label, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .focused($labelFocused)
            HStack {
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button("保存") {
                    if let current = editor.map.navigationLines.first(where: { $0.id == line.id }) {
                        editor.updateNavigationLine(
                            line.id,
                            direction: direction == initialLine.direction ? current.direction : direction,
                            label: label == initialLine.label ? current.label : label
                        )
                    }
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { labelFocused = true }
    }
}
