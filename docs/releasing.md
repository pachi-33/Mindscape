# Mindscape 发布与升级

自动更新目录为 `https://raw.githubusercontent.com/pachi-33/Mindscape/main/updates/appcast.xml`，更新 ZIP 由 [自有仓库 Releases](https://github.com/pachi-33/Mindscape/releases) 提供。旧客户端要先从该发布页手动安装一次带新更新器的版本。过渡版沿用应用标识及现有文稿库。

## Ad-hoc 预览包

没有 Developer ID 的预发布构建使用仓库里的打包脚本。它读取 `project.yml` 中的预发布版本号和构建号，从配置的 Sparkle 账户读取公钥，并生成通用架构的应用 ZIP、DMG、DMG 校验和与 CLI ZIP。

```sh
SPARKLE_ACCOUNT=mindscape-pachi-33-preview bash scripts/package-preview.sh
```

脚本默认写入 `dist/preview.*/assets`。可将一个空目录作为参数指定输出位置，使用 `PREVIEW_PACKAGES` 指定现有的 SwiftPM 缓存，或用 `MINDSCAPE_UPDATE_PUBLIC_KEY` 提供已核对的公钥。预览版的宿主应用采用 ad-hoc 签名，保留 Sparkle 上游框架与辅助程序的签名。正式版本继续采用下方的 Developer ID 与公证流程。

打包脚本会解压最终 ZIP，并从只读 DMG 复制应用，在临时目录运行已签名的应用可执行文件，验证 Sparkle 加载和独立 SQLite 测试文稿库的读写。此检查无需打开窗口。需要单独复验下载的附件时，运行 `bash scripts/smoke-test-preview.sh /path/to/Mindscape-VERSION.zip`。完成校验后，用预览通道的既有密钥签署最终 ZIP 和更新目录，核对归档长度、签名与公钥后再发布。beta.7 可以跨版本发现 beta.9；遇到启动即退出问题的 beta.8 用户需要手动安装修复版，以恢复应用内更新。

### beta.8 启动故障复盘

beta.8 的 ad-hoc 宿主启用了 hardened runtime。macOS 在加载嵌入的 Sparkle 时要求可接受的团队签名，dyld 在应用读取文稿数据库之前终止了进程。发布时的静态签名、双架构和更新签名校验全部通过，原有 CI 也通过了 Debug 测试。它们都没有执行最终预览包的主程序。

部分 Intel 系统可以启动带有 beta.8 签名配置的宿主。发布检查因此还会读取 arm64 和 x86_64 两个切片的签名标志，任一切片同时启用 ad-hoc 和 hardened runtime 就拒绝该预览包。Intel CI 从 ZIP 和 DMG 取出应用并启动，再用签名有效但缺少运行依赖的临时副本验证动态加载失败也会阻止发布。更新目录的 PR 还会分别在 Apple Silicon 和 Intel 上使用旧版内置公钥验证目录，从条目指定的 GitHub Release 下载 ZIP，验签后运行这份下载件。临时测试库与用户文稿库相互独立。

## 正式发布

发布机需要 Xcode、XcodeGen、Python 3、已登录的 GitHub CLI、Developer ID Application 签名身份和已配置的 `notarytool` 钥匙串配置。用 Sparkle 官方同版本的 `generate_keys --account <专用账户>` 初始化发布签名密钥。将私钥保存在受控签名环境中。后续版本使用同一更新密钥。

1. 在 `project.yml` 提升 `MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION`，并添加对应的 `CHANGELOG.md` 条目。构建号须高于所有已发布构建，面向用户的版本号须高于同通道的前一版。带预发布后缀的版本会进入 beta 通道。
2. 合入并验证 CI 后，从干净的 checkout 运行下列命令。签名脚本将检查本地和远端 `main` 是否匹配。

   ```sh
   RELEASE_COMMIT="$(git rev-parse HEAD)" \
   RELEASE_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
   RELEASE_TEAM='YOURTEAMID' NOTARY_PROFILE='mindscape-notary' \
   SPARKLE_ACCOUNT='mindscape-release' make publish
   ```

3. 脚本会生成通用应用、签名并公证，打包 ZIP 与手动安装用的 DMG。它会在自有仓库上传草稿，下载草稿附件与本地签名包逐字节比较，再发布 Release。只有确认公开地址提供完全相同的文件后，才把已经签名的目录写入 `updates/appcast.xml`。
4. 将生成的目录原样提交并合入 `main`，客户端即可发现新版本。目录包含既有发布条目，稳定版仍能取得正式发布。不得手工编辑签名后的 XML。若公开下载或远端提交检查失败，旧目录仍有效。核对 `dist/release.*` 内生成的签名目录和已发布附件再继续。

普通本地构建可以不带发布公钥。这类构建运行编辑功能，但无法使用正式更新源安装包。用临时密钥验收时，应使用独立的 bundle ID、回环目录和隔离文稿库。正式发布前需在目标签名环境验证公证包能安装以及自动更新。

## 问题版本

先从目录撤下有问题的条目并重新签名，可以停止向尚未升级的用户提供它。已经升级的用户应通过更高版本和构建号的修复包恢复。
