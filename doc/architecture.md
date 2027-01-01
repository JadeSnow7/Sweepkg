# Sweepkg 架构

- v0.4.0 增加显式目标读取与离线比较。[验收记录](acceptance/v0.4.0.md)区分模拟与实机覆盖。
- 最后更新　2026-12-29

## 总览

本机扫描、分析、操作计划和审计由 `SweepPkgCore` 提供。命令行程序 `sweep-pkg` 解析参数、按命令选择登记信息、编排调用并格式化输出。`SweepPkgPresentation` 将同一份报告投影成界面可用的查询结构。单独的 [macOS SwiftUI 应用](unification/macos.md)直接调用这两个库。[共享数据边界和迁移顺序](unification/architecture.md)说明新增入口。

```mermaid
flowchart TB
  dev["开发者（终端）"] --> cli
  agent["AI Agent / Atomium"] --> cli
  gui["Sweepkg macOS 工作区"] --> presentation
  gui --> core

  subgraph pkg["Swift 包 SweepPkg"]
    cli["sweep-pkg<br/>命令行程序"] --> core["SweepPkgCore<br/>共享业务库"]
    presentation["SweepPkgPresentation<br/>界面数据"] --> core
  end

  core --> brew["brew"]
  core --> npm["npm (多环境)"]
  core --> py["python3 -m pip (多环境)"]
  core --> gem["gem"]
  core --> cargo["cargo"]
  core --> uv["uv tool"]
  core --> files[("本机登记簿、快照、清单与操作回执")]
```

## v0.4.0 跨目标读取边界

[ADR 0009](decisions/0009-v040-read-only-targets.md) 确认了只读试点范围。[ADR 0010](decisions/0010-v040-unified-json-v2.md) 确认共用一套数据模型和 JSON v2，显式目标快照以 `kind: "target_snapshot"` 区分并要求 `target`。未指定目标时仍沿用原本机调用。

| 概念 | 回答的问题 | 示例 |
| --- | --- | --- |
| Target（操作目标） | 在哪里观察 | 本机、Docker 容器、已有 Lima 虚拟机或本地镜像 |
| Provider（包管理适配器） | 通过哪种包管理方式读取 | pip |
| Environment（运行环境） | 哪一套工具和安装根 | 项目使用的 Python 3.12 虚拟环境 |
| Package（软件包安装实例） | 该环境中安装了哪份软件 | 指定位置和版本的 numpy |

```mermaid
flowchart TB
  cli["命令行入口"] --> select{"显式选择目标？"}
  select -->|否| local["沿用本机扫描与现有输出"]
  select -->|是| resolve["核实目标、范围、权限与能力"]
  resolve -->|无法确认| stop["返回原因和不可用范围"]
  resolve -->|本地镜像| image["只读镜像身份与平台信息"]
  resolve -->|获准读取的运行环境| read["同一目标内的命令、文件、用户和系统信息"]
  read --> scan["按目标分开采集包与依赖"]
  scan --> report["记录覆盖范围并按意图比较"]
  image --> report
  read -->|访问失败| stop
```

