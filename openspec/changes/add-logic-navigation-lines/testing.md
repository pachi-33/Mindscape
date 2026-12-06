# 导航线验收记录

2026-12-06 在 Apple Silicon、macOS 27.2.1、Xcode 27.2 上验收。规格中的 6 项需求、15 个场景均有对应证据，6 项实施任务已完成。使用临时文稿或内存 SQLite 运行专项检查。

| 需求 | 验收结果与复查入口 |
| --- | --- |
| 在逻辑图上连接两个知识单元 | `testCanvasConnectsNodesAndCommitsOnlyTheFinalBend` 向画布发送鼠标与键盘事件，核对重复点起点、完成连接及 Esc 取消。`testCrossBranchNavigationLineTracksReorderedEndpointsThroughJSONImport` 比对建线前后的完整节点列表。左右布局的出线侧通过 `testSameColumnLineAndParallelReturnRouteUseOppositeSides` 核对。 |
| 编辑阅读方向和注释 | 在独立 NSWindow 中加载实际的 SwiftUI 导航线表单，输入中文、操作分段选择器和保存／取消按钮。逐次重开核对同一条线：反向保存「返回概念」，取消修改保留原值，双向保存空注释，再切回正向保存「继续阅读」。几何用例核对三种方向的箭头位置。 |
| 手动调整曲线弧度 | 画布事件用例验证拖动预览不修改文档、松手后只需撤销一次。几何用例验证沿曲线法线拖动后的中点与视口边界。跨分支测试重挂和重排端点，验证节点位置改变后端点 ID 和弧度保持。 |
| 随节点和文档维护导航线 | `testNavigationLinesSurviveReloadAndBranchDeletionUndo`、`testLegacyMapsDecodeWithoutNavigationLines`、`testDuplicatingBranchRemapsOnlyInternalNavigationLines` 及隐藏端点的几何用例覆盖旧文档、折叠、布局切换、SQLite 重开、删除、复制、撤销和重做。 |
| 分享和恢复带导航线的逻辑图 | 检查了左向深色与右向浅色的实际 AppKit 输出，两张 PNG 均为 1201 × 640，两个 PDF 均可提取全部三条中文注释。PNG 像素尺寸、PDF 页边界和注释提取均有断言。跨分支测试通过正式 JSON 导出及导入入口载入新文稿，清空注释、改变方向、保存再读取。超预算图形的 PNG 拒绝与同一图形的 PDF 导出通过回归测试。 |
| 本机 agent 编辑导航线 | 两轮各 31 次 CLI 调用通过临时回环 HTTP 网关及内存数据库，涵盖创建、列表、读取、局部编辑、清空注释、删除、非法端点与弧度，以及实际服务提供的 skill 与 OpenAPI。一轮使用正式 CLI 和本机转发测试夹具，另一轮在描述文件发现处注入测试配置，验证直接鉴权。编辑器用例验证未自动保存的节点、已选节点、视口请求和独立撤销。 |

## 审查中修复的问题

- PR 评审发现从线上按住多选修饰键拖动会误调弧。先在旧实现中用真实鼠标事件复现，再修复事件分派。`testConfiguredMarqueeModifierDragFromNavigationStrokeAddsNodesWithoutBending` 对 Shift 和 ⌘ 分别验证原选区、追加节点、曲线形状和撤销步数。

- CLI 曾把参数拼写错误或缺失的命令当作默认正向连线执行。现于访问网关前拒绝未知选项、缺少的值与多余位置参数。回归命令涵盖 `add` 和 `delete`。
- 三个节点间添加 200 条带注释的平行线，默认 2 倍 PNG 会超过 6 亿像素。现在先判断图片尺寸与像素预算，再分配位图。正常弯线 PNG 和同一超限图的矢量 PDF 均通过回归。经 HTTP 请求超限 PNG 会返回 400 和 image_too_large，不产生文件。

## 验证结果

- 中文环境全量 XCTest 共 202 项通过，零失败；英文环境单独运行画布、几何、导出、网关及 JSON 往返的 9 项测试，零失败。Xcode scheme 为 `Mindscape`，关闭测试并行。
- `openspec validate --all --strict --no-interactive` 通过 15 项，`git diff --check`、本地化字符串及 OpenAPI JSON 语法校验通过。
- 已核对设计中的共享几何、稳定端点 ID、一次拖动一次撤销以及原地同步打开文稿。密集图允许作者调弧避让，多条线仍可能相交。最低支持系统为 macOS 14，本次本机检查使用上述 macOS 27 环境。
