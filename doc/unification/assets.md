# Sweepkg 统一工程的来源与复用清单

审计日期为 2026-12-29。旧名称、目录、仓库地址和发行包均按当时的来源保留。当前源码入口与名称见[项目首页](../../README.md)，当前源码与素材许可边界见 [NOTICE](../../NOTICE)。以下是开发起点，分支上的新能力单独验收。没有下载发行包，也没有读取历史扫描数据库。

## 已发布基线

- 本地 `~/workspace/SweepPkg` 的 `main`、本地 `origin/main` 与 GitHub main 均为 `fc32761a31484e0d85b503097b80e40d4b569a6e`，工作区干净。标签 `v0.4.0` 指向 `fc318b3366042fcbc66a10546f98e70b5c72f984`，到 HEAD 只变更了 `packaging/homebrew/sweep-pkg.rb`。
- [GitHub Release](https://github.com/JadeSnow7/SweepPkg/releases/tag/v0.4.0) 正式发布于 2026-12-29 13:36:45 UTC。GitHub 资产元数据、[Tap 配方](https://github.com/JadeSnow7/homebrew-tap/blob/main/sweep-pkg.rb)、仓库内配方与本机已安装配方中的两个 SHA-256 摘要一致。未重新下载计算。
- Apple Silicon 的发布包摘要为 `05084ff94a96e8cfecf4c387264880689b9ed28da6456f75f8d0871044f8fbd5`。Linux x86_64 为 `6916506e5374401fb45f5da17ece449bdbb7a331dc2e08d8edbaed79449ee693`。
- 本机 `/opt/homebrew/bin/sweep-pkg` 链接到 `../Cellar/sweep-pkg/0.4.0/bin/sweep-pkg`，运行 `--version` 输出 `0.4.0`。安装入口仍为 `brew install jadesnow7/tap/sweep-pkg`。独立开发树为 `~/workspace/SweepPkg-unified`，分支 `refactor/unify-core-cli-macos`。
- SwiftPM 根包使用 Swift 6.0 的清单和语言模式，macOS 最低版本为 13。唯一外部依赖 swift-argument-parser 锁定在 1.8.2，提交 `6a52f3251125d74daf04fcbd5e6f08a75d074382`。基线使用现有本机缓存构建。

## SwiftSweep 原件

`~/workspace/SwiftSweep` 的分支为 `codex/macos26-desktop`，HEAD 和 v1.7.6 为 `ab62275f30aa95fa2f7c2f591382cc61aacb02d4`。浅克隆中所有本地引用合计只有一个可见提交。这里记录可核实的文件版本，最初引入日期未知。查过所有本地引用的历史路径，以及源码、文档、项目配置、图标和测试目录。

7 个已追踪文件有未提交修改，包括 `Package.swift`、`README.md`、`Resources/Info.plist`、`Sources/SwiftSweepUI/SwiftSweepApp.swift`、`SwiftSweepDevID.xcodeproj/project.pbxproj`、同一工程的 `xcshareddata/xcschemes/SwiftSweepApp.xcscheme`、`project.yml`。另有 9 个新文件，以下摘要前缀用于区分工作副本与提交版本。

| 未跟踪文件，相对 SwiftSweep | SHA-256 前 12 位 | 可复用部分 |
| --- | --- | --- |
| Sources/SwiftSweepUI/DesktopRootView.swift | f60a0b34eb61 | 三页导航、警示与检查器 |
| Sources/SwiftSweepUI/DesktopModel.swift | fbe4522e138f | 示例、选择和复核交互。迁移时移出扫描、风险归类和废纸篓操作 |
| Sources/SwiftSweepUI/OverviewView.swift | d3736d05714b | 容量分段条、概览和跳转 |
| Sources/SwiftSweepUI/SpaceView.swift | 370b590763ba | 按字节递归切分，青色、靛色和灰色区分风险，双击下钻 |
| Sources/SwiftSweepUI/SpaceBrowser.swift | 552d9b6d3636 | 路径身份、父级与安全级别复核思路。Darwin 依赖不进入通用视图数据 |
| Sources/SwiftSweepUI/ProjectSpace.swift | 50c445285229 | 旧项目归组参考。以共享项目报告取代重复归类 |
| Sources/SwiftSweepUI/ProjectSpaceView.swift | 489a86b703c4 | 项目列表、项目选择、原因和检查器 |
| Sources/SwiftSweepUI/PackageBrowserView.swift | bb4c04a91185 | 搜索、安装实例表与依赖关系，保留同名不同环境 |
| Tests/SwiftSweepTests/DesktopModelTests.swift | 5c4de59803e7 | 示例、扫描、浏览、身份变化、低风险限制的回归用例 |

工作副本清单采用 Swift 5.9、macOS 26，已用相对路径 `../SweepPkg` 引入 SweepPkgCore。旧主入口改为 `DesktopRootView`，旧 `ContentView` 与众多历史功能仍在。包管理解析器版本范围和 SweepPkg 不同，另依赖 swift-log、SwiftSweepAppInventory、IOKit、ApplicationServices、SQLite 和可选 EndpointSecurity。不得把整套依赖引进 CLI。

## 已提交资产及模型映射

下表左列均基于 SwiftSweep `ab62275`，路径根为 `Sources/`，右列对应 SweepPkg `fc32761` 的 `Sources/SweepPkgCore/`。直接复用当前 Core，合并展示概念，历史能力保存在旧仓，替换的旧路径不删除。

| 旧资产 | 现有 Core 与处理方式 |
| --- | --- |
| SwiftSweepUI/AnalyzeView.swift、TreemapView.swift，SwiftSweepCore/AnalyzerEngine/AnalyzerEngine.swift | 老版降宽高比的矩形树图、文件类型色、面包屑、悬停和下钻有价值。FileNode 用随机 UUID 和逻辑大小。改接 Analysis/DiskTreeAnalyzer.swift 与 DiskTreeDocument.swift 的物理、逻辑大小、类别、风险、折叠项。折叠项复用父路径，不可当成真实目录。 |
| SwiftSweepUI/GalaxyView.swift、GalaxyModels.swift、GraphLayoutEngine.swift | 复用按生态聚类、缩放、平移、选中、聚焦、分级显示和可选力导向的交互。布局只持有坐标和显示状态。旧实现按生态和名字找边，可能混淆环境，且聚类顺序未固定。用 Analysis/GraphDocument.swift 的节点 ID、边端点、环境簇和运行时关联。 |
| SwiftSweepCore/PackageScanner/PackageIdentity.swift、PackageNode.swift、GraphStore.swift、DependencyGraphService.swift | 直接复用当前 Identity、Model、Scanner、Providers、Analysis/DependencyGraph.swift 与 GraphDiff.swift。保留安装实例、依赖、重复关系、未测大小和版本变化。旧数据库和旧扫描器仅作历史参考。 |
| SwiftSweepCore/CleanupEngine、RecommendationEngine、GitRepoScanner、PackageScanner/PackageOperator.swift | 直接复用当前 CacheCatalog、ArtifactCatalog、WorktreeAnalyzer、ProjectSpaceInspector、SharedSpaceIndex、ReclaimPlanner、ReclaimEstimator 和 ReclaimVerifier。旧提权助手、AppleScript、自动操作、历史日志不迁入。包和链接的现有执行门槛分别由 Operations 和 Links 保留。 |
| SwiftSweepCore/Snapshot、SystemMonitor、Workspace、Plugin、MediaAnalyzer、IOAnalyzer | 快照由当前 Snapshot 提供，系统与任务报告由当前 Analysis 提供。其余工作区、插件、媒体和 I/O 等页面保留原仓，后续逐项决定迁移范围。 |
| Tests/SwiftSweepTests/DependencyGraphTests.swift，PROJECT_DESIGN.md、MIGRATION_GUIDE.md、README.md | 对比依赖语义、历史交互与迁移范围。跨端验证用当前项目的合成测试和可执行文件入口。 |

原仓 `docs/screenshots/` 有 analyzer、cleanup、settings、status、uninstall 五张 PNG。历史路径未发现单独命名的 Galaxy 截图。旧图标保留在 `Resources/Assets.xcassets/AppIcon.appiconset` 和 `Resources/AppIcon.iconset`。磁盘分区色块的现有实现是目录矩形树图和容量分段条，未发现调整物理分区的控件。两版旧视图用本地合成示例独立取图，未调用旧图数据库、全盘扫描或清理。两处旧版单参数 onChange 有弃用警告。

## A 方案实际采用的资产

以下目标均在新分支的 `macOS/`，原 SwiftSweep 保持原样。桌面源文件的目标路径相对于 `Sources/SweepPkgMac/`。工作副本的版本按上表的本地摘要识别。

| 来源及版本 | 桌面目标与改动 |
| --- | --- |
| 工作副本 `DesktopRootView`、`DesktopModel`、`OverviewView` | `DesktopRootView.swift`、`OverviewView.swift`、`WorkspaceModel.swift` 复用三页入口、概览分段条、选择和检查器。左栏与右栏独立，显式选择来源。去掉旧本机自动扫描和废纸篓操作 |
| 工作副本 `SpaceView`、`ProjectSpaceView`、`SpaceBrowser` | `DiskMap.swift`、`SpaceView.swift` 复用沿长边按字节递归切分、风险配色、双击、面包屑和项目视图。以 Core 物理占用和稳定 ID 排序，零值留在列表。分组用 `InventoryProjection` |
| 工作副本 `PackageBrowserView` | `PackageBrowserView.swift` 复用搜索、表格和实例关系。三个模式共用 `packageID`，从 `PackageProjection` 取关系，不按包名合并 |
| `ab62275` 的 `SwiftSweepUI/GalaxyView.swift`、`GalaxyModels.swift`、`GraphLayoutEngine.swift` | `GalaxyView.swift`、`GalaxyLayout.swift` 保留环境分簇、缩放、平移、选中和分级标签。布局改为确定性的分组和径向排列。直接使用 Core 的边和环境端点。未移植随机布局、模拟引擎与图数据库 |
| `ab62275` 的 `Resources/AppIcon.icns` | `Resources/AppIcon.icns` 按原字节复用，SHA-256 为 `2645c3f660796e3f655d4ef789193b57da6d5e998927fc58b7319a6314e18637`。开发版采用独立标识 `com.jadesnow7.sweeppkg.development` |
| 工作副本 `DesktopModelTests` 和旧清理流程 | 参考选择、身份变化和保护测试。新 `ReviewPanel.swift` 与 `SampleFiles.swift` 仅在隔离示例中验证单文件确认。两份内存检查点通过 Core 现有离线验证器比较 |

## 授权与升级边界

- 2026-12-29 审计时 SweepPkg 的 `LICENSE` 为 Apache-2.0，原文现保存于 `LICENSES/Apache-2.0.txt`。[ADR 0002](../decisions/0002-license.md) 记录了作者本人提取旧代码的决策。SwiftSweep README 写有 MIT License © 2024，本地历史未见独立 LICENSE 文件。两处证据均保留，不把图标、插件和新增贡献一概当作 Apache-2.0。移植的文件需标明来源与改动，重新分发前复核权属和声明。
- 旧 App 工程的 bundle identifier（应用标识）为 `com.swiftsweep.app`，助手为 `com.swiftsweep.helper`。开发版应与已安装 App 隔离，不覆盖旧配置或签名。正式升级前再验证签名团队、偏好键、容器、更新渠道和旧助手兼容性。没有迁移用户数据库、扫描历史或凭据。
- JSON 文档继续使用 [schemaVersion 2](../spec/json-output.md)，保留 v1/v2 本机快照读取、独立 target_snapshot、项目、系统、任务、磁盘、依赖图和回收相关文档。新增能力只扩展命令和文档类型。
