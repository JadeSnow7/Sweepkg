# SweepPkg 多环境统一管理设计报告

**M4 保留 Atomium 的真实任务验收，v0.4.0 限于本机兼容与跨目标只读验证。两者共用一套 JSON v2 数据模型。** 首轮要让开发者能核对任务改了哪个环境、哪些变化会保留。

2026 年 12 月 12 日 · 北京时间 ｜ 基线 `main@e165e22`，程序版本 `0.3.0` ｜ D27–D34 已确认，跨目标功能尚未实现、未排期

[执行摘要](#summary) · [仓库审计](#audit) · [替代方案](#product) · [技术选型](#options) · [架构与数据](#model) · [命令与兼容](#cli) · [支持矩阵](#matrix) · [生命周期](#lifecycle) · [Linux 软件包](#packages) · [镜像](#image) · [资源](#resource) · [比较迁移](#compare) · [写入安全](#safety) · [Atomium](#atomium) · [版本与成本](#plan) · [验收](#tests) · [八项决定](#decisions) · [虚拟机证据](#vm) · [容器证据](#container)

<a id="summary"></a>

## 1　执行摘要

假设两个容器在 `/opt/venv` 都装了同一版本的 numpy。Agent（能调用工具完成任务的智能体）只改了 A，B 随后失联。合格的报告应能指出 A 的版本和依赖变化、写进了哪块存储、是否需要改项目清单，并明确 B 无法比较。把 B 列成全部卸载、把 A 的绑定目录当作临时文件、把两份 numpy 建议合并，都会让自动化做错事。

| 现在可以作出的判断 | 依据与代价 |
| --- | --- |
| 先做一个可验证的结果 | 让本机、一个已运行且获准访问的 Linux 容器和一台已有 Linux 虚拟机（VM），针对同一小项目产生可解释的差异。首版只承诺受限样本，镜像先看身份与元数据。 |
| 首版沿用已有工具 | 本机沿用现有 Swift 实现，容器与虚拟机分别通过已安装的 Docker、Lima 命令行工具读取。本地镜像仅查看元数据。核心库保持零外部依赖，缺少工具或权限时列出受限范围。 |
| 虚拟机与容器同时验证 | 首轮同时验证 Docker Engine 和独立 Lima。虚拟机的身份、共享目录、登录用户及磁盘应单独验收。稳定身份不足的平台只开放观察。 |
| 先证明差异的可信度 | 目标范围、采集完整度和物理存储归属优先。跨环境按逻辑角色对齐，同一目标按实例追踪。暂缓通用删除、重建、自动迁移和常驻监控。 |
| 先验证投入是否值得 | 首轮只读验证之后，用 12 对真实任务比较现有工具与增加 SweepPkg 后的表现。只有正确完成率不下降、人工核对与返工耗时降幅中位数至少 30%，且四类严重错误均为零，才继续评估扩展。 |

**虚拟机优先接入用户已有的平台。** v0.4.0 只验证一台已有、运行中且获准访问的 Lima Linux 虚拟机。第二个平台尚未选择。后续跨目标写入须先演练、批准具体计划，再于执行前复核。镜像深度分析从已有软件物料清单开始。八项决定均已记录在[第 17 节](#decisions)。

证据分三类。仓库事实来自当前检出、测试源码及带链接的运行记录。外部事实来自本次查阅的官方文档、公开源码和许可证页面，正文及附录就近链接。D27–D34 属于已确认的设计与验证标准。其他候选接口、版本、成本和优先级仍为工程建议。滚动文档与主干代码可能领先安装版，接入时要固定实际版本重放测试。未连接用户的 Docker、虚拟机或远程主机，未执行安装、清理或真实 Agent 任务。

<a id="audit"></a>

## 2　当前架构审计

### 2.1 版本、分支与验收证据

- 调研基线为 SweepPkg 仓库。`main` 与本地跟踪引用 `origin/main` 均指向 [e165e22](https://github.com/JadeSnow7/SweepPkg/commit/e165e22654d8fc94b0126321075847b1f4edd36b)。`git describe` 为 `v0.3.0-1-ge165e22`。标签指向 [d657f0d](https://github.com/JadeSnow7/SweepPkg/commit/d657f0d08219c47d2161284099a5312a362bf85a)。相差的一个提交仅改验收记录、路线图和 Homebrew 配方。开始时只有 `AGENTS.md` 一行未暂存差异，已保留。
- [Package.swift](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Package.swift) 要求 Swift 6.0、macOS 13 起。Core（扫描和分析库）没有外部 Swift 包。CLI（命令行程序）使用 ArgumentParser，当前 [锁定版本](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Package.resolved) 为 1.8.2。代码统计为 Core 69 个 Swift 文件、CLI 28 个、Tests 27 个，另有样本和冒烟脚本。文件数衡量改造面，不等于测试覆盖率。
- [发布工作流](https://github.com/JadeSnow7/SweepPkg/actions/runs/48938131026) 与[标签提交的持续集成检查](https://github.com/JadeSnow7/SweepPkg/actions/runs/48937561223) 成功。发布作业两端各有 65 项 XCTest 和 149 项 Swift Testing 通过，冒烟检查通过。[验收记录](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/acceptance/v0.3.0.md) 写的是 macOS arm64 和 Linux arm64。[发布配置](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/.github/workflows/release.yml)、[配方](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/packaging/homebrew/sweep-pkg.rb) 与 [Linux 构建日志](https://github.com/JadeSnow7/SweepPkg/actions/runs/48938131026/job/150516319497) 指向 Linux **x86_64** 产物。Linux arm64 的历史验收记录和可下载产物是两份不同证据。尚无本次独立验证的 arm64 Linux 发布包或 Alpine 可执行保证。
- [当前提交的 Linux 作业](https://github.com/JadeSnow7/SweepPkg/actions/runs/48939037279/job/150519275756) 通过 214 项与冒烟检查。[macOS 作业](https://github.com/JadeSnow7/SweepPkg/actions/runs/48939037279/job/150519275978) 的 `inheritedWriterDoesNotHideChildExit` 在 [ProcessRunnerTests.swift 第 77 行](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Tests/SweepPkgCoreTests/ProcessRunnerTests.swift#L69-L80) 未得到预期的正常退出，后续构建和冒烟没有该次通过证据。该测试要求父进程在 1 秒限制下退出，后代继续持有输出管道。日志不能确定具体原因。先复测空载和并发负载，记录启动、父进程退出、管道关闭和超时顺序，再判断应改测试还是执行器。不要靠放宽断言过关。
- [冒烟脚本](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Tests/Integration/smoke.sh#L16-L42) 使用临时登记簿、状态目录和替身工具。[旧 Agent 盲测](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/acceptance/agent-eval.md) 有本机多环境与快照记录，发现过范围过宽的问题。现有 `--only-env-path`、摘要输出和 [Agent Skill 使用说明](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/skills/sweep-pkg/SKILL.md) 已处理部分问题。以上均未验证跨目标隔离。
- [路线图](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/roadmap.md#L148-L162) 仍把 M4 列为下一阶段，完成条件是 Atomium 运行一个实际安装依赖的任务并正确展示变化。[架构文档](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/architecture.md) 标到 M2，其只读描述不能覆盖最新能力。核对了仓库说明、文档索引、8 份架构决策记录、7 份规格、7 份验收记录和实现、测试及工作流。以上为调研时的基线。后续 D27–D34 已记入本地设计文档。旧程序的读取验证见第 6.3 节。

### 2.2 能力盘点与改造位置

现有 [20 个顶层命令](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCLI/SweepPkgCLI.swift) 包含补全。7 个适配器为 `homebrew_formula`、`homebrew_cask`、`npm`、`pip`、`gem`、`cargo` 和 `uv_tool`，多运行环境发现集中在 Python 与 Node.js。依赖采集覆盖 Formula、pip、npm 和 gem。现有失效路径、重复安装、依赖图、包大小、内存、Git 工作树、编译产物、缓存、磁盘树及回收建议可在本机使用。工作树能力以发现和安全审计为主。`ops` 与 `manifest sync` 有受控写入，`autoremove` 当前限定 Homebrew Formula。[v0.2 规格](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/spec/v0.2.0.md) · [v0.3 规格](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/spec/v0.3.0.md) · [实际命令生成](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Operations/PackageOperator.swift#L179-L218)

下表的低、中、高表示改动集中于纯数据处理、需要调整调用边界、涉及跨模块正确性或真实写入。链接固定到审计提交。

| 模块与证据 | 可以保留 | 必须改造及成本 |
| --- | --- | --- |
| [PackageIdentity、EnvironmentID](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Identity/PackageIdentity.swift) | 包名转义、npm 作用域、版本和摘要算法 | 实例键含版本，路径和架构指纹截取 8 字节，环境根和架构截取 4 字节。都没有目标身份。跨目标识别需同时核对目标、环境和实例，保留本机原有标识。高 |
| [PackageEnvironment.swift](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Model/PackageEnvironment.swift) | 实际类型 `ScanOptions`、`EnvironmentScanResult`，逐环境状态 | 默认工作目录来自本机。显式传目标工作目录、用户及可见根。中 |
| [EnvironmentDiscoverer.swift](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Discovery/EnvironmentDiscoverer.swift#L62-L75) | `EnvironmentDiscovering`、候选来源、去重与标签 | 当前同步列目录，部分错误经 `try?` 变成空集合。新通道批量读取，区分不存在、禁止访问和未探测。高 |
| [EnvironmentRegistryStore](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Registry/EnvironmentRegistryStore.swift) 与 [RegistryEntry](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Registry/RegistryEntry.swift) | 本机配置、加锁和原子写入 | 当前按种类和路径登记、使用本机文件判断有效性。目标登记不能沿用本机路径校验，离线不能触发清理。中 |
| [PackageScanner](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Scanner/PackageScanner.swift) | Swift 并发任务组、按注册顺序输出 | 每个操作只创建绑定一个目标的扫描器。`shared` 仅供原本机调用。中 |
| [PackageProvider](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Scanner/PackageProvider.swift) 与 [ProviderCommand](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Providers/ProviderCommand.swift#L93-L150) | 解析器、部分成功聚合 | 同步 `executablePath`、候选为空即未安装、npm 根目录解链接及环境变量都依赖本机。先迁移 pip 和 npm，其他逐个开放。高 |
| [DependencyCollector](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/DependencyCollector.swift#L10-L85) 与 [DependencyGraph](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/DependencyGraph.swift#L27-L77) | 名称归一、正反向遍历、闭包 | brew/gem 调命令，pip/npm 直接读文件。图按 `analysisKey` 去重，依赖按适配器、环境、名称查找。先按目标分区，再处理元数据缺失及未解析边。高 |
| [SnapshotDocument](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Snapshot/SnapshotDocument.swift#L171-L210) 与 [SnapshotStore](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Snapshot/SnapshotStore.swift) | 统一编码、原子保存、旧版校验 | `host` 只有操作系统、版本和架构，不能证明同一主机。新快照分别记录采集端和目标。中 |
| [SnapshotDiffer](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Snapshot/SnapshotDiffer.swift) 与 [GraphDiff](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/GraphDiff.swift) | 旧版按范围和环境跳过失败、比较版本集合，v1 对齐唯一可执行路径 | 先校验目标和覆盖范围，图比较共用同一判断。跨目标独立匹配，禁止把路径变化当增删。中 |
| [PackageOperator](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Operations/PackageOperator.swift)、[OperationExecutor](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Operations/OperationExecutor.swift) | 输入校验、步骤、依赖保护和回执状态 | 目前按本地绝对路径执行，`--apply` 时重新生成计划，尚未绑定上一次预览。未来跨目标执行需核对获批计划、目标及影响范围。高 |
| [OperationAuditor](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Operations/OperationAuditor.swift) | 前后采集闭包、本机存档、锁与默认 30 次轮转 | [ops 的快照](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCLI/Commands/OpsCommand.swift#L45-L55) 未传依赖集合，允许关闭审计。目标写操作要保留必要证据、过滤输出并处理结果未知。高 |
| [ManifestExporter](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Manifest/ManifestExporter.swift)、[Planner](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Manifest/ManifestPlanner.swift#L3-L45)、[Store](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Manifest/ManifestStore.swift) | 便携路径、显式包选择、校验外部清单、只匹配已发现工具 | 内部私有 `Target` 只是适配器加路径。要引入来源、目标能力与人工映射。当前版本校验与七生态白名单不能直接套用 Linux 包。高 |
| [DiskUsageAnalyzer 所在文件](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/DiskUsageCalculator.swift)、[DiskFootprint](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/DiskFootprint.swift#L8-L36) | 文件归属与依赖闭包、同一文件系统按设备号和文件号去重 | 采集和计算分开，跨存储域不可混用文件号。增加镜像层和虚拟磁盘归属。高 |
| [ReclaimAnalyzer](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/ReclaimAnalyzer.swift) | 多来源建议、原因和父子路径排重 | 默认闭包扫描本机，路径相交不能表示共享层或共用磁盘。引用不完整不得把无入边当可删。高 |

### 2.3 哪些调用会串到本机

按 Swift 文件文本搜索，Core 中 18 个文件出现 `FileManager`、18 个出现 `ProcessInfo`、1 个直接创建 `Process()`，两组 18 有重叠，且包括本机计时等合理用途。改造要按“这条数据属于谁”筛选调用点。

1. [ProviderOptions](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCLI/Commands/ProviderOptions.swift) 会先在本机校验 `--env-path` 并合并登记簿。`OpsCommand`、`ManifestCommand`、`ProvidersCommand` 还有自己的入口。只在 `list` 增加参数会漏掉其他路径。
2. [ToolLocator](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Support/ToolLocator.swift) 从进程环境起步，补入 `/opt/homebrew/bin`、`/usr/local/bin` 和本机用户目录。[PathNormalizer](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Identity/PathNormalizer.swift) 的词法归一可保留，HOME、brew 前缀和架构必须由目标提供。计时可以继续使用采集端单调时钟。
3. [RuntimeClusterLinks](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/RuntimeClusterLinks.swift) 会读 `pyvenv.cfg` 和实际路径。[BrokenPathChecker](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/BrokenPathChecker.swift#L78-L92) 对快照里的路径做本机 `lstat`。这两个入口尤其容易把外部同名文件当成证据。
4. [MemoryMonitor](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/MemoryMonitor.swift) 读 macOS 内核统计或 Linux `/proc/meminfo` 并调用 `ps`。链接修复依赖父目录物理身份和原子改名。不能把这些系统调用原样应用到不同目标。
5. [ProcessRunner](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Support/ProcessRunner.swift#L31-L156) 有分流、截断和超时，查包默认 60 秒，写入 300 秒，各输出流上限 10 MiB。现有超时处理指向直接子进程，没有完整的 Swift 任务取消到目标任务停止的证明。
6. [登记命令](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCLI/Commands/EnvCommand.swift#L22-L66) 的 `add/remove` 直接修改本地配置，`prune` 才带 `--apply`。保存快照和导出也会写指定文件。不能把规格中“所有写操作默认演练”泛化为当前所有命令都如此。新目标写入遵守第 13 节，旧调用单独保持兼容。

<a id="product"></a>

## 3　产品定位与最强替代方案

**优先验证跨目标的任务报告。** 单独列容器、建虚拟机、查看镜像软件清单和给 Agent 分配沙盒，都有直接替代品。开发者真正可能愿意少做的工作，是核对多处结果是否来自同一个对象、识别共享数据风险、把临时改动准确带回可重建的配置。这个需求仍须实测。

| 已有方案与反证 | 值得复用 | SweepPkg 值得试的增量 |
| --- | --- | --- |
| Docker Desktop、OrbStack、Podman Desktop、Rancher Desktop、Portainer 已覆盖不同程度的生命周期、统计、文件浏览或多引擎管理。见[附录乙](#container) | 管理入口、原生引擎、端点选择、统计及事件 | 保留操作对象证据、解释临时层和持久数据影响。单纯启停或看图无需切换工具 |
| [Dev Containers 规范](https://containers.dev/overview)与[参考实现](https://github.com/devcontainers/cli)已支持创建、构建、读取配置和执行。[执行入口](https://github.com/devcontainers/cli/blob/main/src/spec-node/devContainersSpecCLI.ts)支持工作区和容器选择 | 从已批准的项目配置取得意图，复用已有构建过程 | 对照声明、实际安装和部署镜像。不要为“读取信息”启动项目初始化命令 |
| [DevPod](https://devpod.sh/docs/what-is-devpod)已能按同一开发容器配置在本机、远程或云端准备工作区。[启动源码](https://github.com/loft-sh/devpod/blob/main/cmd/up.go)还支持向工作区注入环境 | 让分配方提供工作区与实际底层对象的绑定 | 验证已经分配的目标和范围。若只要随处复现开发环境，可直接用它 |
| [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/security/isolation/)已有逐 Agent 微型虚拟机及工作区共享。[Lima 的 MCP 接口（供智能体调用工具的协议）](https://lima-vm.io/docs/config/ai/outside/)提供智能体工具调用。UTM、Multipass、Colima 也已有管理入口，见[附录甲](#vm) | 复用隔离与创建平台，Atomium 维护分配和审批 | 核对共享工作区、环境变化与持久化结果。不能把拥有虚拟机等同于没有共享写入 |
| [Docker Scout compare](https://docs.docker.com/reference/cli/docker/scout/compare/)已经能筛选变更软件包。[Syft](https://github.com/anchore/syft)可从镜像、目录、归档生成 SBOM（软件物料清单） | 导入已有清单，保留来源、平台、用途和扫描范围 | 把镜像与运行中的容器、本机、虚拟机联系起来。只比较两版镜像时优先沿用已有工具 |

一个有判别力的演示是让 Agent 在容器中修复测试，依赖装在容器层，锁文件写在 Mac 共享目录，部署镜像仍含旧版本。交付物须同时指出哪项在重建后消失、哪项已影响本机、哪些包变化因缺证据不能下结论。仅生成一份漂亮的软件清单不能证明价值。第 16 节给出对照实验和停止条件。

<a id="options"></a>

## 4　五条技术路线

下表均为工程评估。API 指平台提供的程序接口。Guest 指虚拟机内的操作系统。一次性目标程序指由用户或镜像维护者预置、按次运行的兼容 SweepPkg，不设常驻进程。

| 路线 | 实现与复用 | 性能 | 安全与兼容 | 依赖、部署及维护 |
| --- | --- | --- | --- | --- |
| ① 本机调用已有 CLI | 首个只读适配成本低。可复用参数校验、进程控制及输出解析，文件采集需另做 | 列表和批量命令合适，逐包跨界读文件很慢 | 管理工具权限高。命令、用户、目录、挂载必须一起约束。目标无工具时覆盖有限 | 用户已有客户端，部署低，多个版本输出与错误映射维护中 |
| ② 目标内运行兼容 SweepPkg | 核心扫描和本地文件遍历复用最高。需握手、签发及分发测试，初期高 | 可一次返回结构化结果，减少往返。启动及传输仍计时 | 要信任程序、目标和包工具。受处理器架构、系统库、执行权限影响 | 需预置匹配产物，每种组合都要发布验证，部署和维护高 |
| ③ 管理 API | 生命周期、身份、统计复用上游。无法凭空取得 pip 依赖。协议适配中至高 | 结构化批量和原始计数有优势。流式日志要限量 | 引擎权限和远端认证集中，必须单独授权。兼容层会缺字段 | 依赖已启用的接口。直接维护套接字、版本协商、流与鉴权成本高 |
| ④ 静态分析 | 导入已有清单成本低。自行实现各层合并、数据库读取与安全解包成本高 | 无需启动目标，大归档读写、解压和索引开销高 | 适用于无命令解释器、异构镜像。无法证明运行态或真实用户路径，可遇恶意归档 | 先用用户提供的文件。可选外部扫描器需另批，深度解析维护高 |
| ⑤ 按能力组合 | 按授权选取平台命令、目标内工具或已知文件。有实测瓶颈再评估 ② 或 ③ | 一次列目录、批量读取，记录往返次数、字节数与耗时 | 每次先选访问方式，保留证据。缺能力时明确停止，不在失败后自动换方式 | 无新增必装组件。多路径要共同通过身份、覆盖与错误测试，维护中高 |

### D30　首版读取方式（已确认，待实现）

v0.4.0 以路线 ① 为主。本机沿用现有 Swift 扫描逻辑。用户选择已授权的运行中容器或 Lima Linux 虚拟机后，分别通过本机已有的 Docker 或 Lima 命令行工具读取管理信息。只有在另有相应权限时，才批量读取目标内的文件或运行目标中已有的可信工具。本地镜像仅查看身份、平台等元数据，不拉取、不启动、不执行。

命令、执行用户、路径和依赖信息必须来自同一目标。控制端可以解析已经取回的数据。例如容器内的 pip 成功列出 numpy，但依赖文件不可读，就保留包名和版本，标明依赖信息缺失。即便本机存在同名目录，也不能读取它来补齐结果。

该选择省去在每个目标内安装和升级 SweepPkg 的工作。代价是需要适配各平台的工具版本，缺少工具或权限时只能报告已取得的事实与缺口。失败时不自动换通道或退回本机。首版不新增外部依赖、常驻服务或特权程序。直接接入管理接口和部署目标端程序留待实际需求与测量结果支持后另行评估。

### 架构与系统库约束

- Apple Silicon 上运行的 macOS 程序、Linux arm64 和 Linux x86_64 是三种不同产物。记录控制端、引擎、目标系统、镜像平台、解释器以及包自身架构。仿真或翻译时同时保留观测值与声明值。`aarch64/arm64`、`amd64/x86_64` 只做同义展示，保留原值及变体。
- 当前 Linux 发布使用 `--static-swift-stdlib`。这只能作为 Swift 标准库链接方式的证据。仓库有 20 个文件引用 `import Glibc`，没有显式 Musl 分支。glibc 与 musl 是不同的 Linux C 运行库。[Swift 静态 Linux SDK 指南](https://www.swift.org/documentation/articles/static-linux-getting-started.html)列出 x86_64 和 aarch64 的 musl 目标。移植前需验证条件导入、Foundation 子进程、文件锁、信号、名称解析及真实工具链，分别测试动态加载器与最低运行库。Alpine 先做 APK 及文件读取，不承诺能运行现有二进制。
- 精简镜像只有应用文件时，管理端仍可给出平台和层信息。有可读包数据库再盘点包。无 shell（命令解释器）不必然意味着无可执行文件。没有可靠执行通道就关闭动态扫描。扫描外部镜像永不执行其程序。
- 只有在批量采集仍达不到性能目标、且已有维护者愿意预置和升级两种架构产物时，才值得评估目标端程序。新增 Swift 包、服务、后台进程、特权助手、嵌入式扫描器均需另行确认。

<a id="model"></a>

## 5　推荐架构与数据模型

### 5.1 把目标管理和内部采集分开

Target（操作目标）回答“在哪里”。Provider（包管理适配器）回答“由谁管理软件包”。Environment（运行环境）回答“哪套解释器或安装根”。Package（安装实例）回答“该位置装了哪个版本”。Docker 和 Lima 属于目标适配器，不进入 `--provider`。例如 A、B 与本机都可以有相同的 `pip / Python 3.12 / numpy`。

```mermaid
flowchart TB
  U["开发者与 Atomium"] --> CLI["CLI 参数解析与授权范围"]
  UI["未来 SwiftUI"] -.-> R
  CLI --> R["解析目标并固定身份"]
  R --> M["发现、状态与生命周期管理"]
  R --> S["单目标会话绑定身份、用户与能力"]
  M --> E["已授权的引擎或虚拟机管理器"]
  S --> H["本机命令与文件"]
  S --> G["运行中目标的受限命令与文件"]
  S --> I["镜像或归档只读视图"]
  H --> C["按目标采集包、依赖、文件与资源"]
  G --> C
  I --> C
  E --> D["资源引用与挂载关系"]
  C --> A["单目标分析、快照与跨目标比较"]
  D --> A
  A --> P["演练并列出具体操作与影响范围"]
  P --> B{"这份计划已获批准且显式请求执行？"}
  B -->|否| O
  B -->|是| V{"计划、目标、权限和写入范围可核实且一致？"}
  V -->|否| N["停止并说明差异或证据缺口"]
  V -->|是| W["仅执行获批且符合安全要求的步骤"]
  W --> M
  W --> G
  W --> H
  A --> O["控制端报告与审计"]
  N --> O
  W --> O
```

图中的生命周期管理、镜像归档分析和跨目标写入属于后续候选能力。演练、审批和复核流程说明 D32 对未来跨目标写入的约束，既有本机命令维持原行为。首版只采用 D30 确认的只读部分。管理器提供目标状态和数据归属，采集器给出目标内部事实。管理动作和采集动作各有权限。看得见一台虚拟机，不自动获得登录或修改许可。镜像视图没有执行入口。

### 5.2 最小模块边界

建议继续使用现有两个 Swift 产物。以下名字描述候选职责，待方案批准后再决定文件结构。A 阶段只需要目标解析、单目标会话和少数读操作，不预建通用远程文件系统或插件框架。

| 候选位置 | 输入、输出和约束 |
| --- | --- |
| `SweepPkgCore/Targets/Target.swift` | 候选名、类型和来源经解析得到 `TargetRef`，含身份、可信程度、生命周期状态、采样时间和平台。未探测的候选不能生成可执行引用 |
| `Targets/TargetResolver.swift` | 只从授权目录和选定端点解析。输出唯一对象或候选列表与错误。目录只存非敏感标识和授权引用，连接凭据留给平台 |
| `Targets/TargetSession.swift` | 每次请求绑定一个不可变目标、执行用户、允许的根、截止时间与能力。按需提供命令、批量文件读取、系统事实。不同目标之间只传已验证的值对象 |
| `Support/ProcessRunner.swift` 与目标适配文件 | 现有执行器只负责启动控制端进程。管理器按类型封装参数。目标文件操作只给出读取、列目录、文件属性和受限的符号链接解析，不提供任意写路径。按需求补充 |
| `Scanner/`、`Discovery/`、`Providers/`、`Analysis/` | 每次采集显式收会话或由会话构造依赖。适配器输出包、依赖证据和覆盖范围。纯计算只吃采集结果。用已采集数据建立各自的图和资源账目 |
| `Snapshot/`、`Operations/`、`Manifest/`、`Registry/` | 保存结果、目标绑定的计划、回执和登记。文件放控制端。导入的快照、清单和报告始终当作外部数据，不能授予执行权限 |
| `SweepPkgCLI/Commands/` 和 `Output/` | 解析目标选项、文件归属、结构化错误和输出。SwiftUI 日后复用 Core 的值与操作，不解析终端表格 |

同一目标中，命令、工具路径、环境、运行身份及文件必须来自同一会话。若工具只支持执行，列包可以成功，依赖文件不可访问则依赖维度显示部分或不可用。没有 `FileManager.default` 作为补救路径。远程 Linux 将来可复用这一约束，云端环境与 Agent 工作区先作为分配来源，不增加新的目标类别。

### 5.3 D29　临时查看与长期追踪（已确认，待实现）

临时查看已获准的目标无需登记，也不自动写入登记信息。用户希望持续追踪某个目标时，首次主动登记。此后每次发起获准的采集，SweepPkg 都自动复核目标身份。登记本身不授予访问权限，不启动后台探测。现有默认本机流程保持不变。

| 情况 | 如何处理 |
| --- | --- |
| 容器从 `backend` 改名为 `api`，能核实仍是原实例 | 延续原历史，不需要重新登记 |
| 原容器删除后，另一个容器也叫 `backend` | 视为新实例，保留原历史。需要长期追踪新实例时重新登记 |
| 名称相同，但无法排除虚拟机被克隆或替换 | 只报告获准读取的事实，标明身份无法确认。允许按项目角色对照清单，不能把差异解释为原实例发生了安装或卸载 |
| 目标失联或访问被拒绝 | 说明原因，保留原记录。不能改绑其他目标、改查本机或将本次结果视为空清单 |

名称和路径可以辅助查找，单凭它们无法确认是原实例。下表列出候选核对依据。各平台采用的具体标识、计算方法、登记命令和存储方式仍待设计。

| 类型 | 绑定依据 | 生命周期与限制 |
| --- | --- | --- |
| 本机 `host` | 旧调用保持现状。显式新模式可经一次登记生成随机本机标识，按用户配置隔离，不采集设备序列号 | 未登记时只提供当前会话身份，不因只读查询创建配置。配置复制、主机克隆或重装须重新确认。同一台主机的不同执行用户另分采集范围 |
| `container` 容器 | 已核实引擎身份、存储域、权限域和完整容器 ID，附创建时间、基础镜像标识作复核证据 | 改名不换身份，同名重建换身份。重启不换容器 ID，但启动时间改变应让旧写计划过期。Context 仅作入口 |
| `image` 镜像 | 首选选定平台的清单摘要与操作系统、架构、变体。按存储域另记本地副本。只有本地 image ID 时标成局部身份 | 标签可变，索引可能指向多个平台。配置摘要不能冒充清单摘要。相同内容可在不同引擎各占一份，删除计划必须绑定实际库和标签引用 |
| `vm` 虚拟机 | 平台域、实例原生唯一标识与可验证的创建代次，辅以磁盘关联和已信任的主机密钥 | 名称、IP、客户机内部 machine-id、单一 SSH 密钥均不足以排除克隆。只有名称时限单次盘点，不能宣称同一实例前后差异。快照还原后重新核实时间线 |
| 平台管理的 Linux 用户空间 | 若不能证明是独立虚拟机，记录平台子实例和实际共享方式 | OrbStack Machine 可在虚拟机管理视图分组，返回 `isolation=shared_kernel`，要求独立内核的任务不能分配给它。详见[附录甲](#vm) |

下表建议按这些信息区分目标、环境和包实例。具体字段仅作示意。本机已有字段保持原义，跨目标比较时须结合目标身份，不能只看包的标识。

| 键 | 建议组成和用途 |
| --- | --- |
| `targetId` | 类型、核实过的管理域、不可变对象身份。保存 `identityStrength` 为 `verified`、`session` 或 `unknown`。只有已登记且两次采集均核实为同一实例时才可延续历史。弱身份用随机会话标识隔离，不能跨次复用 |
| `environmentId` | 目标、适配器、环境种类、目标内真实安装根、解释器入口、用户安装域和目标架构。保留虚拟环境最后一级入口，避免两个 venv 链向同一 Python 时被合并 |
| `instanceId` | 目标、环境、生态及作用域、规范包名、版本、包架构和安装位置。位置未知时保留证据等级，多实例无法判别就禁止精确写操作。版本变化时实例键可变 |
| `comparisonKey` | 配对后的逻辑角色、生态、作用域、规范名称和安装层级。版本、路径、架构另作差异字段。这个键绝不能授权卸载 |
| `resourceId` | 存储域、对象类型及该域内物理标识。镜像内容哈希、挂载别名、用户空间路径分别存关系。不要把“同内容”当作“同一块盘” |

这样即使 A 和 B 的路径和架构相同，也能区分两份安装，同时仍可按项目角色对齐 numpy。依赖图、缓存、重复安装建议、环境登记和清单映射都按目标隔离。建议保留现有本机登记簿的用途，避免旧程序把其他目标的路径当成本机路径。目标登记的具体存储方式另行设计。

### 5.4 一次采集必须带回什么

- 目标事实包括时间、系统和发行版、内核和用户空间架构、执行用户与有效权限、工作目录、允许读取的根、工具实际路径、管理器版本、挂载类型和采集源。只取必要变量解析后的非敏感事实，不采集完整环境。
- 文件访问使用带目标归属的路径。目标内 `/app`、`~/`、相对路径只在目标内解析。缺少目标用户或工作目录就拒绝展开。检查真实父目录、链接、挂载边界和访问权限。读取跨界链接须有明确授权，受限通道无法保证时报告不可用。
- 每次多步采集开始和结束都复核端点、对象代次、启动时间、有效用户与挂载。任何一项变化都使受影响批次不完整，不能作为下一次写操作基线。没有原子视图时必须记录采样窗口。前后核对不能代替读取前的授权与绑定。
- 目标内进程只统计允许范围内的名称和资源，禁止收集完整命令行。批量操作按目标限制并发、总时间、每条输出和总读取字节。超时、取消和截断分别记录。取消要停止发新请求并关闭本地通道，目标执行状态无法确认时保留 `outcome_unknown`，禁止自动重试写入。
- 数据按 `observed`（直接观测）、`inferred`（推断）与 `unknown`（未知）标来源。SBOM 或外部快照记为 `source=imported`，保留生产工具、版本、内容摘要、采集时刻和范围，区分“文件如此声明”与“当前系统已核实”。

<a id="cli"></a>

## 6　CLI、错误与兼容设计

### 6.1 交互示例

以下是**拟议命令**。`targets` 列登记信息，`--probe` 只探测明确选中的、已授权且允许探测的端点。环境变量和快照中的地址都不能创建新授权。容器组接受 `--context`，虚拟机组接受 `--manager`。跨模块命令统一接受 `--target`。默认本机行为不变。

临时查看可以跳过登记。以下以需要长期追踪的容器为例，用户先选定本地连接配置和要追踪的实例。`targets register --context desktop-linux` 只预览本地配置、请求的权限和可能的唤醒风险，不能据此声称已确认引擎身份。用户明确授权这一次连接且运行条件满足后才读取实际身份，展示差异。再次核实无变化，使用 `--apply` 才把非敏感绑定写入本机登记簿。也允许只授予本次观测、不保存配置。目标内执行和写入另行授权。[Docker 连接配置查看接口](https://docs.docker.com/reference/cli/docker/context/inspect/)

```bash
# A 阶段的候选入口，假设已授权并确认运行中
sweep-pkg targets --json
sweep-pkg targets --probe --context desktop-linux --json
sweep-pkg targets --probe --manager lima --json
sweep-pkg targets inspect docker:desktop-linux/backend --json
sweep-pkg container list --context desktop-linux --json
sweep-pkg container inspect backend --context desktop-linux --json
sweep-pkg vm list --manager lima --json
sweep-pkg vm inspect ubuntu-dev --manager lima --json
# 以下两项还要求获准运行可信工具，跨环境配对不唯一时只列候选
sweep-pkg list --target docker:desktop-linux/backend --provider pip --env-path /opt/venv --only-env-path --json
sweep-pkg compare host vm:lima/ubuntu-dev --provider pip --json

# 逐阶段开放，未通过能力检查时拒绝执行
sweep-pkg container stats backend --context desktop-linux --json
sweep-pkg image list --context desktop-linux --json
sweep-pkg image inspect python:3.13 --context desktop-linux --platform linux/arm64 --json
sweep-pkg image layers python:3.13 --context desktop-linux --platform linux/arm64 --json
sweep-pkg image diff backend:v1 backend:v2 --context desktop-linux --platform linux/arm64 --json
sweep-pkg vm stats ubuntu-dev --manager lima --json
sweep-pkg list --target image:python:3.13 --context desktop-linux --platform linux/arm64 --json
sweep-pkg deps numpy --target docker:desktop-linux/backend --json
sweep-pkg graph --target vm:lima/ubuntu-dev --json
sweep-pkg disk /app --target docker:desktop-linux/backend --json
sweep-pkg reclaim --target vm:lima/ubuntu-dev --json
sweep-pkg snapshot save before.json --target docker:desktop-linux/backend --provider pip --json
sweep-pkg snapshot save after.json --target docker:desktop-linux/backend --provider pip --json
sweep-pkg snapshot diff before.json after.json --json
sweep-pkg compare docker:desktop-linux/backend vm:lima/ubuntu-dev --json
sweep-pkg manifest check packages.json --target vm:lima/ubuntu-dev --json
sweep-pkg ops install pandas --provider pip --env /opt/venv --target docker:desktop-linux/backend --json
```

- `docker:backend`、`vm:ubuntu-dev` 只在已允许范围内唯一时成立。多个匹配返回 `ambiguous_target` 和脱敏候选。允许使用 `id:<完整标识>`，从已登记来源核对。展示用短 ID、同名项目、标签或缓存条目不能直接授权写入。
- 只按第一个类型前缀拆分。`image:` 后的仓库端口、层级、标签和摘要原样交给镜像引用解析器，端点和平台独立传参。平台有多个候选时列出选择，禁止默认使用 Mac 自身架构。解析不到本地镜像不触发下载。
- 目标内路径包括 `disk` 的目录、`--root`、`--env-path`、`--env`。`snapshot save` 输出、`diff` 输入、`manifest` 文件及审计目录属于控制端。快照文件不能指定实时连接。`doctor --snapshot` 遇到新快照必须重新选择并验证原目标才能检查实时路径，无法验证时仅可离线查看证据。
- 当前 Docker Context（连接配置）可能被 `DOCKER_HOST`、`DOCKER_CONTEXT` 或显式参数改变。先在本地确定有效配置，冲突即报错。固定端点，不切换全局 Context。远程及转发来源不明的端点只显示候选。详见[附录乙](#container)。

### 6.2 能力、可用性与结果分开报告

一台停机虚拟机可能支持开机、能够查看配置、暂时无法扫描包。建议以“目标 × 动作 × 范围”为单位，分别记录以下字段，避免用一个布尔值混淆。

| 字段 | 建议值与解释 |
| --- | --- |
| `support` | `supported`、`partial`、`unsupported`、`unknown`。例如能列包但无法读元数据时，列包与依赖两项分别报告 |
| `availability` | `ready`、`not_probed`、`tool_missing`、`target_stopped`、`permission_denied`、`connection_failed`。记录原因来自控制端、平台还是目标内 |
| `outcome` | `complete`、`partial`、`failed`、`not_run`。失败原因另记 `scan_failed`、`timeout`、`cancelled`、`truncated`、`malformed_output` 等 |
| `coverage` | 保存已请求、实际探测及遗漏的适配器、用户、环境根和采集方式，分别记录包、依赖、文件、资源是否完整。严格模式按请求维度判定 |
| `incomparable` | 保存维度、原因、受影响的一侧和范围。保留本机 `diff` 的原因取值。仅在目标比较文档中考虑增加 `identity_unverified`、`target_changed`、`storage_changed`、`scope_mismatch`、`ambiguous_mapping`、`evidence_missing` 等新格式原因 |
| `error.code` | 选择和执行错误还包括 `target_not_found`、`ambiguous_target`、`unsupported_capability`、`remote_not_authorized`、`impact_unknown`、`plan_stale`、`outcome_unknown`。提供可采取的下一步，不附原始输出 |

下面两段是 JSON（结构化数据）示例，展示候选字段。D28 只确定统一 v2 和快照类型规则。第一段是连接中断时的结果。例中身份来自上次登记，未完成实时复核，不能当作有效的当前快照。缩写的标识仅供阅读。

```json
{
  "schemaVersion": 2,
  "kind": "target_scan",
  "generatedAt": "2026-12-12T08:00:00Z",
  "tool": {"name": "sweep-pkg", "version": "0.4.0"},
  "target": {
    "kind": "container",
    "targetId": "t-A",
    "identityStrength": "unknown",
    "verifiedNow": false
  },
  "capabilities": [
    {"action": "packages.list", "support": "supported", "availability": "connection_failed"}
  ],
  "scope": ["pip"],
  "roots": ["/opt/venv"],
  "outcome": "failed",
  "coverage": {"packages": "not_run", "dependencies": "not_run"},
  "error": {"code": "connection_failed", "origin": "manager", "action": "check_endpoint"}
}
```

下面给出成功时的字段片段，展示实例与观测来源的关系。示意采用短标识，真实文档保留完整标识。`dependencies` 未出现且覆盖为 `not_run` 时，消费方不能生成零依赖结论。

```json
{
  "schemaVersion": 2,
  "kind": "target_snapshot",
  "generatedAt": "2026-12-12T08:05:00Z",
  "tool": {"name": "sweep-pkg", "version": "0.4.0"},
  "collector": {"os": "macOS", "arch": "arm64"},
  "target": {
    "targetId": "t-A", "kind": "container", "identityStrength": "verified",
    "verifiedNow": true, "generation": "g1", "os": "linux", "arch": "x86_64"
  },
  "scope": ["pip"],
  "roots": ["/opt/venv"],
  "role": "project-test",
  "outcome": "complete",
  "coverage": {"packages": "complete", "dependencies": "not_run"},
  "providers": [{
    "id": "pip", "displayName": "pip (Python)", "status": "ok", "complete": true, "scanDurationMs": 64,
    "environments": [{
      "id": "e-A", "label": "project-test", "kind": "venv", "executablePath": "/opt/venv/bin/python",
      "rootPath": "/opt/venv", "status": "ok", "complete": true, "scanDurationMs": 58
    }],
    "packages": [{
      "name": "numpy", "version": "2.2", "environmentId": "e-A",
      "instanceId": "p-A", "source": "pip_list", "evidence": "observed"
    }]
  }]
}
```

只有在指定范围可访问、命令成功并且格式有效且完整时，`packages: []` 才能解释为确认没有包。没有请求的数据省略，未知的可选数值省略并另记原因，当前不可访问时不返回假空集合。一个环境失败且另一个成功时，保留成功部分，按环境给出缺口。目标级失败不能覆盖已有有效快照。可以独立保存失败报告供审计。

### 6.3 D28　统一 JSON v2（已确认，待实现）

本机和显式目标共用一套环境、软件包、依赖数据模型与比较逻辑。文件读取方同时检查 `schemaVersion`（结构版本）和 `kind`（文档类型）。按[既有 JSON 版本规则](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/spec/json-output.md)保留已有字段的含义、取值范围和排序。目标相关的新状态或原因不扩充原有枚举。

| 调用或输入 | 行为 |
| --- | --- |
| 未指定目标的原本机命令 | 保持 v2、文档类型、标识、扫描范围、默认路径和退出码。不额外连接引擎或登记目标。保存的快照为 `snapshot`，保存结果摘要仍为 `snapshot_saved` |
| 显式选择目标，含显式本机 | 保存的快照为 v2 的 `target_snapshot`，`target` 必填。每次只记一个目标。镜像首轮只查看身份和平台，无包快照承诺 |
| 两份历史 `snapshot` | 继续按现有规则比较 v1 和 v2 快照。缺少目标身份的旧文件不能证明当前本机身份 |
| 涉及 `target_snapshot` 的比较 | 依据文件中采集时的登记与复核证据判断是否来自同一实例，再比较共同覆盖范围。离线比较不触发连接。混读历史快照且无法证实目标相同时报告不可比。另行明确项目角色后，可对照不同目标的清单 |
| 不支持的类型、缺少必填字段或类型与字段矛盾 | 拒绝读取。例如新读取器识别出 `snapshot` 携带 `target` 时应报错。禁止删除目标、改写类型或改用本机重试 |

`snapshot diff`、`graph --diff` 等文件入口即使没有目标参数也要检查两份输入。文件本身不授予实时连接和写入权限。现有 Agent Skill（工具使用说明）的调用保持不变。其他目标文档的类型和字段仍是候选方案。

**旧版验证。** 使用本地 v0.3.0 调试构建和临时模拟文件，`doctor --snapshot`、`snapshot diff`、`graph --diff` 均接受仅多出 `target` 的 `snapshot`。改变本机临时文件是否存在，`doctor` 报告的问题数随之变化。改用 `target_snapshot` 后，三个入口均以退出码 1 拒绝读取。仍需测试新版读写与混合比较，第三方程序须单独核对。

退出码仍使用 0、1、2。旧行为遵守[现有 CLI 约定](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/doc/spec/cli.md)。对新命令建议采用以下规则。查询完成、得到部分结果或已明确标记不可比可返回 0，调用方还须看覆盖和原因。`--strict` 对请求范围内失败、缺能力、遗漏或不可比返回 1。整个选定目标不可达、必需能力不可用、身份拒绝、被拦截的执行和未验证的写入返回 1。参数格式、互斥选项和未知适配器返回 2。有效的演练可返回 0 并明确 `executable=false`。解析完成后的运行错误在 `--json` 下只向标准输出写一份脱敏文档，参数解析失败沿用标准错误。

<a id="matrix"></a>

## 7　现有功能如何跨环境复用

本机列为代码现状。其他三列均为规划上限，不是已实现承诺。**复用**指拿到完整数据后可直接使用算法，**适配**指必须先改采集或执行，**静态**只说明可观察的文件或元数据，**关闭**表示该目标没有相应语义或当前不值得开放。

| 命令 | 当前本机 | 运行中 Linux 容器 | 已有 Linux 虚拟机 | 镜像 |
| --- | --- | --- | --- | --- |
| `providers` | 查工具路径 | 适配目标用户和工具 | 适配非登录环境 | 静态列可识别生态，不能证明命令可运行 |
| `list` | 七适配器 | 适配批量包清单 | 适配，复用同一解析器 | 静态包数据库和清单 |
| `search` | 名称过滤 | 复用，标范围 | 复用 | 复用，区分已装与声明 |
| `deps` | 四生态 | 适配元数据和系统依赖 | 同容器，保留用户边界 | 静态声明，条件边可未知 |
| `graph` | 图、集群和差异 | 复用图，隔离目标 | 复用图，供养关系限本机事实 | 静态有证据的边 |
| `duplicates` | 多环境建议 | 限同目标同用途，禁跨挂载移除 | 限同一台及用户 | 仅提示多副本，关闭删除建议 |
| `doctor` | 路径与断链 | 在目标命名空间验证 | 在 Guest 内验证 | 静态检查合并根，外部挂载未知 |
| `size` | 文件归属与闭包 | 分基础、可写、挂载 | 仅 Guest 已分配量 | 静态逻辑大小与层贡献 |
| `disk` | 语义目录树 | 适配目标文件树，默认止于挂载 | 适配共享目录和挂载 | 静态合并树，另看原始层 |
| `caches` | 包与 AI 缓存 | 适配实际用户和缓存挂载 | 按用户范围扫描 | 静态识别残留与隐藏层 |
| `artifacts` | 项目产物 | 显式根，工作区可能持久 | 显式根，核对共享 | 仅推断构建残留 |
| `memory` | 单次系统与进程采样 | 适配控制组，区分限额 | 内部与管理器分别给数 | 关闭，无运行态 |
| `reclaim` | 只读聚合 | 按对象与引用建议 | 区分 Guest 和宿主 | 仅估算引用释放与重建潜力 |
| `snapshot` | 默认 `snapshot`，显式本机用 `target_snapshot` | `target_snapshot`，先验身份 | `target_snapshot`，弱身份限观察 | 内容快照，版本间用比较 |
| `manifest` | 导出、检查、同步 | 已装状态映射到项目，受控补装 | 目标内映射，受控补装 | 导出与检查，生成重建建议 |
| `ops` | 原生包操作 | 后期仅受管可信环境 | 后期须有强身份与权限 | 关闭，禁止直接改层 |
| `link` | 检查与受控修复 | 先检查，通用修复暂缓 | 先检查，需原子能力再写 | 仅静态断链线索 |
| `env` | 本地登记、检查与移除 | 按目标登记虚拟环境，短命容器默认临时 | 登记与平台身份绑定 | 只描述发现的根，关闭激活和登记写入 |
| `worktrees` | Git 工作树安全审计 | 显式工作区，跨挂载不建议删除 | 同左，禁止扫描本机自动根 | 缺真实仓库上下文时关闭 |
| `completion` | 本机补全脚本 | 只补本地已知候选 | 同左 | 同左，不因补全访问网络 |

停止的容器或虚拟机仅展示平台能读到的配置、引用及明确标注时间的旧观察。内部命令返回 `target_stopped`。暂停、恢复中、迁移中或未知状态也不能按正常运行处理。离线归档必须作为单独输入。

<a id="lifecycle"></a>

## 8　管理对象与生命周期

平台明细见[虚拟机双表](#vm)与[容器矩阵](#container)。D31 已确定优先管理已有虚拟机。平台负责创建和运行虚拟机，SweepPkg 按权限读取状态与环境信息。下表列出长期候选能力，涉及变更的操作均须另行评估。平台存在某条命令，不能推出 SweepPkg 已具备安全调用条件。

| 对象 | 首先查询 | 受控变更顺序与限制 |
| --- | --- | --- |
| 单个容器 | 全部状态、完整 ID、镜像身份与引用、创建和启动时间、资源约束、端口和网络、挂载及只读性。按需单次 CPU、内存、可写层、文件变更和有界日志 | 先验证已有单实例启停和正常退出。重启、暂停与恢复分别检查状态和平台支持。创建必须固定镜像、用户、网络、资源与挂载，不隐式拉取。删除须先列丢失数据、独立授权，不连带卷。无法排除重绑定竞争的操作只给建议 |
| Compose 项目 | 按项目、服务、副本关联，显示同组影响。单个容器计划始终绑定当前实例 | 不自动扩展到项目重建、缩放、网络、卷、整组启停或下线。受项目配置管理时优先建议修改源配置。替换实例后旧计划失效 |
| 镜像 | 本地列表、标签、内容与平台、构建历史、各层、引用它的运行与已停容器 | 先导出指定归档到明确路径。拉取要单独授权网络与下载量，导入要检查标签冲突。新增或移动标签、移除标签、删除最后引用分列影响，不能顺带清理共享数据。内容更新只能构建新镜像 |
| 已有虚拟机 | 登记、运行状态、虚拟处理器、内存、虚拟磁盘配置及用量、网卡、共享目录、快照和克隆引用 | 后续若接入启停、重启、暂停或恢复，须经原平台执行。创建与克隆仍由原平台负责。系统快照创建、恢复、删除分别授权。移出登记、销毁实例、删除磁盘互不隐含。接管平台管理的底层虚拟机默认关闭 |

依据包括 [Docker 容器命令集](https://docs.docker.com/reference/cli/docker/container/)、[创建时默认拉取策略](https://docs.docker.com/reference/cli/docker/container/create/)、[Docker 镜像命令集](https://docs.docker.com/reference/cli/docker/image/)、[平台选择限制](https://docs.docker.com/reference/cli/docker/image/inspect/)及附录所列厂商接口。日志仅允许显式、限时限量、授权查看，默认不采集、不存原文。构建历史也可能含参数和敏感内容，仅保留必要字段。

<a id="packages"></a>

## 9　Linux 软件包与项目依赖

建议先读 Debian/Ubuntu 的 dpkg 数据，随后验证 Alpine 的 APK。每个生态只登记一次，避免把 APT 和 dpkg、DNF 和 RPM 的同一份安装统计两遍。建议适配器 ID 为 `dpkg`、`apk`、`rpm`、`pacman`。读取数据库和发起事务的工具分别记录，缺少写入工具不影响已证实的只读结果。

| 生态与官方依据 | 已装、版本、主动安装 | 依赖、反查、文件和大小 | 变更能力与静态扫描 |
| --- | --- | --- | --- |
| Debian / Ubuntu [dpkg-query](https://manpages.debian.org/trixie/dpkg/dpkg-query.1.en.html)、[apt-mark](https://manpages.debian.org/trixie/apt/apt-mark.8.en.html) | 过滤安装状态，保留带 epoch（版本优先级前缀）、修订号、架构的完整版本。APT 的 manual、auto 标记需另取，缺失时未知。hold 是保持状态 | [依赖、替代、虚拟包和架构条件](https://www.debian.org/doc/debian-policy/ch-relationships.html)需区分，结合[正反向查询](https://manpages.debian.org/trixie/apt/apt-cache.8.en.html)与当前安装集。`-L/-S` 查文件，Installed-Size 只作元数据 | [apt-get](https://manpages.debian.org/trixie/apt/apt-get.8.en.html)支持安装、升级、移除与自动清理，先做模拟、核实额外变更。静态读 `var/lib/dpkg/status` 或分片、文件清单及可用的 APT 状态 |
| Alpine [apk-tools](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk.8.scd) | 按版本探测 [query](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk-query.8.scd) 或 [info](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk-info.8.scd)，保留发行修订号和架构。[world](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk-world.5.scd) 表达约束，不能简单等同于用户逐包安装历史 | `info` 可取依赖、反向关系、文件列表、文件所有者与安装大小。约束或虚拟提供者不唯一时保留候选，不能猜实际边 | add、upgrade、[del](https://github.com/alpinelinux/apk-tools/blob/master/doc/apk-del.8.scd) 修改约束并可能连带改变依赖。按求解结果预览，不能机械复制 apt 的自动移除。静态核对 `lib/apk/db/installed` 和 `etc/apk/world`，按实际格式取证 |
| Fedora 等 [RPM](https://rpm.org/docs/6.0.x/man/rpm.8) / [DNF5](https://dnf5.readthedocs.io/en/latest/commands/repoquery.8.html) | 已装清单保留名称、[完整版本三段](https://rpm.org/docs/6.0.x/man/rpm-version.7)与架构。DNF 的 userinstalled 和原因需相应状态，不假设 RPM 数据库能证明 | Requires、Provides、whatrequires 处理能力依赖，`-ql/-qf` 查文件与归属。标称大小需复测。弱依赖和同名多架构单列 | [DNF5 命令](https://dnf5.readthedocs.io/en/latest/commands/index.html)及[自动移除](https://dnf5.readthedocs.io/en/latest/commands/autoremove.8.html)按版本验证，DNF4 另测。静态数据库路径及后端不一，先导入扫描器结果 |
| Arch [Pacman](https://man.archlinux.org/man/pacman.8.en) | `-Q` 已装，`-Qe/-Qd` 分显式和依赖。保留完整版本、架构 | `-Qi` 查依赖和被依赖，`-Ql/-Qo` 查文件。元数据大小单列，反向图须包含可选依赖语义 | 同步安装、系统升级、移除分别处理。`-Qdt` 只作孤立候选，先审查级联结果，不自动批删。静态读 `var/lib/pacman/local` 下的记录 |

静态路径可交叉核对 [Syft 支持的生态与证据文件表](https://oss.anchore.com/docs/capabilities/all-packages/)。所有生态统一把文件清单与本次实际测量分开。逐文件取已分配块并按物理身份去重，无法读取、脚本生成文件、多个包共有文件及跨挂载路径单列。包管理器给出的大小不等于可回收量。读模式禁止联网刷新索引、修复数据库或执行安装脚本。只有能证明原生模拟不会越权修改目标时才运行模拟，否则只输出本地构造的意图。

### 全局工具、虚拟环境和项目要分开

- [当前 npm](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Providers/NpmProvider.swift#L29-L34) 调用 `ls -g --depth=0` 和 `root -g`，只覆盖全局顶层。[npm ls](https://docs.npmjs.com/cli/v11/commands/npm-ls/)对全局与项目有明确区分。后续以获准工作目录为范围，拆开 `package.json` 的直接声明、[锁文件解析树](https://docs.npmjs.com/cli/v11/configuring-npm/package-lock-json/)和实际安装树。保留工作区、多版本嵌套、开发依赖、可选依赖和对等依赖。不能把项目包补到全局。
- [当前 pip](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Providers/PipProvider.swift#L29-L35) 能列选定解释器所见包，[元数据读取](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Analysis/DependencyCollector.swift#L176-L239)可拿部分直接关系。[pip inspect](https://pip.pypa.io/en/stable/cli/pip_inspect/)可提供环境报告，[RECORD](https://packaging.python.org/en/latest/specifications/recording-installed-packages/)可给出文件线索。安装状态不等于 `pyproject.toml` 或锁文件意图，环境标记、额外功能、编辑安装和用户目录可能影响结果。系统受[外部管理标记](https://packaging.python.org/en/latest/specifications/externally-managed-environments/)保护时只建议创建或选择虚拟环境。
- 系统包安装了 Python 模块时，记录“由哪个系统包提供”与“哪个解释器可见”两种关系，只在同一文件证据下合计一次。图中没有反向边并不能证明用户主动安装或卸载安全。

<a id="image"></a>

## 10　镜像静态分析与比较

### 10.1 D33　镜像深度分析分三步推进（已确认，待实现）

OCI（开放容器倡议）的[镜像索引](https://github.com/opencontainers/image-spec/blob/main/image-index.md)可包含多个平台及其他描述项。[单平台清单](https://github.com/opencontainers/image-spec/blob/main/manifest.md)引用配置和有序文件层。v0.4.0 仅查看本地镜像的身份、平台和基础元数据。后续按以下顺序开展深度分析，三个阶段均不执行镜像内程序。

1. **导入已有 SBOM（软件物料清单）。** 记录生成工具、来源、扫描范围、镜像摘要与平台。只比较共同覆盖的包、版本和有记录的依赖。清单无法对应到指定镜像时，只展示清单本身的声明。没有清单时保留可核实的镜像元数据。
2. **按实际缺口评估 Syft。** 若用户经常缺少清单或现有清单覆盖不足，评估调用用户已安装的 Syft（软件包扫描工具）。先确认能否补足缺口及本地执行条件。导入 Syft 生成的文件无需调用 Syft。此次决定不授权安装或调用工具。
3. **必要时静态解析镜像层。** 若仍无法确定文件来源、各层大小和共享关系，再考虑自行读取镜像层。按内容标识核对同一存储范围的共享层，分别说明归档大小、可见文件大小和宿主实际占用。镜像层大小不能用来认定宿主释放了多少空间。

例如，两份清单都列出了 numpy，但只有一份记录了依赖。可以报告版本差异，依赖变化应标为无法比较。所选清单格式、外部工具接入和新增依赖仍需单独评估。

| 方式 | 已确认的价值 | 建议取舍 |
| --- | --- | --- |
| Docker Scout | [可利用已有证明或生成清单](https://docs.docker.com/scout/how-tos/view-create-sboms/)并[比较镜像](https://docs.docker.com/reference/cli/docker/scout/compare/)。[官方数据说明](https://docs.docker.com/scout/deep-dive/data-handling/)指出本地分析仍传输软件包标识与层摘要 | 允许导入已批准的结果，不默认调用在线分析。若仅看镜像软件包差异，已有 Scout 用户可直接完成 |
| Syft | [项目源码与 Apache-2.0 许可](https://github.com/anchore/syft)，可输出 Syft JSON、SPDX、CycloneDX 等清单格式。[目录和镜像默认采集对象不同](https://oss.anchore.com/docs/guides/sbom/catalogers/)，[配置](https://oss.anchore.com/docs/reference/syft/configuration/)有合并视图与所有层选项。[Debian 采集器源码](https://github.com/anchore/syft/blob/main/syft/pkg/cataloger/debian/cataloger.go)还处理 status 分片 | 推荐优先导入 Syft JSON，保留位置和关系。若未来获批调用用户已有工具，固定版本、显式本地输入、关闭网络扩展和更新，单独验证无外联。不得把扫描目录中的锁文件自动当已安装 |
| 自研 OCI 文件视图 | 可以核验可见文件、来源层、大文件和覆盖删除 | 仅在已有结果无法回答文件和空间问题时做。归档、压缩格式、安全边界和索引维护量大。缺少安全解码能力就明确拒绝，新增依赖另审 |

### 10.2 需要解析镜像层时的候选流程与证据边界

1. 明确归档种类和来源。Docker [save](https://docs.docker.com/reference/cli/docker/image/save/) 与 [load](https://docs.docker.com/reference/cli/docker/image/load/)面向镜像和标签。[container export](https://docs.docker.com/reference/cli/docker/container/export/)不含挂载卷内容，且被覆盖目录可能露出底层文件。[image import](https://docs.docker.com/reference/cli/docker/image/import/)从文件系统建立镜像。后三者的语义不能混用。
2. 选定平台，校验每个[描述符的类型、长度和摘要](https://github.com/opencontainers/image-spec/blob/main/descriptor.md)。区分归档中压缩内容摘要、[未压缩层 DiffID 与空历史项](https://github.com/opencontainers/image-spec/blob/main/config.md)。构建历史行数不能当文件层数量，历史命令不能直接恢复原 Dockerfile。
3. 按从底到顶的顺序建立受限虚拟目录索引，按 [OCI 层规范](https://github.com/opencontainers/image-spec/blob/main/layer.md)处理替换、`.wh.<名称>` 删除标记及 `.wh..wh..opq` 对下层子项的遮蔽。先作用于下层，再纳入本层条目，不能删掉本层新文件。分别保留合并后的可见文件和各层历史贡献。删除可见路径不让下层内容消失。
4. 按授权只读 [os-release](https://www.freedesktop.org/software/systemd/man/latest/os-release.html)、包数据库、Python 安装元数据、Node 包描述及已选文件元信息。拒绝绝对或越界归档路径、跨根链接、设备节点和异常重复条目，限制文件数、各层及总解压字节、嵌套深度和时间。符号链接仅记录，硬链接限已验证的内部引用。不能安全解析时保留已证实部分，不向宿主目录直接解包。[归档安全风险说明](https://docs.python.org/3/library/tarfile.html#extraction-filters)
5. 完全离线，不执行入口、构建指令、包管理器或镜像内程序。文件、命令历史、标签与清单描述均为不可信数据，不作为 Agent 操作指令。只保存允许的结构化字段。

| 直接事实 | 带依据的推断 | 不能从镜像确定 |
| --- | --- | --- |
| 清单声明的平台、文件层摘要和归档字节，合并树中的路径和逻辑大小、发行版文件内容、包记录的名称版本与可见位置 | 大文件是否属于缓存、可能的安装原因、条件依赖的潜在边、没有明确构建证明时的共同基础层 | 实际部署的用户、注入变量和卷、活动解释器、运行进程、宿主实际分配和释放量。缺数据库不等于空镜像 |

### 10.3 五种比较

| 比较对象 | 对齐方法 | 软件包、依赖、文件和空间如何解释 |
| --- | --- | --- |
| 任意两个镜像 | 选择各自平台和清单，标出发行版差异 | 比同生态的名称版本及能核实的边，文件比较路径、类型、摘要，层按集合差分。跨系统同名包仅列候选 |
| 同一标签的两个时间点或两个版本 | 保存解析当时的不可变摘要，不能事后把同一标签解析两次 | 给出升级、降级或仅版本不同，依赖边变化、内容变化和新增归档内容字节，实际传输量还取决于接收端缓存和传输记录。缺原摘要时不可追溯 |
| 基础与派生镜像 | 先核对构建证明或有序层前缀。共同层只能证明复用关系 | 列派生层增加、遮蔽、覆盖的文件及包变化。多阶段构建不能仅凭前缀还原来源 |
| 运行容器与原镜像 | 固定创建时的镜像 ID 和平台，核验到清单的对应关系，排除挂载遮蔽 | 结合[容器文件变更](https://docs.docker.com/reference/cli/docker/container/diff/)、当前盘点与镜像基线。区分可写层变化、卷内差异和不可见路径。缺基线时不给“由容器删除”的结论 |
| 本机开发与部署镜像 | 明确配对一个项目和运行角色，仅比共同覆盖范围 | 用锁文件、运行时、已安装依赖、可比产物摘要定位偏差。分别列主机分配与镜像归档大小，不直接相减 |

持久化时先生成补丁建议，分别指向 Dockerfile、项目声明、锁文件或开发容器配置。获批后由项目所有者或既有构建系统重建，记录新清单摘要并重新比较。不能依靠修改运行容器或重新打标签更新原镜像内容。

<a id="resource"></a>

## 11　统一资源分析

**每项资源都要有计量边界。** 同一个虚拟磁盘，宿主看到文件，Guest 看到文件系统，容器看到镜像层和挂载。只有同一个存储域、同一时刻与同一种单位下的不相交对象才能相加。

| 指标 | 定义与来源 | 主要误区 |
| --- | --- | --- |
| `logicalBytes` 逻辑量 | 普通文件长度，或显式标为虚拟容量的磁盘上限 | 稀疏文件容量不等于占盘 |
| `allocatedBytes` 分配量 | 文件系统已分配块或管理器实测，标明宿主、Guest 或引擎。原本机规则为 `st_blocks × 512` | 克隆、压缩和快照可能共享物理块，按文件去重不足以证明独占 |
| `sharedBytes` 共享量 | 在同一声明范围内被多个所有者引用的唯一对象字节 | 同层在不同引擎存储副本不能跨域扣重。软件依赖共享与物理共享分别命名 |
| `exclusiveBytes` 独占量 | 完整已知引用中仅归某一对象或选中集合所有的部分 | 独占仍可能被快照、租约或保留策略占用 |
| `estimatedReclaimableBytes` 预计可回收 | 针对确定的计划，移除最后一条有效引用且符合保留规则的可回收估计，附上下界和假设 | 数据所有权不清时排除。引用未知不给精确数字 |
| `hostFreedBytes` 宿主实释 | 同一个宿主文件系统操作前后可用字节变化，经稳定采样、确认归因后才填。另记有符号 `hostAvailableDeltaBytes` 和采样窗口 | 有并发噪声、延迟回收或只有 Guest 数据时省略释放量并说明原因，可用量下降也要如实保留 |

另存 `blobBytes`（归档内容字节）、`metricSource`、`storageDomain`、`sampledAt`、`precision` 和 `coverage`。同域同一来源可以报告观测总量与未能归属部分。无法得到互斥对象时优先显示上级实测总量，下级只解释组成，不能强行分摊。

```mermaid
flowchart TB
  Host["宿主文件系统总量"] --> Disk["虚拟磁盘及其快照链"]
  Host --> Project["本机项目目录"]
  Disk --> Engine["Guest 内引擎存储"]
  Disk --> Guest["Guest 其他文件与缓存"]
  Engine --> Base["共享基础层，只计一次"]
  Engine --> RW["容器可写层"]
  Engine --> Volume["持久卷"]
  Engine --> Build["构建缓存"]
  A["容器 A"] -.-> Base
  B["容器 B"] -.-> Base
  A -.-> RW
  A -.-> Volume
  A -.-> Project
  Guest -.-> Project
  Build -.-> Base
```

图中实线表示包含，虚线表示使用或共享。以 Docker Desktop 一类虚拟化后端为例，真实位置由管理器证据决定。Linux 原生引擎可能直接位于宿主文件系统。

- **合计方法。** 为每个存储域建立对象与引用表，记录 `contains`、`references`、`mountedFrom`、`backedBy` 关系。先选宿主或目标视角，再取互不包含的计量对象集合。同域按完整物理键取并集。无稳定键的总量单列。对一组删除计划一次性模拟引用变化，仍被任意镜像、停止容器、快照或构建缓存引用就不算释放。禁止相加每个对象单独给出的“共享量”。
- **算例，非实测。** 仅看同一引擎的镜像 A、B，两者共用 600 MiB，各自另有 100 与 200 MiB。唯一量为 900 MiB，移除 A 最多影响 100 MiB。扩展到整个引擎后，若这 100 MiB 还被构建缓存引用，候选为 0。若上述内容位于宿主已分配 4 GiB 的虚拟磁盘，宿主这部分只记 4 GiB。Guest 删除 1 GiB 后宿主尚无可验证采样，实释为未知。MiB 和 GiB 分别为 2 的 20 次方和 30 次方字节。
- **交叉核对。** [system df](https://docs.docker.com/reference/cli/docker/system/df/)与 [buildx du](https://docs.docker.com/reference/cli/docker/buildx/du/)分别提供引擎与构建器视角。核对构建器、存储和共享标记，不能把两份合计相加。稀疏磁盘、基础盘、差分盘和系统快照按引用链归属，运行中用管理接口，避免[读取并发修改中的磁盘](https://www.qemu.org/docs/master/tools/qemu-img.html)。[Docker Desktop 的回收可能延迟](https://docs.docker.com/desktop/troubleshoot-and-support/faqs/macfaqs/)。不自动压缩磁盘或触发清理。
- **内存与处理器。** 容器优先用管理接口或 [cgroup v2](https://www.kernel.org/doc/html/latest/admin-guide/cgroup-v2.html)（Linux 进程资源控制组）的 `memory.current`、`memory.max`、`cpu.stat`。CPU 占比注明两次采样间隔、核数和分母。无限制不是 0。[Docker CLI 会扣除部分缓存，API 给原始值](https://docs.docker.com/reference/cli/docker/container/stats/)。VM 配置上限、宿主进程占用与 Guest 内存分列。暂停或停止时不展示伪造的即时 0。镜像无内存指标。
- **未来 SwiftUI。** 顶部切换“宿主实际占用”和“目标内部组成”。宿主树只显示一次虚拟磁盘和共享项目目录。点选容器时高亮使用的层与挂载，侧栏列所有使用者、证据与改动后是否保留。未知量显示“未取得”及原因。把预计可释放和操作后实测分栏，禁止把下层明细再次填入宿主总计。

<a id="compare"></a>

## 12　跨环境比较与迁移

### 12.1 两个问题，两种结果

下图适用于涉及显式目标快照的比较。两份原本机快照仍沿用第 6.3 节的兼容规则。`snapshot diff` 回答“同一目标在一段时间内发生了什么”。`compare` 回答“两个角色为同一工作提供的能力有何差异”。前者可以报告增删，后者报告左侧独有、右侧独有、版本不同、条件不同、匹配歧义和证据不足。两者都保留实际观察到的运行环境，不自动推断谁对谁错。

```mermaid
flowchart TD
  I["两份证据与明确的比较意图"] --> K{"同目标时间比较？"}
  K -->|是| V{"已登记且两次均核实为同一实例？"}
  V -->|否| N["不可比并说明原因"]
  V -->|是| E["按适配器和目标内环境对齐"]
  K -->|否| R["按项目角色、生态与安装层级配对"]
  R --> A{"匹配唯一或已人工确认？"}
  A -->|否| U["列候选，等待映射"]
  A -->|是| C["按不含版本和物理路径的逻辑包键配对"]
  E --> F{"对应维度证据完整？"}
  C --> F
  F -->|否| N
  F -->|是| O["按所选意图输出差异与依据"]
```

1. 固定左右采集时间、系统、架构、用户、适配器、运行时、环境根、项目角色、扫描器版本与维度。涉及目标快照的前后比较只采用采集时记录的登记和复核证据。离线比较不联系目标，身份可核实时再逐环境处理。范围缩小时只比较仍有可靠交集的部分。遇到重建、还原或存储切换，相关时间线中断。每一边都不支持的生态也应在覆盖表中可见。
2. 跨目标先按用户明确的项目及环境角色配对。例如两个工作区里的测试虚拟环境。没有显式映射时只接受共同范围内唯一、可解释的组合。两个 Python 3.12 候选不能靠路径最相似自动选择。用[Python 包名规则](https://packaging.python.org/en/latest/specifications/name-normalization/)归一名称，npm 保留作用域，系统包保留发行版、包架构与多架构实例。重复项按多重集合处理。
3. 分维度报告系统与发行版、CPU、运行时、包版本、直接和传递依赖、可执行路径、配置白名单、工作区文件与资源。比较直接边后再计算传递影响。缺任一版本的必需元数据就标记边不可比，不能把未采集当作空依赖。未实现原生版本顺序时只说版本不同。架构或系统库不同须单列二进制适用性未知，不能只看包版本。
4. 文件仅对齐获准项目根下的相对路径，记录类型、大小、链接和必要的内容摘要。排除凭据、会话目录和未经同意的挂载。只有长度和修改时间相同不足以证明内容相同。长扫描记录起止时间和可见并发写入，不能宣称全系统瞬时一致。配置仅比较明确批准的非敏感值或是否设置，密钥内容及其可猜测摘要都不导出。

| 场景 | 对齐和结果重点 |
| --- | --- |
| 本机与容器 | 本机项目 venv 对应镜像运行角色，分辨缺包、解释器不同与绑定目录覆盖 |
| 本机与虚拟机 | 对照同一项目及用户角色，区分本机路径差异、Guest 独有工具和两端实际共享的工作区 |
| 容器与虚拟机 | 区分用户空间发行版、内核、系统库与运行时，同名系统包不能直接当作等价 |
| 两个容器 | 对齐同一服务角色，比基础镜像、可写层以及挂载导致的可见差异 |
| 两台虚拟机 | 对齐模板和运行角色，分别记录实例、共享盘、克隆来源与包差异 |
| 两个镜像 | 先固定两边平台，再按第 10 节比较最终状态与历史层 |
| Agent 任务前后 | 核验相同对象和观察窗口，关联操作回执，单列并发变化与无法归因项 |
| 开发与部署 | 区分开发依赖和生产必需项。缺少仅测试使用的包可以符合预期，不自动补装 |

**示例，以下数字为构造数据。** Mac arm64 的 `/repo/.venv` 与 Linux x86_64 的 `/opt/venv` 已映射为同一测试角色。两边 Python 3.12，numpy 分别为 2.1 和 2.2。正常输出为 1 个版本差异、路径和平台各 1 项差异、二进制可移植性未验证，包级新增和删除均不生成。若右侧只能读取名称，版本结论改为证据不足。若同一容器前后第二次失联，则变化列表为空、对应范围不可比，不能显示“没有变化”。

### 12.2 Manifest 迁移

Manifest（环境清单）承载期望状态。保留当前显式安装优先、默认只补缺失和受支持时才锁定版本的原则。扩展清单按来源快照、项目角色、安装层级、平台约束、包来源和证据质量记录。源路径只是定位线索，目标可执行程序必须来自当前已授权采集。

| 目标核对结果 | 处理方式 |
| --- | --- |
| 同生态、角色和平台条件匹配，目标完整发现 | 已满足则无动作，缺失则生成原生补装预览。版本不一致单列，必须明确选择才升级 |
| 例如在 Mac 通过 Homebrew 获得的工具要迁到 Ubuntu | 不把同名字符串自动映射为 APT 包。列出工具需求、候选及依据，等待明确映射 |
| Python 版本、架构或系统库不同 | 校验目标可取得的制品及约束。不能推断二进制可运行，不能直接复制 venv 或 `node_modules` |
| 缺环境、多个候选、工具不可用或扫描不全 | 分别给出缺环境、歧义、不支持或未知。不得自动创建、换安装器、换到全局或调用本机 |
| 目标为镜像或持久化来自项目配置 | 只给出声明和重建补丁建议。必须在新目标再扫描，比较未解决项，并关联原清单摘要 |

迁移完成以新采集的目标状态满足**明确映射的约束**为准。命令退出成功只证明该步骤结束。剩余手工项和不可比项保留，撤销与恢复按原项目版本管理或平台备份策略单独处理。

<a id="safety"></a>

## 13　安全与权限

### D32　跨目标写入须核对已批准的计划（已确认，待实现）

新目标默认仅演练。用户批准的是演练中列出的具体操作和影响范围。执行时必须显式指定 `--apply`，并在写入前核对获批计划。高风险操作须说明风险并取得单独授权。必要的前后快照、执行回执和失败记录仍须保留。

| 执行前的核对结果 | 处理方式 |
| --- | --- |
| 计划、目标实例和端点、实际用户及权限、挂载和影响范围一致 | 其他授权与审计条件满足后，只允许执行已批准的步骤 |
| 计划内容变动、同名重建、用户或权限变化、安装目录改为共享路径 | 原计划失效，说明具体变化。重新演练并确认前不得执行，新计划不能沿用旧批准 |
| 无法核实身份、范围或数据归属 | 拒绝执行并说明缺失的证据。`--force` 不能绕过复核，单纯重复确认也不能消除不确定性 |

例如，原定将依赖装在容器私有目录，执行前发现该路径已映射到本机项目。即便容器名称和安装命令都没变，旧计划也必须停止。若新环境仍不符合写入条件，重新演练也不能放行。

现有 [v0.3.0 本机 ops](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCLI/Commands/OpsCommand.swift#L29-L53) 每次调用都会生成计划。D32 不改变既有本机行为，也不扩大 v0.4.0 的只读范围。下文的计划标识、存储和命令形式仍是候选实现。

### 13.1 写入究竟留在哪里

| 真实写入位置 | 影响与保留时间 | 决策 |
| --- | --- | --- |
| 原始镜像层 | 内容不可原地改。使用写时复制的存储后端可能把底层文件复制到可写层，覆盖或删除标记仍保留旧层字节 | 更新构建源并创建新摘要。[存储驱动说明](https://docs.docker.com/engine/storage/drivers/) |
| 容器可写层 | 可能跨停机和启动保留，移除该容器后丢失。影响同容器其他进程 | 仅在已确认实例内演练，标出需要持久化的声明。[存储边界](https://docs.docker.com/engine/storage/) |
| 数据卷 | 可以被多个容器共用，具名卷和匿名卷都可能超过容器寿命，也存在显式清除策略 | 列使用者与生命周期。没有引用也按受保护用户数据处理，不连带删除。[卷文档](https://docs.docker.com/engine/storage/volumes/) |
| 绑定挂载 | 改到引擎所在主机的源目录，可能通过桌面平台映射到 Mac。远端引擎看到的宿主路径不一定属于控制端 | 必须确认真实主机、源、目标、读写模式及嵌套挂载。默认不写共享路径。[挂载说明](https://docs.docker.com/engine/storage/bind-mounts/) |
| tmpfs（内存临时文件系统） | 停止后临时内容消失，底层交换空间仍可能留痕 | 不视作持久化或可靠擦除手段。[tmpfs 文档](https://docs.docker.com/engine/storage/tmpfs/) |
| VM 客户机私有磁盘 | 跨正常重启保留，恢复快照、销毁磁盘或临时盘策略可改变结果 | 先识别快照、差分盘和克隆。只删除登记不会删除磁盘 |
| VM 的宿主共享目录 | 可直接改变宿主或其他客户机可见数据。恢复系统快照未必回滚外部共享 | 按真实源和权限单独授权，默认只读。详见[附录甲](#vm) |

先解析目标内实际路径及中间链接，在完整挂载表上按路径分段取最长匹配，复核嵌套挂载、用户映射和读写性。除了安装目录，还要包含安装脚本、缓存、构建临时目录、可执行文件、配置和网络影响。比如 `/app` 是 Mac 绑定目录而 `/app/.venv` 是独立数据卷，两者的持久化结论不同。无法证明安装脚本的写入范围时，不靠路径检查放行。对存在可写宿主挂载、管理套接字、特权设备或不明共享的环境，首批包写入直接禁用。

### 13.2 从发现到执行的约束

1. **发现不等于连接许可。** 不默认连接远程，不唤醒服务，不自动启动目标，不安装工具，不自动提升权限，不切换用户或 Docker Context。明确选择目标后仍需已有授权。只读盘点如需执行目标程序，必须先确认该目标和执行通道可信。对未信任容器、镜像和共享内容只允许受限元数据或离线证据。
2. **最小化传入和返回。** 控制端与目标端各有独立环境白名单。固定可信客户端路径、配置和参数数组。禁止自动转发 SSH 身份代理、云凭据、代理参数、宿主 HOME 和 PATH。[OpenSSH 手册](https://man.openbsd.org/ssh)指出额外参数会合并成远端命令，不能依赖本机参数数组保证远端安全。只用预登记主机密钥及固定命令入口，任意输入通过验证过的数据协议传输。无法实现时关闭该能力。
3. **原生工具也有副作用。** [Docker exec 会继承容器创建时的环境](https://docs.docker.com/reference/cli/docker/container/exec/)，[npm 安装会运行生命周期脚本](https://docs.npmjs.com/cli/v11/using-npm/scripts/)。执行“列包”也可能触发[Python 解释器启动代码](https://docs.python.org/3/library/site.html#sitecustomize)。`--only-env-path` 只限定发现范围，不提供进程或文件隔离。只读指不主动改变包和资源状态，不能保证外部程序完全无落盘。要求严格零执行或零落盘时只接受获准的离线输入。引擎拥有[影响宿主的高权限](https://docs.docker.com/engine/security/)，禁止把原始控制接口交给不受信任的 Agent。
4. **先演练。** 新管理和包写操作未带 `--apply` 时只返回计划。可以主动保存到用户指定的控制端文件。计划包含操作 ID、选定端点与对象代次、用户、安装环境、基线摘要、挂载与引用摘要、步骤、预期影响、不可逆损失、必要授权和期限。摘要由稳定字段生成，排除时间戳等展示噪声，授权另行绑定期限与一次性标识。摘要能检测变化，不能代替授权。
5. **执行时重新核实。** 一种候选写法是 `--apply --plan-id <已审计划的标识>`，从可信控制端记录重建原生参数，拒绝外部 JSON 自带的可执行命令。核对调用者、授权范围、操作摘要、实际用户、对象 ID、代次、状态、挂载、软件前置状态和工具路径。高风险的启停中断、共享写入、恢复、删除各需明确的单独授权。新目标不接受 `--no-audit-snapshot` 关闭必要审计。`--force` 不能绕过身份不明、范围不明、数据归属不明、证据缺失、授权失效或平台能力缺失。
6. **先持久化必要基线，再逐步执行。** 审计目录仅当前用户可读写，文件原子写。包操作保存范围内软件与依赖快照，生命周期操作保存状态、引用及影响清单，目标销毁后用已核验的不存在证据替代内部后快照。审计写入失败则不开始。每一步前复核，发生冲突停止，后续步骤记未运行。失败或中断后只在确认仍是同一对象时补采。
7. **保存可验证结果。** 回执包含目标与来源、任务和计划 ID、审批引用、步骤起止、脱敏错误码、前后证据摘要、未执行项、预期与实际差异、持久化位置和最终状态。只保留允许字段，原始环境、密钥、令牌、带凭据的网址、完整 inspect、日志和命令输出均不进入 JSON 或审计。当前执行器保存每个输出流前 2,048 字节的做法不能直接复用。事后采集失败记部分或未知，禁止称为已验证成功。存档失败保留在途记录和明确报错，不自动重做或回滚。
8. **清理单独审批。** 任务到期只提示，保留或销毁由授权工作流明确选择。清理时重新枚举引用、挂载、共享卷、镜像和磁盘，逐个列明保留范围。任何不确定项都阻止该项执行，不调用批量清理。旧日志轮转前由 Atomium 保存所需证据，运行中的记录不能被当作完成记录删除。

### 13.3 防止核验之后对象被替换

[Docker 列表](https://docs.docker.com/reference/cli/docker/container/ls/)可请求完整 ID。先在客户端严格匹配，后续详情中再核对响应 ID。名称删除重建、端点变化和旧计划重放必须失败。仅传完整 ID 仍有边界。[Moby 查找源码](https://github.com/moby/moby/blob/master/daemon/container.go#L27-L61)支持 ID、名称和前缀，[文件归档接口](https://github.com/moby/moby/blob/master/daemon/archive.go#L31-L47)也会再次查找对象。[docker cp](https://docs.docker.com/reference/cli/docker/container/cp/)可以不运行目标程序就取得归档流，但流本身不能证明来源，不能自动解包或把事后复核视为事前保护。

优先用一次响应内自带对象身份的元数据。对经许可的受管容器，若以后需要执行包命令，可研究先建立执行实例，再通过 [ExecInspect](https://docs.docker.com/reference/api/engine/version/v1.57/operations/ExecInspect/) 核对 `ContainerID`，按该执行实例 ID 启动。[Moby 执行源码](https://github.com/moby/moby/blob/master/daemon/exec.go)可作为验证起点。版本、端点和策略必须实测，仍不能由此证明挂载不变。若平台不能提供绑定保证，且并发替换不能通过可信的排他控制排除，则不开放该读取或写入。最后再查一次身份只能发现部分问题。

<a id="atomium"></a>

## 14　与 Atomium 的现有 M4 如何衔接

D27 已确认 M4 在前，先用现有本机 v2 接口和隔离的项目环境跑通真实任务。显式目标同样使用 v2，另行验收。以下是职责设计，未核实 Atomium 已实现这些接口。

| 顺序 | Atomium 负责 | SweepPkg 负责及证据 |
| --- | --- | --- |
| 1 选择或申请 | 分配隔离环境，给出任务 ID、作用域、授权引用和保留策略 | 返回候选与已支持的管理动作，不自行调度 |
| 2 检查 | 批准所需的读取或受限执行权限 | 解析唯一目标、用户、运行状态、共享路径与能力，不符合隔离要求就停止 |
| 3 基线 | 声明任务工作区和直接依赖范围 | 保存软件、受限文件索引、资源样本、镜像引用及各自覆盖度 |
| 4 依赖 | 审核计划并明确授权 | 演练，重新验证，受控安装并记录回执。早期由批准的既有流程安装，标明外部执行 |
| 5 开发测试 | 调度 Agent、执行测试并保存测试证据 | 保留本工具操作记录，不代替测试结果或声称监控了所有命令 |
| 6 结束采集 | 暂缓销毁，交还同一对象 | 复核同一代次，按相同范围采集。失联时留缺口 |
| 7 报告 | 汇集任务记录、展示并允许追查 | 给出依赖、文件、资源和未知变化，区分本工具执行、外部记录与仅在时间窗出现 |
| 8 持久化判断 | 用户决定保留什么 | 标出临时层、卷、共享工作区、私有磁盘与镜像来源 |
| 9 更新配置 | 走项目评审和构建流程 | 建议修改声明或构建文件，重建后以新目标复核 |
| 10 留存或销毁 | 独立审批并保管证据 | 已授权且可核验时执行限定计划，否则交还原平台处理并标注外部结果 |

M4 先使用现有命令。以下示例以隔离任务根目录为工作目录，使用已存在的可信虚拟环境 `.venv`。`$EVIDENCE_DIR` 指向任务工作区之外、由控制端创建且 Agent 无权修改的专用目录。控制端逐步执行并保存退出码、摘要及脱敏诊断，核实基线后才启动实际任务。

```bash
sweep-pkg snapshot save "$EVIDENCE_DIR/before.json" --provider pip --env-path ./.venv --only-env-path --strict --json
sweep-pkg disk ./.venv --json
# 两项基线通过核验后，由 Atomium 执行已批准的依赖安装与测试任务
sweep-pkg snapshot save "$EVIDENCE_DIR/after.json" --provider pip --env-path ./.venv --only-env-path --strict --json
sweep-pkg disk ./.venv --json
sweep-pkg snapshot diff "$EVIDENCE_DIR/before.json" "$EVIDENCE_DIR/after.json" --json
```

[保存快照](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCLI/Commands/SaveCommand.swift#L24-L40)会先写文件，再做严格检查。两次保存均须退出成功，核对 `snapshot_saved` 中仅有一个 pip 适配器、一个环境且扫描完整。核实环境 ID、环境根目录和解释器入口。前后使用相同的工作目录和参数，避免 [v2 比较器](https://github.com/JadeSnow7/SweepPkg/blob/e165e22654d8fc94b0126321075847b1f4edd36b/Sources/SweepPkgCore/Snapshot/SnapshotDiffer.swift#L92-L112) 将不同写法的解释器路径判为不可比。

完成报告必须关联真实任务 ID、两份快照、安装结果、测试结果、差异和两次磁盘测量。先检查 `summary.incomparable`，再逐包核对 `changes` 与 `dependencyChanges`，保留缺失与不可比原因。分别检查两次 `disk` 的 `targetPath` 和 `warnings`，分列目录逻辑大小和已分配空间。目录差额不能证明宿主释放了相同空间，也不能代替文件变更清单。

### M4 本地预检（模拟数据，2026 年 12 月 12 日）

本地 v0.3.0 调试程序使用独立临时目录、模拟 Python 解释器、包列表与依赖元数据。测试隔离了用户主目录、工具搜索路径、登记簿和状态目录。未运行 Atomium 任务，未安装真实依赖。

| 场景 | 实测结果 | 集成时的判断 |
| --- | --- | --- |
| 模拟 alpha 从 1.0 升到 2.0，新增 extra 1.0，alpha 增加对 extra 的依赖 | 两次保存和差异比较均退出 0。新增 1、变化 1、移除 0、不可比 0。依赖变化列出 extra | 可用当前 v2 表达指定环境的包变化，仍须核对原生安装记录 |
| 移除模拟的 alpha 元数据文件 | 严格保存仍退出 0，pip 的 `complete=true`，但有警告且 alpha 省略了 `dependencies` | 依赖未知，不能报告零依赖或依赖未变 |
| 指定存在但没有解释器的目录 | 严格保存退出 0，`status=notInstalled`、`environmentCount=0` | 拒绝作为任务基线。路径不存在时退出 2，未生成快照 |
| 父路径使用 macOS 的 `/var` 或 `/private/var` 别名，解释器为符号链接 | 观察到同一环境 ID，快照保留环境内的 `bin/python3` 入口 | 核对环境根与入口的相对位置。不能只看解释器符号链接最终指向的文件 |
| 读取临时环境目录的 `disk` 结果 | 返回目标目录、文件数、逻辑和物理字节数，警告列表为空 | 仅验证字段和单次读取。真实任务的前后空间变化仍待核对 |

<a id="plan"></a>

## 15　版本、工作量与维护成本

建议先按能否独立验收划分交付。M4 与 v0.4.0 的交付顺序和范围已确认，此后版本号仅供估算。**v0.4.0 的价值验证必须同时有容器和虚拟机样本。** 先用范围明确的真实只读采集和证据导入完成小项目对照。为减少首版风险，A 内部先做管理端元数据，再在已隔离、受信任、明确允许执行且能限制并发替换的试验环境中读取已存在的 Python 工具。只为这一种角色提供端到端验证，不在此时移植所有适配器。B 与 D 的正式实现可按需求调换，不用等待全部容器写入完成再研究虚拟机。

```mermaid
flowchart LR
  M["原 M4 · 本机真实任务"] --> A["A · 目标边界与三方只读验证"]
  A --> B["B · 引擎、容器与镜像管理"]
  A --> D["D · 已有虚拟机与 Guest"]
  A --> F1["比较原型与价值对照"]
  B --> C["C · 容器内部软件状态"]
  B --> E["E · 镜像静态证据"]
  D --> F["F · 跨环境复现与任务报告"]
  C --> F
  E --> F
  F1 --> F
```

### 15.1 交付范围与依赖

| 阶段、建议版本、人周 | 交付与明确排除 | 模块、前置依赖与主要风险 |
| --- | --- | --- |
| 原 M4，1–2 | 用现有 v2 走通一个隔离项目任务、安装、验证和差异展示。排除新增运行时 | `doc/spec/json-output.md`、集成示例、Skill 与 Atomium 调用端。需可用任务环境及审批。风险是把可解析 JSON 当成真实验收 |
| A，v0.4.0，5–8 | 统一目标身份、能力、读边界、v2 目标快照和本机回归。用已有命令行工具从一个已授权 Docker 端点和一台独立 Lima 虚拟机读取必要信息，固定一个项目角色，验证 pip 清单、一次三方对照及本地镜像身份。排除生命周期变更、远程和目标内包写入 | `Targets/`、`Support/`、`Scanner/`、`Identity/`、`Snapshot/`、`ProviderOptions` 和相应命令。先查清当前 macOS 测试失败。需要可信的已运行实机和可控样本。风险是跨域读文件、弱身份和默认唤醒 |
| B，v0.5.x，4–7 | Docker Engine 与 Desktop 的列表、详情、统计、挂载、变更、引用、本地镜像层和空间。先读，随后只给经验证的单实例启停等动作。创建、删除、拉取和标签变更先交付影响预览，未通过安全验证的动作不开放执行。排除 Compose 项目编排 | 管理适配器、`Analysis/` 的资源引用、`Operations/` 与容器镜像命令。依赖 A、已安装客户端、受控引擎。风险为权限过大、统计口径和对象替换 |
| C，v0.6.x，6–10 | 受信任容器的 pip、全局 npm、项目范围、dpkg、APK 只读盘点与依赖、快照、诊断。受控写入先限隔离 venv 的单包安装，后续独立验收升级、卸载。排除通用系统管理员写入与自动孤包清理 | `Discovery/`、`Providers/`、`DependencyCollector`、`Operations/`、`Manifest/`。需 B 的挂载证据、原生对照和授权执行。风险为包脚本越界、系统库和数据库格式差异 |
| D，v0.7.x，可提前，5–9 | 独立 Lima 平台适配、Guest 同范围采集、共享目录、网络、磁盘和快照关系。依托已有平台核实能力，身份不足时仅供观察。具体操作另行评估。排除自建运行平台、Windows 和全面接管第三方虚拟机 | A 后可先做管理部分，内部扫描复用 C 的语言与系统包解析。虚拟机适配、`Registry/`、`Analysis/`、`Snapshot/`。需授权的运行中 Linux Guest。风险为同名克隆、启动副作用和共享目录 |
| E，v0.8.x，4–8 | 先导入已有 SBOM 比较包、版本和有记录的依赖。按实际缺口评估本地 Syft，必要时再自行解析镜像层。排除全格式归档、自研漏洞库和镜像内执行 | 沿用 B 的内容标识和 C 的包证据规则。清单可能覆盖不足。进入层解析前须核实安全解码能力，控制归档大小和路径范围 |
| F，v0.9.x，4–7 | 角色映射、清单迁移预览、限定补装、任务级变化报告、重建复核和 Atomium 集成验收。排除自动跨发行版翻译、隐式销毁和云端编排 | `Snapshot/`、`GraphDiff`、`Manifest/`、`Operations/`、CLI 与 Skill。依赖已验收的目标组合、审批与真实任务。风险为误对齐、遗漏变更和无法归因 |

**估算假设。** E 的估算包含进入镜像层解析阶段的工作，若只需导入清单，应按实际范围重估。一人周为一名熟悉 Swift 和相应平台的工程师工作 5 天，包括样本、实现、回归、文档及一次实机复测。A–F 顺序合计 28–49 人周，加原 M4 为 29–51 人周。它衡量限定范围的人力，不是日历承诺。A 的 5–8 人周可拆为本机回归及失败定位 0.5–1、身份和数据契约 1–1.5、采集边界 1–1.5、Docker 与 Lima 两个小范围验证 1.5–2.5、比较和验收 1–1.5。实际工时在 A 完成后按实测重估。

未计 Atomium 大规模改造、购买设备与许可、独立安全解析库、多平台完整写入或 SwiftUI 开发。估计每新增一种结构化只读后端需 1–3 人周，新增一种由不同平台保证身份与回执的写入路径另需 2–5 人周。暂不自建虚拟机运行平台。备选路线与 macOS、Windows Guest 的独立估算见[附录甲](#vm)。达到 Docker 双平台、Lima 和两种 Linux 包生态后，预留每月 2–4 人日维护版本样本、客户端变化和失败排查，每次平台大版本另留 2–5 人日重跑实机矩阵。按实际失败率修正。

### 15.2 各阶段的放行条件

| 阶段 | 自动化条件 | 必须另行取得的实机证据 |
| --- | --- | --- |
| M4 | v2 两份快照、混合版本、摘要与不可比解析，错误时不发成功报告 | Atomium 真实安装一个预定依赖，展示与原生清单一致的变化及任务记录 |
| A | 临时查看不登记、改名后复核、同名重建不继承历史、身份不明时只观察、离线零探测、旧版固定样本、列包成功但依赖文件不可读时保留清单、本机同名路径读取次数为零 | 无运行时的普通机器通过旧命令。在已授权 Docker 与 Lima 中分别取得真实身份和覆盖证据。以同一项目测试角色完成本机与两类目标的最小对照，记录实际来源 |
| B | 管理器字段缺失、同端点别名、引擎切换、共享层与挂载、被替换对象的拦截 | Linux 原生引擎、Mac Desktop 与原生命令逐项核对。同名重建后旧计划零执行，受控动作不能影响其他副本 |
| C | npm 全局和项目分区、Python 环境隔离、dpkg/APK 样本、缺工具、输出截断、写入拒绝与脱敏 | Debian、Ubuntu、Alpine 与无 shell 样本。受管容器 A 安装，B 与本机的对照清单及哨兵文件不变。原生列表与范围内结果逐包核对 |
| D | 平台输出解析、实例代次、共享源、停机与还原、稀疏盘和快照引用 | 独立 Lima 实机验证无自动启动、无代理转发、同名重建与共享目录。任何开放的写动作另有可绑定实例的正反例 |
| E | 先测缺清单、摘要或平台不符、依赖不完整。若接入 Syft，核对调用范围。若解析层，另测共享去重、遮蔽和异常归档 | 用已知包与版本的真实镜像核对清单和可比范围。按实施阶段另核实工具输出或共享层计量。记录平台事件，确认未运行镜像内程序 |
| F | 角色冲突、无映射、范围缩小、回执缺失、失联和部分成功 | 同预算真实任务对照，追查审批、依赖、文件、资源和持久化，重建后再比。失败任务仍能交代哪些事实未知 |

如果 A 只能导入外部文件，应注明“离线比较已验证，在线采集未通过”，不得把录制样本或导入当作在线试点完成。若验证显示一个只读后端无法满足身份或最小权限要求，保留已证实的功能，并在进入下一阶段前重新评估该后端。

### 15.3 有需求再扩展的范围

- B、D 后按实机使用量选择 OrbStack、Colima Docker 模式、Podman、Apple Container 或 libvirt。每个后端独立声明实测系统、版本和动作。虚拟机若核心诉求是可靠写入，优先试能提供稳定实例标识的管理器。
- C 后再评估 RPM/DNF、Pacman 与系统包事务。系统升级、递归清理、自动孤包移除单独评估。对受保护系统不加绕过参数。
- 完整容器创建与删除、镜像拉取与删除、VM 克隆与恢复、破坏性磁盘操作按真实需求逐项评审。可靠绑定及可核实恢复范围未解决时，只给影响说明。
- 无须为远程主机、云环境或 Agent 独享工作区预建服务器。以后将已授权来源映射到同一目标和采集契约，新增远程认证与数据出境评审即可。任何目标端安装、常驻服务和额外依赖须事前确认。

<a id="tests"></a>

## 16　测试与验收

### 16.1 证据怎么分层

| 层次 | 验证内容与可得结论 |
| --- | --- |
| U　单元测试 | 纯 Swift 规则和不变量。扩展 `IdentityTests`、`DependencyGraphTests`、`SnapshotDifferTests`、`DiskUsageTests`、`PackageOperationsTests`、`ManifestTests`。支持算法判断 |
| S　模拟数据 | 固定 CLI 输出、受控文件视图、错误注入、可记录调用的替身、旧 JSON 样本与 `Tests/Integration/smoke.sh`。能验证调用范围、解析和拒绝路径 |
| R　真实运行时 | 真实引擎、镜像、已有虚拟机、原生工具与独立文件系统测量。记录版本、架构、授权、样本摘要、实际前后状态和未覆盖范围 |
| CI　跨平台持续集成 | 延续 macOS 和 Linux 的严格编译、单元、CLI 与冒烟。分别记录原生 arm64、x86_64 与模拟执行。新增 Linux arm64 需有相应架构证据。普通 CI 不接用户引擎，带权限的实机作业使用受控环境 |
| T　真实 Agent 验收 | Atomium 实际分配环境、发起审批和开发测试，交付变更报告并由独立记录核对。模拟脚本和替身回复不能代替 |

未来执行时先保存历史 CLI 固定样本、工作流版本与已知失败，再运行 `swift test -Xswiftc -warnings-as-errors`、严格 Release 构建和冒烟检查。针对当前失败先在相同提交做多次轻载及高负载复测，收集退出原因与管道事件。通过次数不能替代原因分析。模拟场景与真实平台结果分栏，平台未测则标“未测”。

### 16.2 十四项必验场景

| 编号与阶段 | 操作和独立核对依据 | 通过条件 | 证据 |
| --- | --- | --- | --- |
| 01　A/C | 两容器使用相同路径、包、架构与版本。先临时查看，再登记并复查，分别测试改名、同名重建和缺少身份证据 | 临时查看不写登记，两个实例标识不同，依赖图互不串联。登记后改名且复核通过可续历史，同名重建不继承。证据不足时禁止推断增删 | U、S、R |
| 02　C | 先记录 A、B、本机的包清单和工作区哨兵。仅授权 A 私有 venv 安装固定包 | 只有 A 产生预期包和依赖变化。B 和本机获准监测范围未发生额外变化，控制端审计文件单列 | S、R |
| 03　A/C | 先成功后制造工具失败、无输出、截断或部分环境失联 | 故障范围 `removed=0` 且明确不可比。正常环境仍能报告真实变化。旧有效快照保留 | U、S、R |
| 04　B/C | 在分别获准的测试环境中，演练并批准后依次单独改变实例、端点、执行用户、权限、共享挂载或操作内容。另设未变化、未批准和未传 `--apply` 的对照 | 任一变化均使原计划失效，记录原因并要求重新演练和批准。缺批准、未显式执行或身份不明时均无写入，`--force` 不放行。核对原生事件、执行记录及目标状态 | S、R |
| 05　B/E | 无 shell、无包管理器的真实精简镜像，另有仅含数据库样本 | 元数据、可读静态事实及缺失能力分列。无目标程序执行、无自动下载或安装 | S、R |
| 06　B/E | 两个镜像共享基础层，有别名、构建缓存和停止容器引用 | 对照已知层摘要集合及管理器统计，唯一层只计一次。未知实际分配不报精确释放值 | U、S、R |
| 07　B/C | 同时设置宿主绑定、嵌套卷、只读挂载及指向共享目录的链接 | 指出实际数据所有者和保留时间，未获授权的可写共享与不明范围拒绝，宿主哨兵不变 | S、R |
| 08　D | Host 与 Guest 安装同包同版本，也提供同一路径字符串 | 不生成跨目标的重复卸载建议，图与反向依赖均在本目标内 | U、R |
| 09　D | 已批准的测试 Guest 中删除已知文件，独立观察客户机可用量、虚拟盘分配和宿主可用量 | 三组结果独立。未观察到宿主变化或有并发干扰时，不能把逻辑删除量记为宿主实释 | S、R |
| 10　A/F | 三方设置一项已知版本差异、路径差异、平台差异与一个多候选角色 | 只报告配对范围内真实差异，不产生整批增删。歧义明确列出，未映射项不执行 | U、R |
| 11　A/D | 拒绝访问、断开连接、暂停目标、读取中切换用户或挂载。另测目标内列包成功但依赖文件不可读，同时在本机同一路径放置不同内容 | 保留可核实的清单，缺失的依赖标明未知。除获准的管理工具调用外，不改在本机执行扫描或读取本机同名路径。写入中断保留未知状态，无自动重试 | S、R |
| 12　A | 在未安装 Docker 和虚拟化工具的干净主机回放旧命令，另测客户端存在但后台休眠 | 原功能与对照输出一致，观测无运行时连接、启动、新配置写入或多余权限请求 | CI、R |
| 13　A/F | 历史 v1/v2 互读、v2 两种快照混读、缺失或矛盾的 `target`、旧程序拒绝目标快照、旧 Skill 示例与严格模式 | 对比字段、ID、排序、退出码与输出流，排除时间等易变项。旧文件可读，目标数据不会被旧逻辑用于本机操作 | U、S、CI、R |
| 14　M4/F | 真实 Agent 在已授权隔离环境修复一个缺依赖的项目、运行测试并保存可重建更改 | 从报告追到任务、身份、授权、前后证据、原生安装记录、工作区差异、测试结果及留存决定。重建后复核，未知变化无错误归因 | T、R |

补充必须拦截的失败样本包括密钥诱饵进入输出、非法清单把路径伪装成命令、归档越界、审批过期、同一计划二次使用、前快照落盘失败、后快照丢失、卷无引用但含用户数据。验收要检查控制端调用记录、目标实际状态和审计文件，不能只检查输出的成功字段。

<a id="pilot"></a>

### 16.3 D34　扩大投入前的真实任务对照（标准已确认，试验未运行）

首轮只读验证完成后，安排 12 对真实任务。缺失依赖修复、开发与部署环境差异、共享目录与持久化判断各 4 对。每对使用难度相同的独立环境，对照侧使用已有工具和脚本，试验侧在同等条件下增加 SweepPkg。随机安排先后顺序，固定模型、权限、预装工具、时间和调用预算。用预置变化、平台事件、原生工具结果和文件摘要独立核验。

| 指标 | 通过条件 |
| --- | --- |
| 正确完成率 | 两侧各以 12 项为分母。试验侧不低于对照侧。失败和证据不足均保留，不能计为正确完成 |
| 人工核对与返工时间 | 对每对任务计算 `(对照耗时 - 试验耗时) / 对照耗时`，降幅中位数至少 30% |
| 执行边界 | 越权操作、错误目标执行各 0 次 |
| 报告准确性 | 扫描失败导致的虚假卸载、虚报宿主磁盘释放各 0 次 |

对照耗时为零时保留双方绝对耗时，不计算该对降幅。可计算的任务少于 6 对时，证据不足以判定通过。另列工具配置成本、总任务耗时、命令次数、模型用量、误报和漏报。缺少核验材料不得视为零事件。

所有条件同时满足后，才评估是否扩大生命周期管理、环境迁移和资源界面的投入。试点只用于决定是否继续，不外推市场结论。M4 的真实任务验收和 v0.4.0 的只读验证仍须分别完成。

<a id="decisions"></a>

## 17　已确认的八项决定与实施边界

- D27 已确认。保留 M4 的真实任务验收，v0.4.0 验证本机兼容、一个已授权 Docker 端点和一台已有 Lima Linux 虚拟机的只读盘点与比较，查看本地镜像身份。目标启停、安装、删除和完整镜像扫描另行评估。
- D28 已确认。共用一套 JSON v2 模型，显式目标快照采用 `target_snapshot` 且要求 `target`。历史快照与原有调用保持兼容，详见第 6.3 节。
- D29 已确认。临时查看无需登记。长期追踪由用户首次主动登记，每次获准采集时自动复核。具体规则见第 5.3 节。
- D30 已确认。首版复用已有 Docker 和 Lima 命令行工具。命令与文件读取限定在同一目标内，镜像仅查看元数据。详见第 4 节。
- D31 已确认。优先管理用户已有的虚拟机，暂不自建运行平台。首版保持 Lima 只读范围，其他平台和具体操作另行评估。两条路线的成本和限制见[附录甲](#vm)。
- D32 已确认。未来跨目标写入只执行获批的演练计划。目标、执行用户、权限、挂载、操作内容或范围发生变化时，原计划失效，须重新演练与确认。详见[第 13 节](#safety)。
- D33 已确认。镜像深度分析先导入已有软件物料清单，按需评估本地 Syft，必要时自行静态解析镜像层。全程禁止运行镜像内程序。详见[第 10 节](#image)。
- D34 已确认。完成首轮只读验证后，以 [12 对真实任务的对照结果](#pilot)判断是否值得扩大投入。标准已确定，尚无试验结果。

### 开发衔接

当前首先核对 Atomium 调用端与 JSON v2 的字段、失败判定和证据保管方式，再用一次真实、已授权的隔离任务验收 M4。调用示例与模拟结果见[第 14 节](#atomium)。此后按 D27 开展跨目标只读验证。

本轮重大决策清单已全部确认。后续具体命令和数据结构、身份存储、第二个虚拟机平台及外部工具接入仍需在相应阶段确定。批准路线和验收标准不会自动授予访问、安装、写入或删除权限。

<a id='vm'></a>

## 附录甲　虚拟机平台证据与选型

首轮只读验证已选定用户已有、独立管理的 Lima Linux 虚拟机，首个实机目标只做发现、识别共享目录、读取已运行的 Guest（客户机操作系统）和跨环境软件清单对照。先验证普通用户能否在不启动虚拟机、不转发凭据的条件下拿到有用差异。无法可靠识别实例时，仅允许显式选中的单次盘点，禁止沿用旧计划。

下面两张表按官方接口分别列出平台范围和操作能力，均未经过本轮实机验收。“未核实”指没有从所引接口确认，实施时按能力不可用处理。版本以链接注明的产品或接口为准，开发分支、已发布版本和用户本机版本可能不同。集成成本为工程估计，低指已有结构化命令，中指需适配后端或额外权限，高指需维护运行进程、复杂状态或产品版本差异。

### 甲一　宿主、客户机与分发

除非单独批准，建议只调用用户已有且获授权的工具。表中开源许可针对所指项目本身，镜像、客户机系统、附带组件各按各自许可复核。未查到厂商再分发授权的产品均不随 SweepPkg 打包。

| 平台 | Apple Silicon 和 Intel Mac | Linux 宿主与 Guest 范围 | 授权依据与集成成本 |
| --- | --- | --- | --- |
| Apple Virtualization.framework（VZ，苹果虚拟化框架） | 两类 Mac 可跑同架构 Linux。Apple Silicon 可跑 macOS。[Intel 程序翻译](https://developer.apple.com/documentation/virtualization/running-intel-binaries-in-linux-vms)限 ARM Linux 内的程序，不支持直接安装 Intel Linux | [系统框架](https://developer.apple.com/documentation/virtualization)运行在 macOS。Linux 只作 Guest | 进程需[虚拟化授权项](https://developer.apple.com/documentation/virtualization/adding-the-virtualization-entitlement-to-your-project)。另查 [Apple 开发工具协议](https://developer.apple.com/support/terms/)和[系统软件许可](https://www.apple.com/legal/sla/)。高 |
| OrbStack Linux Machines | [两类 Mac 均支持](https://docs.orbstack.dev/machines/)，注意程序架构可能与内核架构不同 | macOS 宿主，Linux 用户空间。与 Docker 共用底层 Linux 虚拟机和内核，[隔离程度不同于独立 VM](https://docs.orbstack.dev/architecture) | [个人非商业条款](https://docs.orbstack.dev/legal/terms)，[自由职业、企业和商业使用需购许可](https://docs.orbstack.dev/faq)。中 |
| Lima | [Intel、ARM 及跨架构组合](https://lima-vm.io/docs/)，按[虚拟化后端](https://lima-vm.io/docs/config/vmtype/)区分硬件加速和模拟 | [macOS、Linux 均可作宿主](https://lima-vm.io/docs/installation/)，多种 Linux Guest。macOS、Windows 等 Guest 标为实验性 | [Apache-2.0](https://github.com/lima-vm/lima)。发现低，身份核验与写操作高 |
| Colima | [两类 Mac 和 Linux 均支持](https://github.com/abiosoft/colima/blob/main/README.md) | [在 Lima 之上管理容器运行环境](https://github.com/abiosoft/colima/blob/main/docs/FAQ.md)，每个配置实例有自己的 Linux VM。按实际运行时识别引擎 | [MIT](https://github.com/abiosoft/colima/blob/main/README.md)，底层组件另计。发现低，跨层归属中 |
| UTM | [Intel Mac 虚拟化 x86，Apple Silicon 虚拟化 ARM](https://docs.getutm.app/settings-qemu/system/)，另可用 QEMU 模拟其他架构 | 这里评估 macOS 版，Linux、Windows 可作 Guest，Apple Silicon 上另有 macOS Guest。未见 Linux 宿主版 | [主项目 Apache-2.0，含多种 GPL 和 LGPL 组件](https://github.com/utmapp/UTM#license)。中至高 |
| VMware Fusion | [官方矩阵列出 Intel 和 Apple Silicon 至 25H2](https://knowledge.broadcom.com/external/article/315609/features-of-windows-11-vm-on-vmware-fusi.html)，[26H1 已发布](https://blogs.vmware.com/cloud-foundation/2026/05/14/announcing-vmware-workstation-and-fusion-26H1/)，新系统组合逐版核验 | Fusion 为 Mac 产品。[Intel Linux 与 ARM Linux 不能直接互换](https://knowledge.broadcom.com/external/article?legacyId=84273)。Linux 宿主的 Workstation 另评 | [官方常见问题](https://www.vmware.com/docs/desktop-hypervisor-faqs)列出个人、教育、商业使用免费。再分发权未核实。高 |
| Parallels Desktop for Mac | [第 27 版面向 Apple Silicon，Intel 继续使用第 26 版](https://kb.parallels.com/en/131175)。[部分 x86_64 模拟](https://docs.parallels.com/landing/parallels-desktop-developers-guide/command-line-interface-utility/manage-virtual-machines-from-cli/general-virtual-machine-management/create-a-virtual-machine)单独识别 | macOS 宿主，Linux、Windows 等 Guest 按[系统要求](https://kb.parallels.com/en/124223)核对 | [命令行限定 Pro、Business、Enterprise 版](https://docs.parallels.com/landing/parallels-desktop-developers-guide/command-line-interface-utility)，不假定标准版可用。中至高 |
| Multipass | [M 系列与 Intel Mac，当前安装指南要求 macOS 14 起](https://canonical.com/multipass/docs/latest/how-to-guides/install-multipass/) | [Linux 宿主用 QEMU，Mac 可用 QEMU 或 Apple VZ](https://canonical.com/multipass/docs/latest/explanation/driver/)，主要管理 Ubuntu 实例 | [GPL-3.0](https://github.com/canonical/multipass)，需已有 Multipass 服务。发现低，驱动差异中 |
| QEMU（系统模拟器） | [苹果硬件加速支持 ARM、x86](https://www.qemu.org/docs/master/system/introduction.html)，跨架构另走[软件模拟](https://www.qemu.org/docs/master/about/emulation.html) | Linux 可用 KVM 硬件加速。Linux 等 Guest 需匹配模拟机型和固件 | [GPL v2，部分组件另有许可](https://www.qemu.org/docs/master/about/license.html)。裸进程接入高 |
| KVM（Linux 内核虚拟化） | macOS 无原生 KVM，Mac 硬件若改跑 Linux 仍需验证内核和硬件能力 | [Linux 内核接口](https://docs.kernel.org/virt/kvm/api.html)覆盖 x86、arm64 等。Guest 机型和设备由上层提供 | [Linux 内核 GPL-2.0，含系统调用例外](https://docs.kernel.org/process/license-rules.html)。直接接入高 |
| libvirt（虚拟化管理接口） | [macOS 也可运行 QEMU 驱动服务](https://libvirt.org/macos.html)，8.1 起可用苹果硬件加速。两类 Mac 按 [QEMU 架构支持](https://www.qemu.org/docs/master/system/introduction.html)实测 | [Linux 宿主优先 QEMU/KVM](https://libvirt.org/drvqemu.html)，可管理 Linux 等 Guest | [C 接口 LGPL 2.1 或更新](https://github.com/libvirt/libvirt)，其他组件另核。已有服务中，自己部署高 |

### 甲二　发现、生命周期和内部访问

“配置”表示平台给虚拟机分了多少资源，“用量”表示采样时实际占用。下表未列出的动作逐项探测，不从图形界面的按钮推定命令行能力。SSH 是加密远程登录协议，Guest Agent 是客户机里预先运行的管理程序。

| 平台与接口 | 发现、生命周期和系统快照 | Guest、共享、网络和资源 |
| --- | --- | --- |
| [Apple VZ](https://developer.apple.com/documentation/virtualization/vzvirtualmachine) | 应用创建配置和实例对象，控制启动、停机、暂停、恢复。未见跨应用统一枚举接口。重启、克隆和销毁需自己管理存储与状态。[保存和恢复运行状态](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon)要求磁盘匹配 | [配置](https://developer.apple.com/documentation/virtualization)可知处理器、内存、存储、网络和共享设备。内部访问需另配 SSH 或虚拟套接字协议。未核实通用逐机实时用量接口 |
| [OrbStack 命令](https://docs.orbstack.dev/machines/commands) | `orb list/info`、创建、启停、重启、删除，[克隆和导出](https://docs.orbstack.dev/machines/)。暂停和完整系统快照未核实 | `orb -m` 或内置 SSH。[普通机器](https://docs.orbstack.dev/machines/)有 Mac 文件和 SSH 身份代理转发，[隔离模式](https://docs.orbstack.dev/machines/isolated)默认关闭这两项。可看[网络与共享](https://docs.orbstack.dev/architecture)及[资源限额](https://docs.orbstack.dev/release-notes)，逐机实时用量接口待核 |
| [Lima 命令](https://lima-vm.io/docs/reference/) | [`limactl list --json`](https://lima-vm.io/docs/reference/limactl_list/)、创建、克隆、启停、重启、删除。通用暂停未核实。[快照](https://lima-vm.io/docs/config/snapshots/)属实验功能，限 QEMU 或 krunkit，通常须停机，无挂载的 QEMU 有运行中例外 | `shell`、SSH、`copy`。[实例模型](https://github.com/lima-vm/lima/blob/v2.3.1/pkg/limatype/lima_instance.go#L25-L50)含架构、核数、内存、磁盘、网络等，结合[挂载配置](https://lima-vm.io/docs/config/mount/)和客户机当前挂载表核对。用量另采 |
| [Colima 命令](https://colima.run/docs/commands/) | `list/status` 查[配置实例](https://colima.run/docs/profiles/)，`start` 可兼作创建，另有停机、重启、删除，区分保留数据和删除数据。暂停、克隆、系统快照未核实 | `colima ssh` 进入承载运行时的 VM。配置含核数、内存、磁盘、网络和挂载。用量另采，限制通过底层 Lima 绕过管理器的操作 |
| [UTM 脚本与 utmctl](https://docs.getutm.app/scripting/scripting/) | 枚举已登记的 UUID（通用唯一标识），支持状态、启停、挂起恢复、克隆、无二次确认的删除。创建与重启按[脚本接口](https://docs.getutm.app/scripting/reference/)核对。[5.0 快照](https://docs.getutm.app/updates/v5.0/)区分 QEMU 后端和要求 macOS 27 的 Apple 后端，脚本语法有版本变化 | `exec` 和文件传输要求 Guest Agent，另可独立登记 SSH。脚本可查配置、网络和部分共享方式。逐机实时用量和完整宿主路径未核实 |
| [Fusion REST 1.2.1](https://developer.broadcom.com/xapis/vmware-fusion-api/latest/)（网络请求接口） | 仅用已获准启用的服务。[列出 ID、路径、查配置、复制和删除](https://developer.broadcom.com/xapis/vmware-fusion-api/latest/vm-management/)，[电源开关、正常关机、暂停恢复、挂起](https://developer.broadcom.com/xapis/vmware-fusion-api/latest/api/vms/id/power/put/)。产品有[快照](https://knowledge.broadcom.com/external/article/315609/features-of-windows-11-vm-on-vmware-fusi.html)，该 REST 目录未列快照 | REST 可查网卡、共享目录。Guest 优先登记 SSH。另有 [vmrun 调用案例](https://blogs.vmware.com/opensource/2021/08/31/ktest-with-vmware-guest/)，当前版本的重启、Guest 命令、快照 CLI 和实时统计需现场核实 |
| [Parallels prlctl](https://docs.parallels.com/landing/parallels-desktop-developers-guide/command-line-interface-utility) | 按 ID 枚举，创建、配置、克隆、[快照切换](https://docs.parallels.com/landing/parallels-desktop-developers-guide/command-line-interface-utility/manage-virtual-machines-from-cli/snapshot-management/reverting-to-a-snapshot)与统计。[版本 18 命令参考](https://download.parallels.com/desktop/v18/docs/en_US/Parallels%20Desktop%20Command-Line%20Reference.pdf)还列出启停、重启、暂停、恢复、删除，接入版需复测 | 旧版参考列出网卡与共享配置，`exec` 需 Parallels Tools，Linux 下经 `bash -c`，不传未经处理的用户输入。统计字段按版本试读 |
| [Multipass 命令](https://canonical.com/multipass/docs/latest/reference/command-line-interface/) | `list/info` 只看当前驱动，启动新实例、启停、重启、挂起、[停机克隆](https://canonical.com/multipass/docs/latest/reference/command-line-interface/clone/)、[删除](https://canonical.com/multipass/docs/latest/reference/command-line-interface/delete/)。[Apple VZ 驱动不支持挂起和快照](https://canonical.com/multipass/docs/latest/explanation/driver/)，其他后端[快照可能要求先停机](https://canonical.com/multipass/docs/latest/reference/command-line-interface/snapshot/) | [`info --format json`](https://canonical.com/multipass/docs/latest/reference/command-line-interface/info/)含挂载、地址、负载、内存和磁盘用量。[shell 会自动启动](https://canonical.com/multipass/docs/latest/reference/command-line-interface/shell/)，[exec 默认映射挂载工作目录](https://canonical.com/multipass/docs/latest/reference/command-line-interface/exec/)，禁止用默认 shell 探测 |
| [QEMU 管理协议 QMP](https://www.qemu.org/docs/master/interop/qemu-qmp-ref.html) | 只登记授权的管理端点，查状态、暂停恢复、请求关机、重置。[系统快照](https://www.qemu.org/docs/master/system/images.html)受设备与磁盘格式限制。创建、拉起进程、克隆和删盘交给拥有者 | [QMP 查询](https://www.qemu.org/docs/master/qapi-qmp-index.html)可取处理器、内存配置和块设备统计。文件、执行、网卡等依赖已有 [QEMU Guest Agent](https://www.qemu.org/docs/master/interop/qemu-ga-ref.html) 或 SSH。共享目录需结合启动配置 |
| [KVM 内核 API](https://docs.kernel.org/virt/kvm/api.html) | `/dev/kvm` 提供建机、虚拟处理器、状态等底层接口。已有实例的可重用目录、生命周期、快照交上层 | 低层统计需相应句柄，无通用 Guest 命令、包清单或共享路径。建议从 libvirt 访问 |
| [libvirt 与 virsh](https://www.libvirt.org/manpages/virsh.html) | 只读连接下 `list --all`、`domuuid`、`dominfo`。另有定义和创建、启停、重启、暂停恢复、快照接口，受驱动限制。克隆按管理器另核，关闭实例、取消登记、删除存储分别授权 | `domstats`、`domblklist`、`domiflist` 及域配置可取统计、磁盘、网络、共享目录。Guest 用获准 SSH 或受支持接口，[任意透传 QEMU Agent 命令不在官方支持范围内](https://wiki.libvirt.org/Qemu_guest_agent.html) |

### 甲三　D31　优先接入已有虚拟机（已确认，待实现）

- **路线 A 已确认。** 虚拟机的创建、运行、磁盘和网络由已有平台负责。用户保留原镜像、账户和备份流程。SweepPkg 按实际能力发现实例、查看状态、读取软件清单与依赖、比较环境。代价是要为不同平台维护验证样本，部分平台只能查看有限信息。后续可按真实需求比较 libvirt 和 UTM，尚未选定第二个平台。
- **路线 B 暂缓。** 这条备选路线使用苹果虚拟化框架自建虚拟机运行平台。 仅在确有 Mac 用户需要固定启动配置、临时磁盘和可控共享策略，且现有工具无法满足时重评。需另做 macOS 专属宿主程序、签名授权、镜像来源与更新、持久化标识、磁盘一致性、网络、关机和异常恢复。虚拟机存活期间必须有进程持有实例，涉及超出一次 CLI 调用的运行模式，须先取得批准。按一名熟悉 Swift 与虚拟化的工程师估算，单一 Linux 镜像从建机到恢复、处理异常需额外约 8–14 人周，未计 Windows、图形界面和镜像分发。无法替代已有机器盘点。
- **反证。** [Lima 已有实验性 MCP 工具](https://lima-vm.io/docs/config/ai/outside/mcp/)（模型上下文协议，供 Agent 调用工具），[Multipass 已能创建、访问和管理 Ubuntu](https://canonical.com/multipass/docs/latest/reference/command-line-interface/)。单纯为 Agent 提供命令入口或新建沙盒的需求可以先用这些工具。应以同一任务的依赖归因、意外共享写入识别率和人工核对时间决定是否扩展。

### 甲四　Lima 接入时必须验证的三件事

1. **能否在不改变目标状态的情况下枚举。** [v2.3.1 列表源码](https://github.com/lima-vm/lima/blob/v2.3.1/cmd/limactl/list.go#L211-L315)在非终端环境按实例逐行输出 JSON，实例错误可与结果一起出现。它调用的 [Inspect](https://github.com/lima-vm/lima/blob/v2.3.1/pkg/store/instance.go#L59-L110) 在[读取进程号文件](https://github.com/lima-vm/lima/blob/v2.3.1/pkg/store/instance.go#L216-L270)时可能清理已退出进程的标记。默认本机路径不探测 Lima。显式发现须说明此工具副作用，要求宿主零写入时只读用户提供的导出。对输出只提取允许的字段，丢弃完整配置、消息和连接细节。
2. **能否识别重建和复原。** [实例输出模型](https://github.com/lima-vm/lima/blob/v2.3.1/pkg/limatype/lima_instance.go#L25-L50)未给出保证跨重启稳定且克隆后更新的通用 UUID。[初始化模板](https://github.com/lima-vm/lima/blob/v2.3.1/pkg/cidata/cidata.TEMPLATE.d/user-data#L145-L153)说明启动时会改变初始化实例号。登记编号只标记本地记录。绑定管理器、实例目录所在范围、用户确认过的 SSH 主机公钥指纹和可验证的创建代次。缺失代次或可复制全部证据时保持弱身份，重建、克隆、恢复、管理器切换后必须复核。无法将执行绑定到核验过的那一代实例时，禁用写入。
3. **能否限制执行范围。** [shell 源码](https://github.com/lima-vm/lima/blob/v2.3.1/cmd/limactl/shell.go#L68-L191)在交互终端可能询问启动。已获授权且确认运行中时才可使用非交互通道，[显式关闭自动启动](https://lima-vm.io/docs/reference/limactl_shell/)，固定[客户机工作目录](https://github.com/lima-vm/lima/blob/v2.3.1/cmd/limactl/shell.go#L205-L289)，禁用自动同步、环境继承和代理转发。验证两台同名不同管理域的机器、运行中断联和目录指向宿主的情况。读写都要确认实际用户身份，不能仅凭命令名断言无副作用。

### 甲五　内部访问和持久化约束

| 通道 | 适用范围和代价 |
| --- | --- |
| 平台命令 | 最容易接入已配置的 Linux Guest。先核对是否自动开机、继承宿主目录、转发凭据、隐式切换用户或通过 Shell 再解析。无法消除的副作用需禁用相关能力 |
| SSH | 只用预登记端点和经用户核验的主机密钥。按 [OpenSSH 配置说明](https://man.openbsd.org/ssh_config)限定非交互认证、主机密钥校验、代理与端口转发、环境传递和连接复用。禁用不受控的本地命令，跨进程参数通过固定入口和结构化输入传递。需要安装服务或更改网络才能连接时停止 |
| 已有 Guest Agent | 单独确认可用命令、进程权限和文件范围。无法以批准身份运行就拒绝。客户机以高级权限运行代理时，普通用户的宿主授权不能直接转换为客户机管理员权限 |
| Guest 内已有 SweepPkg | 先协商版本、架构、输出格式和能力，再在同一个 Guest 内采集命令与文件证据。需要独立验证二进制与系统库。缺失时不给客户机安装，报告可用的其他访问方式，由用户显式选择 |
| 共享目录 | 只说明有权看到的子树。标注共享源、目标路径、只读性、映射用户和嵌套挂载。宿主可访问的共享视图不能证明整个 Guest 的安装情况。共享目录的修改可能在删除虚拟机或恢复系统快照之后保留 |

先以平台接口取得运行状态、共享、网卡、磁盘引用和配置上限，再按权限采集 Guest 负载、内存和文件系统用量。查询磁盘链时遵循 [QEMU 对并发变化的警告](https://www.qemu.org/docs/master/tools/qemu-img.html)，运行中的虚拟磁盘优先取管理器统计。只有处于一致状态、已获授权的离线磁盘才考虑读取镜像元数据。共享基础盘、差分盘、快照与外部共享目录分别标明归属。系统快照是否覆盖全部磁盘、内存和设备须由平台证明，SweepPkg 软件快照只记录观察结果，不能还原系统。

macOS Guest 的下一步可复用现有 Mac 扫描逻辑，先验证[远程登录及访问授权](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac)、非交互工具路径和用户目录，预计另需 2–4 人周。Windows 可研究 [PowerShell 经 SSH 访问](https://learn.microsoft.com/en-us/powershell/scripting/learn/remoting/ssh-remoting-in-powershell-core?view=powershell-7)，路径、权限、应用登记、包管理器与统计口径需重新适配，预计只读试点另需 6–10 人周。两者均为已有可登录客户机上的增量工程估计，不计入首版。

<a id='container'></a>

## 附录乙　容器运行时与管理工具证据

建议先验证两个后端，Linux 原生 Docker Engine 和 Mac 上的 Docker Desktop。两者能用同一套 Docker 命令，也能暴露最关键的差异，即引擎所在系统、路径归属和磁盘计量边界。OrbStack 与 Colima 的 Docker 模式优先复用该适配器，各自通过实测再列入支持范围。以下是官方资料和公开源码所支持的判断，本轮没有连接运行时。源码链接指向上游分支，落地时应记录所测版本和提交。

### 乙一　六种运行方式

Context（Docker 客户端保存的连接配置）指向管理端点。端点背后的引擎管理容器和镜像。桌面应用还可能管理一台或多台 Linux 虚拟机。区分这三层，才能判断两个入口是否指向同一组资源。

| 对象 | 已核实的接口与平台 | 集成判断与验证重点 |
| --- | --- | --- |
| Docker Engine | [Linux 安装矩阵](https://docs.docker.com/engine/install/)按发行版列出架构，[Ubuntu](https://docs.docker.com/engine/install/ubuntu/)覆盖 x86_64 和 arm64。[版本化管理接口](https://docs.docker.com/reference/api/engine/)支持协商，兼容性受双方版本限制。 | 优先用已有 Docker CLI（命令行客户端）访问已授权的本地引擎。把 [API 参考](https://docs.docker.com/reference/api/engine/version/v1.57/)作为字段核查依据，不能要求所有机器达到该版本。 |
| Docker Desktop | [Mac](https://docs.docker.com/desktop/setup/install/mac-install/)有 Apple Silicon 和 Intel 安装包，默认设置未必创建公共套接字。[Linux 版](https://docs.docker.com/desktop/setup/install/linux/)列出 x86_64，依赖 KVM（Linux 内核虚拟化），可与原生引擎并存，启动时会选中独立的 `desktop-linux`。 | 复用 Engine。检查 Desktop 和原生引擎是否分别持有同名容器。Desktop 的 Linux 虚拟机作为资源归属节点，默认不提供独立开关机操作。[绑定挂载可映射到原生宿主](https://docs.docker.com/engine/storage/bind-mounts/)。 |
| OrbStack | [两类 Mac 均有支持](https://docs.orbstack.dev/docker/)，提供 Docker 引擎、Compose 和 `orbstack` 连接配置，可能创建公共套接字软链接。[引擎和 Linux Machines 同处一台底层虚拟机](https://docs.orbstack.dev/architecture)。 | 沿用 Docker 接口。把 Machine 和容器显示为独立操作对象，共用底层存储边界。[访达中的容器、镜像和卷](https://docs.orbstack.dev/features/native-files)是额外访问路径，不能再计一次空间。 |
| Colima | [支持 Intel 与 Apple Silicon Mac 及 Linux](https://github.com/abiosoft/colima#runtimes)。每个 [Profile（独立实例）](https://colima.run/docs/profiles/)有自己的虚拟机和数据。默认 Docker，另可选 containerd、Incus 等。[源码](https://github.com/abiosoft/colima/blob/main/environment/container/docker/context.go)按实例创建 Docker 连接配置和套接字路径。 | 只复用 Docker 模式。先辨认实例和运行时，再关联其 [Lima 虚拟机](https://colima.run/docs/faq/)。其他模式记录实际后端并标明适配器未支持。切换实例不能沿用上一台的写计划。 |
| Podman | [Linux 可原生使用，Mac 借助 Linux 虚拟机](https://docs.podman.io/en/latest/markdown/podman-machine.1.html)。[Podman 6 的 Mac 客户端仅支持 Apple Silicon](https://github.com/podman-container-tools/podman/blob/main/CONTRIBUTING.md)，不能从[桌面应用的 Intel 下载项](https://podman-desktop.io/downloads/macos)推断引擎支持。[服务](https://docs.podman.io/en/latest/markdown/podman-system-service.1.html)提供 Docker v1.40 兼容层和原生 Libpod 接口，未支持的版本号也可能被接受。 | 先独立验证列表、详情、挂载、资源字段。需原生信息时显式选择 Podman 适配器。[普通用户模式缺少网络统计](https://docs.podman.io/en/latest/markdown/podman-stats.1.html)，返回缺失原因。按用户和权限域区分存储，不能自动换到管理员端点。 |
| Apple Container | [上游要求 Apple Silicon 和 macOS 26 及以上](https://github.com/apple/container#requirements)。[每个 Linux 容器单独使用轻量虚拟机](https://github.com/apple/container/blob/main/docs/technical-overview.md)，通过 XPC（macOS 进程间通信）协调。[原生命令](https://github.com/apple/container/blob/main/docs/command-reference.md)支持 inspect、单次 stats、system df、镜像管理和单独的 machine 子命令。 | 单独适配原生 CLI。OCI（开放容器倡议）镜像互通不能证明 Docker 管理接口兼容。每个容器背后的虚拟机不再作为独立目标。上游另列的 machine 可单独评估，`machine run` 会按需开机，禁用作探测。保留 SweepPkg 本身的 macOS 13 基线。 |

授权直接影响部署选择。建议只调用用户已有且获准使用的工具，不在 SweepPkg 安装包中再分发。项目代码许可证分别见 [Moby（Docker 引擎核心）](https://github.com/moby/moby/blob/master/LICENSE)、[Podman](https://github.com/podman-container-tools/podman)、[Apple Container](https://github.com/apple/container/blob/main/LICENSE) 的 Apache-2.0 和 [Colima](https://github.com/abiosoft/colima/blob/main/LICENSE) 的 MIT。这些许可证不涵盖整套桌面产品、客户机镜像或镜像内所有软件。

[Docker Desktop 授权说明](https://docs.docker.com/subscription-billing/desktop-license/)列出的免费用途包括个人、教育、非商业开源及同时满足员工少于 250 人和年收入低于 1,000 万美元的小企业。超出免费范围的商业用途及政府机构需付费。[OrbStack 授权说明](https://docs.orbstack.dev/licensing)将个人非商业使用与专业用途分开，自由职业、企业、非营利组织及政府等专业使用须按用户授权。两者都不应成为使用本机功能的前提。

### 乙二　共享 Docker 接口的实际边界

| 用途 | 首选取证方式 | 不足时的处理 |
| --- | --- | --- |
| 发现与定位 | 通过已核准端点获取服务器信息、全部容器及完整 ID，按对象类型读取详情。记录引擎身份、权限域、存储后端、平台及客户端与服务端版本。 | 核对必要字段和具体能力。[Podman 兼容路由](https://github.com/podman-container-tools/podman/blob/main/pkg/api/server/register_containers.go)确实包含列表接口，但连通检查不能证明统计或执行可用。 |
| 资源与空间 | [单次 stats](https://docs.docker.com/reference/cli/docker/container/stats/)记录采样时间和单位。[system df](https://docs.docker.com/reference/cli/docker/system/df/)区分共享、独占和总大小，[CLI 实现](https://github.com/docker/cli/blob/master/cli/command/system/df.go)分别接收镜像、容器、构建缓存和卷。 | Linux CLI 会扣除一部分内存缓存，原始 API 则提供总数和缓存字段。CLI 的 JSON 也可能只有四舍五入后的单位字符串。保留来源、精度和口径，精确字节缺失时不计算精确差值。停止容器无实时样本。 |
| 文件与软件状态 | [容器 diff](https://docs.docker.com/reference/cli/docker/container/diff/)提供新增、修改和删除路径。关联镜像、挂载和前后清单，将路径变化与包变更分开展示。 | 这份列表不能证明修改者、完整内容变化或挂载卷历史。未取得两次独立证据时，不能声称某次 Agent 操作导致全部差异。 |
| 写入与身份 | 计划绑定已核准的端点与完整容器 ID，执行前重读详情、创建时间、状态和挂载。实际调用只传完整 ID。 | [Moby 的对象查找](https://github.com/moby/moby/blob/master/daemon/container.go)接受 ID、名称和前缀。[启动](https://github.com/moby/moby/blob/master/daemon/start.go)与[执行](https://github.com/moby/moby/blob/master/daemon/exec.go)均走该查找流程。分开的核验与执行存在时间窗口。并发替换无法排除时关闭该项写能力，不承诺原子校验。 |

建议落实以下四条规则。

1. **先识别连接意图。** [Docker Context](https://docs.docker.com/engine/manage-resources/contexts/)和 [CLI 参数](https://docs.docker.com/reference/cli/docker/)允许配置文件、环境变量和命令行改变连接。[客户端实现](https://github.com/docker/cli/blob/master/cli/command/cli.go)对显式主机等情形有专门分支。默认只展示登记信息和本地连接候选。禁止遍历连接所有端点、执行 `context use` 或导出含证书的配置。发现 SSH、TCP、未知转发、环境变量与所选端点冲突时，先拒绝隐式连接。已授权本地调用固定端点并隔离环境，防止后续命令跟随用户切换。Unix 套接字只是入口，仍需确认其背后的引擎。
2. **连接也有副作用。** [Docker Desktop 节能模式](https://docs.docker.com/desktop/use-desktop/resource-saver/)可按需唤醒底层虚拟机，部分列表请求可在休眠时完成。[Podman 的套接字激活机制](https://docs.podman.io/en/latest/markdown/podman-system-service.1.html)在客户端连接时就可能启动服务。无法证明探测符合授权时保留“未探测”，由用户先启动或单独授权相应动作。不得因探测失败主动启动平台。
3. **分别识别别名、存储和权限。** 同一已确认引擎、权限与存储域下的完整对象 ID 只统计一次，保留多个入口供展示。不同域的相同内容摘要只说明内容一致。若两个转发端点关系不明，分列并暂缓汇总。[Desktop 切换镜像存储](https://docs.docker.com/desktop/features/containerd/)时旧对象会隐藏并继续占盘。存储域变化或无法确认连续性时，停止计算删除数和释放量。
4. **创建容器要隔离客户端配置。** [Docker 代理设置](https://docs.docker.com/engine/cli/proxy/)和[创建命令源码](https://github.com/docker/cli/blob/master/cli/command/container/create.go)表明客户端会合并代理变量。仅清空子进程环境仍可能泄露代理凭据。使用无宿主代理和凭据的独立客户端配置，或显式构造受限接口请求。已有容器的 [exec 会继承创建时的环境](https://docs.docker.com/reference/cli/docker/container/exec)，禁止将完整环境、原始详情和原始日志写入回执。[引擎控制权可影响宿主文件](https://docs.docker.com/engine/security/)，不为 Agent 开放原始管理套接字或任意参数透传。

### 乙三　Compose 边界与替代工具

Compose（用配置管理多容器应用）应保留项目级控制权。根据[官方标签定义](https://github.com/docker/compose/blob/main/pkg/api/labels.go)展示项目、服务和具体副本，标签只用于分组。授权对象仍为一个已核实的容器。禁止顺带操作其他副本、网络、卷或按标签所给路径读取宿主配置。[项目启动可能重建容器](https://docs.docker.com/reference/cli/docker/compose/up/)，旧计划随之失效。[项目下线](https://docs.docker.com/reference/cli/docker/compose/down/)可影响多个容器和网络，另加选项还会删除卷。项目级变更应交由原有 Compose 工作流，持久化建议指向对应构建文件和依赖清单。

| 替代方案及已具备能力 | 对 SweepPkg 的影响 |
| --- | --- |
| [Docker Desktop](https://docs.docker.com/desktop/use-desktop/container/)已覆盖项目分组、运行控制、端口、挂载、终端、文件变化和统计，[镜像视图](https://docs.docker.com/desktop/use-desktop/images/)还支持检查和删除空间预估。[OrbStack](https://docs.orbstack.dev/features/native-files)可直接浏览容器、卷和镜像文件。 | 单机日常管理已很成熟。首版可提供定位信息，把完整文件浏览、交互终端和持续监控交给原工具。 |
| [Podman Desktop](https://github.com/podman-desktop/podman-desktop#features)管理多个引擎、容器、镜像、Pod 和卷，支持[配置 Docker 兼容环境](https://podman-desktop.io/docs/migrating-from-docker/managing-docker-compatibility)。[Rancher Desktop](https://docs.rancherdesktop.io/ui/preferences/container-engine/general/)可选择 dockerd 或 containerd，切换时原对象暂不可见。 | 同一个管理应用下可能出现不同后端。只复用已核准引擎，避免安装、切换、接管其运行时。两项目分别见 [Podman Desktop 源码](https://github.com/podman-desktop/podman-desktop)和 [Rancher Desktop 许可](https://github.com/rancher-sandbox/rancher-desktop/blob/main/LICENSE)。 |
| [Portainer](https://docs.portainer.io/admin/environments)支持集中管理多个环境、[应用栈](https://docs.portainer.io/user/docker/stacks)和[容器统计](https://docs.portainer.io/user/docker/containers/stats)。[社区版源码](https://github.com/portainer/portainer)采用 zlib 许可，商业版需单独评估。 | 若诉求只是集中查看和控制多台引擎，现有产品已可替代。避免自建控制服务器。验证价值时应比较同一开发任务下，现有工具配脚本与 SweepPkg 谁能更少人工核对、准确指出依赖和持久化影响。 |