- CLI 的 `TargetOptions` 在调用本机环境发现、路径验证与依赖文件读取之前选择目标。未指定目标时不会调用 Docker 或 Lima。
- `SweepPkgCore/Targets/TargetRuntime.swift` 负责解析目标、读取管理端元数据、核对登记和批量采集。显式选择的三类运行环境使用同一段固定 Python 脚本，在目标内部读取指定虚拟环境。镜像只走元数据读取。
- 采集结果复用 `ProviderScanRecord`、`EnvironmentScanRecord`、`PackageRecord` 和 `SnapshotDocument`。字段含义见 [JSON 规格](spec/json-output.md#target-v2)。控制端保存文件，客体路径只在客体解释。
- `SnapshotDiffer` 先判断同一实例的证据是否充分，再调用现有环境比较逻辑。`EnvironmentComparisonDocument` 则按共同角色和规范包名对齐，不能从跨目标重复安装推导卸载建议。
- `SweepPkgCore` 保持零外部包依赖。新目标不接入现有本机写操作。详见[只读规格](spec/v0.4.0.md)。

按 [ADR 0011](decisions/0011-v040-target-identity.md)，临时查看无需登记。长期追踪由用户首次主动登记，后续用户发起且获准的读取自动复核实例。能核实原实例的改名可续接历史，同名重建按新实例处理，身份不足仅保留本次观察。登记不代替访问授权，不触发后台探测或自动改绑。历史文件离线比较不连接目标，仍可按明确项目角色独立比较清单。

[ADR 0012](decisions/0012-v040-target-read-access.md) 确认本机扫描沿用现有 Swift 实现。跨目标读取优先复用本机已有的 Docker 与 Lima 命令行工具。控制端可以分析从同一目标批量取回的工具输出和文件。镜像仅查看本地元数据。首版不在目标内安装组件，不增加常驻服务，也不直接调用平台管理接口。

[ADR 0013](decisions/0013-existing-vms.md) 确认优先接入用户已有的虚拟机。原平台负责创建和运行虚拟机，管理磁盘、网络与系统快照。Sweepkg 负责发现实例、查看状态、盘点软件和比较环境。首版仍限 Lima Linux 虚拟机只读试点。

## 后续跨目标写入（已确认，待实现）

按 [ADR 0014](decisions/0014-target-write-approval.md)，用户先批准具体演练计划。调用方显式传入 `--apply` 后，Sweepkg 在写入前复核操作内容、目标、执行用户、权限、挂载关系和影响范围。发现变化时立即停止，说明差异，重新演练并取得批准。身份、范围或数据归属不明时禁止执行，`--force` 不能绕过复核。现有本机操作保持不变，v0.4.0 跨目标能力仍为只读。

## 后续镜像分析（已确认，待实现）

v0.4.0 仅查看本地镜像的身份、平台和基础元数据。后续按 [ADR 0015](decisions/0015-image-analysis.md) 先导入已有的 SBOM（软件物料清单），记录来源、覆盖范围、镜像摘要和平台。清单不足以回答实际问题时，再评估调用用户已安装的 Syft（软件包扫描工具）。需要核对文件来源和共享空间时，才考虑自行静态解析镜像层。

无法对应到目标镜像的清单仅供参考。清单没有记录依赖时，依赖情况未知。分析全程不执行镜像内程序，不自动安装工具。

## 目录结构

```
Package.swift
LICENSE                   当前 GPL-3.0-only 全文
NOTICE                    版权、素材与第三方声明
LICENSES/                 历史与第三方许可原文
README.md
Sources/
  SweepPkgCore/            扫描库
    Model/                 Package、PackageScanResult、PackageEnvironment
    Identity/              PackageIdentity、PathNormalizer、PortablePath、SHA256、EcosystemRegistry
    Discovery/             EnvironmentDiscoverer、Python/Node 环境发现（M1）
    Analysis/              依赖图、重复安装、路径、磁盘、内存与开发空间分析
    Registry/              本机环境与工作区登记
    Links/                 链接检查、修复计划和受控执行
    Operations/            包操作计划、执行与审计
    Manifest/              环境清单导出、检查与同步计划
    Scanner/               PackageProvider 协议、PackageScanner
    Providers/             Homebrew（Formula + Cask）、npm、pip、gem、cargo、uv_tool
    Support/               ToolLocator、ProcessRunner、StrictJSON
    Snapshot/              快照读写（v2 + v1 兼容）、快照比较
  SweepPkgPresentation/    目录、项目、包关系、计划和验证的只读数据投影与请求取消
  SweepPkgCLI/             命令行程序，产物名为 sweep-pkg
    Commands/              每个子命令一个文件
    Output/                文本表格、JSON 输出
Tests/
  SweepPkgCoreTests/
    Fixtures/              从真实机器采集的包管理器输出样本
  SweepPkgCLITests/
  Integration/
    smoke.sh               对构建产物的端到端检查
    agent_smoke.py         独立运行和旧版本交叉读取
    validate-agent-schema.cjs  可选的 JSON Schema 正反例验证
macOS/                     三栏工作区单独声明的 Swift 包
  Sources/SweepPkgMac/     SwiftUI、AppKit 窗口、交互及隔离示例
  Tests/                   桌面单元测试、同数据 CLI 对照和独立窗口验收
doc/                       本文档目录
```

## 依赖规则

| 模块 | 可以依赖 | 不可以依赖 |
| --- | --- | --- |
| `SweepPkgCore` | Swift 标准库、Foundation、按平台编译的本地探针 | 命令行、展示层、界面框架和无条件的 macOS 专用依赖 |
| `SweepPkgCLI` | `SweepPkgCore`、`swift-argument-parser`（见 ADR 0003） | 展示层与 App |
| `SweepPkgPresentation` | `SweepPkgCore` 与 Swift 并发库 | CLI、SwiftUI、AppKit、独立扫描规则 |
| `SweepPkgMac` | 根包的 Core 和 Presentation、SwiftUI、AppKit 与 Darwin | CLI 可执行程序、旧仓构建产物、特权助手与重复的扫描规则 |
| 测试 | 被测模块、XCTest 或 Swift Testing | 真实的包管理器（单元测试用样本，端到端测试才调用真实工具） |

不使用 SwiftSweep 的系统权限框架、数据库和特权辅助进程。

## 一次 `list --json` 的流程

```mermaid
sequenceDiagram
  participant U as 调用方
  participant C as sweep-pkg
  participant S as PackageScanner
  participant P as 各适配器
  participant T as 外部工具

  U->>C: sweep-pkg list --json
  C->>S: scanAll()
  par 并发扫描
    S->>P: scan()
    P->>T: 运行只读命令（如 brew list --formula --versions）
    T-->>P: 标准输出
    P-->>S: PackageScanResult
  end
  S-->>C: 按固定顺序排好的结果
  C-->>U: JSON（结构见 spec/json-output.md）
```

`PackageScanner` 是 actor（Swift 里保证同一时间只有一个任务访问其内部状态的类型），用 TaskGroup（任务组，一次启动多个并发任务并收集结果）同时扫描所有适配器，最后按注册顺序排序，保证每次输出顺序一致。

## 从 SwiftSweep 提取的对照表

基线：SwiftSweep 提交 `ab62275f30aa95fa2f7c2f591382cc61aacb02d4`（v1.7.6）。原路径都在 `Sources/SwiftSweepCore/` 下。

| 原文件 | 新位置 | 处理方式 |
| --- | --- | --- |
| `PackageScanner/PackageProvider.swift` | `Model/`、`Scanner/` | 保留公共接口。`PackageScanResult` 增加 `isComplete`、`executablePath` 两个字段，均有默认值，原调用方式不变 |
| `PackageScanner/PackageScanner.swift` | `Scanner/` | 原样保留：默认适配器列表、`scanAll()`、`scan(providerID:)`、`availableProviderIDs()` |
| `PackageScanner/ToolLocator.swift` | `Support/` | 保留接口，修改行为：先查当前 `PATH`，再查原有固定目录；子进程继承当前环境变量；不再写死 `HOMEBREW_PREFIX=/opt/homebrew`（原写法在 Intel Mac 上是错的） |
| `PrivilegedHelper/ProcessRunner.swift` | `Support/` | 保留超时、输出大小上限、退出原因。去掉可执行文件白名单和签名检查（见 ADR 0003）。增加一个协议，便于测试时替换成假的执行器 |
| `PackageScanner/Providers/HomebrewProvider.swift` 等 4 个文件 | `Providers/` | 只保留扫描部分，去掉卸载、升级、清理、过期检查。修复多版本解析（见 spec/providers.md） |
| `PackageScanner/PackageOperator.swift` | 不提取 | 写操作不在首版范围 |
| `PackageIdentity.swift`、`PathNormalizer.swift`、`EcosystemRegistry.swift` | `Model/`、`Identity/` | M1 提取并跨平台改造：macOS 用系统 `CryptoKit`，Linux 用内置纯 Swift SHA-256（见 ADR 0004）；去掉 `sysctlbyname` 改为复用 `HostInfo`；修复路径替换前缀边界问题；统一 `EcosystemRegistry` 显示名 |
| `DependencyGraphService.swift`、`GraphStore.swift`、`PackageSizeCalculator.swift`、`BrewJsonProvider.swift`、`NpmJsonProvider.swift`、`PipMetadataProvider.swift` | `Analysis/` | M2 评估后不引入 SQLite/`GraphStore`，重写为纯内存按环境隔离的 `DependencyGraph`、轻量 4 生态依赖采集器、重复安装/失效路径检查器与跨平台 `lstat` + inode 去重磁盘统计（见 ADR 0005） |

"保留公共接口"的含义：类型名、协议要求、公开方法签名不变，原 SwiftSweep 里调用这些类型的代码换个 import 就能编译。只读扫描以外的方法（如 `uninstall`）不提取。

提取时在提交信息里注明原文件路径和基线提交，方便以后追溯。
