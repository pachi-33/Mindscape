# Proposal

## Why

逻辑图的父子连线能表达知识的层级，却难以指明读者理解一个概念后应该先看哪个例子、再回顾哪个前提。作者需要在任意两个知识单元之间补充带方向和解释的阅读提示。

## What Changes

- 在左向、右向逻辑图内创建「导航线」。作者点选起点和终点，得到一条贴合节点边缘的贝塞尔曲线。
- 作者可以拖动调整弧度、编辑注释、选择正向、反向或双向箭头，并撤销修改。
- 导航线随文档保存。图形导出显示阅读路径，Mindscape JSON 支持后续编辑。
- 本机 agent 可通过已鉴权的网关和配套 skill 按节点 ID 创建导航线，读取、修改或删除已建的线。

## Capabilities

### New Capabilities

- `logic-navigation-lines` 描述逻辑图内可编辑的阅读指引，包括画布交互、持久化、导出与 agent 接入。

### Modified Capabilities

## Impact

涉及树形导图模型、AppKit 画布、SwiftUI 编辑控件、导出绘制、本机网关、CLI 和应用内置 skill。沿用 SQLite 文档 JSON、撤销栈和现有认证机制。首版由作者或 agent 决定阅读路径，自动推荐阅读顺序与演示播放另行设计。
