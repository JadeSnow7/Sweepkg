# Sweepkg 的共享 Core 与迁移顺序

**当前可用**　独立命令 `sweep-pkg`、Swift 库 `SweepPkgCore`、无界面依赖的 `SweepPkgPresentation` 和跨端一致性测试。独立的 [macOS 应用](macos.md)采用[用户确认的 A 方案](gui-review.md)。原 SwiftSweep 工程和工作副本仍在原仓。

## 数据流

```mermaid
flowchart LR
  A["开发者与 Agent"] --> CLI["sweep-pkg"]
  CLI --> Core["SweepPkgCore"]
  UI["Sweepkg macOS 工作区"] --> P["SweepPkgPresentation"]
  UI --> Core
  P --> Core
  Core --> Obs["显式范围与观测"]
  Obs --> Model["资源身份、分类、分配与共享关系"]
  Model --> Plan["联合估算与回收预览"]
  Model --> Check["检查点与离线复核"]
  Core --> Ops["已有包和链接操作，单独授权"]
  Ops --> Receipt["操作回执与审计"]
  Obs --> Local["LocalPackageInventory 标准安装记录"]
  Obs --> Tools["PackageScanner 显式工具查询"]
  Local --> Packages["PackageObservation"]
  Tools --> Packages
  Packages --> Snapshot["实例列表、关系及快照"]
  Obs --> Platform["Darwin 或 Linux 探针"]
```

箭头表示调用关系。CLI 仅依赖 Core 和现有的 ArgumentParser（参数解析库）。展示层仅依赖 Core。测试目标同时引用两端，生产 CLI 的构建图没有展示层。桌面版由 `macOS/Package.swift` 引用根包的两个库。它不调用命令行二进制。仅编译 CLI 时无需 SwiftUI、AppKit、旧 App、图数据库、后台助手或图形会话。

桌面默认入口读取标准安装记录，开发空间使用选定的工作区子目录和所在卷的基础计数。CLI 使用 `--local-metadata` 与之对齐。未指定这一选项的旧 `plan` 省略进程号时仍会读取所有可见进程的活动证据。v0.4.0 的 Docker、Lima、镜像、登记簿与跨目标比较保留原入口。新入口不自动访问它们。详细范围见[行为契约与功能矩阵](live-data.md)。

## 谁负责哪些判断

| 阶段 | Core 的入口与数据 | 客户端职责 |
| --- | --- | --- |
| 空间扫描 | `ProjectSpaceInspector.inventory` 返回项目、资源、硬链接、测量缺口。`DiskTreeAnalyzer.report` 给出物理和逻辑大小、风险与类别 | 同一次报告供列表、分块图、面包屑和详情使用。控制显示深度不减少底层遍历 |
| 软件包 | `LocalPackageInventory` 读取直接安装记录，显式工具读取经 `PackageScanner`。`PackageGraphAnalyzer.observe` 复用 `DependencyCollector`、`DependencyGraph` 和 `DiskUsageAnalyzer` 生成一份 `PackageObservation` | 多视图复用安装实例、关系、筛选和可选计量。布局只改变坐标。`PackageComparison` 对比快照并保留不可比较项 |
| 估算 | `ReclaimEstimator.report` 联合测量一组选定路径。`SharedSpaceIndex`、`FileAllocationProbe` 和 `VolumeDiagnosticsCollector` 解释硬链接、共享块、快照和不确定性 | 使用联合结果。缺少估算时显示原因，不把缺失值转换为零 |
| 计划 | `ReclaimPlanner.preview` 按卷、保护范围、运行占用、近期活动、重建成本与容量目标给出建议和排除项 | 展示 `selected` 与 `excluded`，重新计算后再比较 `change(since:)`。保护整个项目和工作树，不从子目录建议推导父目录可删除 |
| 执行 | 原有 `OperationExecutor`、`LinkExecutor` 处理各自受控操作。包操作使用独立的进程策略和审计。新报告没有执行入口 | 文件、命令字符串和历史计划均不能充当授权。没有新增通用目录删除、后台清理或提权逻辑 |
| 验证 | `ReclaimVerifier.compare(before:after:)` 校验两份文件或两份内存检查点。对目标占用、可用空间和保护完整性分别给出观测 | 分开显示估算、命令回执、文件占用差值和卷可用容量差值。完整观测也可发现保护项变化 |

`ResourceReport<Document>` 用同一个泛型封装原 v2 具体类型。业务判断使用 Swift 属性。只有命令行边界需要编码 JSON。新增 `agent` 命令在标准错误输出结构化诊断。旧命令继续输出原文档、文本和原有退出码。详见 [Agent 接口](../spec/agent-cli.md)。

### 从报告生成界面数据

```swift
import SweepPkgCore
import SweepPkgPresentation

func readSpace(root: String, session: ObservationSession<InventoryProjection>) async throws -> InventoryProjection {
    try await session.load {
        InventoryProjection(try ProjectSpaceInspector().inventory(root: root))
    }
}

func readPackages() async throws -> PackageProjection {
    let sources = try LocalPackageInventory.standard.read(providerIDs: LocalPackageInventory.providers)
    let observation = try await PackageGraphAnalyzer().observe(results: sources, includeSizes: false)
    return PackageProjection(observation, checkPaths: true)
}
```

