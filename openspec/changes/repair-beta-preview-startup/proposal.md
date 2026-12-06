# Proposal

## Why

0.8.0-beta.8 的更新 ZIP 和 DMG 通过了静态签名校验，但应用启动时 dyld 拒绝加载 Sparkle，用户无法进入文稿库。修复版需要验证交付给用户的应用能够启动，并延续旧版的更新信任和文稿库配置。

## What Changes

- 为 ad-hoc 预览版提供独立打包入口，保留 Sparkle 框架及安装辅助程序的上游签名。
- 分别从最终 ZIP 和 DMG 取出应用，直接运行原生可执行文件，在隔离环境验收启动、SQLite 读写和渲染。
- 使用更高版本及构建号发布修复包。可启动的旧版通过既有签名更新通道升级，启动失败的 beta.8 可手动安装修复包并打开原有文稿。

## Capabilities

### New Capabilities

无。

### Modified Capabilities

- `application-updates` 增加 ad-hoc 预览发布件的启动验收与更新后的旧库连续性要求。

## Impact

涉及预览打包脚本、应用的无窗口验收入口和发布说明。沿用现有应用标识、Sparkle 公钥、已配置的数据目录及 SQLite 文稿格式。