- `InventoryProjection` 保存原资源组与占用统计。`DiskProjection` 根据节点 ID 查父级和子级。折叠项的 `path` 为空，软链接不作为可下钻目录。
- `PackageProjection` 通过安装实例 ID 区分依赖、反向依赖、重复关系及运行时提供的环境。多个同名包继续占用不同的行。
- 桌面 `LocalScope` 验证所选根和实际操作对象。`WorkspaceData` 分别保留目录与包来源的观测，`WorkspaceModel` 以请求序号提交结果。刷新以相同 ID 和文件类型核对估算项，保护选择另保留用户初选类型。切换本机与示例时清空基线及操作范围。
- `PlanProjection` 保留计划的身份、建议、排除项、估算及原因。`EstimateProjection`、`VerificationProjection` 共享路径身份，可以在不合并不同计量含义的情况下联动。
- 每个窗口或面板持有一个 `ObservationSession`。启动新请求时取消旧任务，凭请求次序丢弃迟到结果。`idle`、`loading`、`ready`、`failed` 与 `cancelled` 描述请求状态。部分结果属于 `ready`，具体缺口在报告中。读取操作不在主线程同步遍历，桌面版的 `WorkspaceModel` 在主执行器上更新界面状态。
- 只读包探针响应任务取消。运行器只处理自己启动的直接子进程，等待与原超时策略一致。写操作默认不参与这套取消机制。系统级同步调用可能先返回，不能承诺所有探针即时中止。

### 身份和复核

位置、资源组和安装实例各自使用不同的键。`ResourceIdentity` 使用现有摘要实现，保留路径原始 UTF-8 字节、字段长度和空值。键不依赖进程随机哈希。已有快照中的 `instanceId` 继续以安装实例为准。估算、检查点和复测使用观测路径计算身份，读取旧检查点时忽略外部提供的身份键。

两次完整计划可以比较 `observationID`。它覆盖规范化请求范围、选项、决策、已观察到的保护目标和经核验的目录项元数据。分块处理已有扫描记录，不重新遍历目录，也不哈希每个文件的内容。相同位置换了文件、链接数变化、策略不同或保护范围变化都需要重新复核。缺口导致 `incomplete`。相同标识不证明内容绝对一致，也不能授权执行。真实操作仍需独立确认和临近执行的身份检查。

## 迁移与回退

当前公开源码位于仓库 [JadeSnow7/Sweepkg](https://github.com/JadeSnow7/Sweepkg)，检出目录可自行选择。命令名、Swift 模块和应用标识沿用原值。公开版源码采用 [GPL-3.0-only](../../LICENSE)，历史许可与素材声明见 [NOTICE](../../NOTICE)。下列清单记录 2026-12-29 统一工程时的来源与回退安排，旧目录和分支名按当时事实保留。

1. 保留 `~/workspace/SweepPkg` 的 `main`、v0.4.0 标签、原 Homebrew 配方和已安装的命令。开发工作在同级 `SweepPkg-unified` 与 `refactor/unify-core-cli-macos`。用发布构建的完整路径试用即可，不改全局 PATH、链接或安装目录。停止调用该路径即可切回已安装版。
2. 保留 `~/workspace/SwiftSweep` 的源文件、未提交改动、工程、图标和本地数据。旧桌面工程当前引用相对路径 `../SweepPkg`，本次没有把它改指新工作树。新旧源文件、依赖和授权证据见[资产清单](assets.md)。
3. 按确认的三栏方案，`macOS/Sources/SweepPkgMac` 管理窗口、选择、展示布局与临时示例。SwiftUI 使用 Observation（可观察状态），桌面最低 macOS 14，CLI 保留 macOS 13 下限。来源提交、工作副本摘要、移植内容及许可见[资产清单](assets.md)。
4. macOS 的窗口、图形、文件展示和系统交互留在 App。Core 中现有进程、分配和卷探针以 `#if os(macOS)`、Darwin 或 Glibc 分隔。平台信息不足时保留缺口或未知状态，不伪造另一平台的结果。
5. 桌面 App 在 `.build/apps/` 本地组装并做临时签名。窗口测试入口只在 `macOS/test-window.sh` 生成的独立测试包中启用。使用后关闭开发版即可，不需要卸载或恢复旧版。正式分发签名、原 App 替换、旧偏好迁移、更新通道、助手处理、发布与 Homebrew 更新均未执行。

### 本机与示例的写入边界

桌面版选择本机目录后，只能读取或预览。示例在新建的私有临时目录生成固定文件。只有显式选择复核、确认同一示例文件、临近执行重新计算完整计划并通过文件身份检查后，才会移除这个示例文件。新 App 不接收外部执行路径。取消读取和复测均不能撤销已经完成的文件操作。退出时只按生成清单释放未被替换的临时条目。

[CLI 和 Core 验证](../acceptance/unification.md) · [本机与跨端验证](../acceptance/live-data.md) · [示例窗口验证](../acceptance/macos-workspace.md)
