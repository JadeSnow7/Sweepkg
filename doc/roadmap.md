# Sweepkg 路标图

- 状态：已确认
- 最后更新　2026-12-30
- `v0.5.0` 已于 2026-12-30 发布。[统一架构](unification/architecture.md)提供独立 CLI 和共享展示模型，[macOS 三栏只读工作区](unification/macos.md)采用已确认的[方案 A](unification/gui-review.md)。[M4 仍延后](decisions/0017-v040-before-m4.md)。

## 一句话目标

用 Swift 帮助开发者和 AI Agent 查清软件装在哪里、依赖什么、占用多少空间，以及一次任务实际改变了什么。

## 阶段总览

```mermaid
flowchart LR
  M0["M0 · 第 1 周<br/>重新提取 + 首次验收"] --> M1["M1 · 第 2–3 周<br/>多环境 + 稳定实例标识"]
  M1 --> M2["M2 · 第 4 周<br/>依赖 / 重复安装 / 磁盘占用"]
  M2 --> M3["M3 · 第 5 周<br/>体验打磨 + v0.1.0/v0.1.1 发布"]
  M3 --> V020["v0.2.0 · 开发空间深度分析<br/>星图/内存/Worktree/语义磁盘"]
  V020 --> V030["v0.3.0 · 主动包管理与链接引擎<br/>登记簿/重链接/安全闸门/清单复现"]
  V030 --> V040["v0.4.0 · 跨目标只读盘点与比较"]
  V040 --> V050["v0.5.0 · 统一架构<br/>Agent 接口/macOS 只读工作区"]
  V050 -.-> M4["M4 · Atomium 集成（延后）"]
```

| 阶段 | 建议时间 | 目标 | 状态 |
| --- | --- | --- | --- |
| M0 | 第 1 周 | 从 SwiftSweep 提取扫描代码，做出首版 5 个命令，在真实 Mac 上验收 | 已完成（见 [acceptance/m0.md](acceptance/m0.md)） |
| M1 | 第 2–3 周 | 识别多个运行环境，给每个安装实例一个稳定标识；新增 Cargo、uv 适配器 | 已完成（见 [acceptance/m1.md](acceptance/m1.md)） |
| M2 | 第 4 周 | 分析重复安装、依赖关系、失效路径和磁盘占用 | 已完成（见 [acceptance/m2.md](acceptance/m2.md)） |
| M3 | 第 5 周 | 完善终端体验和文档，发布 v0.1.0 / v0.1.1，提供 Homebrew Tap 与官方 Skill | 已完成（见 [acceptance/m3.md](acceptance/m3.md)） |
| v0.2.0 | 第 6 周 | 预埋依赖星图与语义磁盘分块树数据底座；新增内存快照、Git/Worktree、编译产物、包/AI 缓存与一站式可回收体检 | 已完成（见 [acceptance/v0.2.0.md](acceptance/v0.2.0.md)、[ADR 0007](decisions/0007-v020-dev-space-and-ui-foundation.md)） |
| v0.3.0 | 第 7 周 | 读写严格分层：新增环境登记簿、链接诊断与原子重链接、重复包白盒治理、带安全闸门与自动快照审计的 `ops` 写操作、以及跨生态 `manifest` 清单复现 | 已完成（见 [acceptance/v0.3.0.md](acceptance/v0.3.0.md)、[spec/v0.3.0.md](spec/v0.3.0.md)、[ADR 0008](decisions/0008-v030-active-management-and-links.md)） |
| v0.4.0 | 已发布 | 保持本机兼容，验证 Docker 容器与 Lima Linux 虚拟机的只读扫描、三方比较和本地镜像身份查看 | [功能已实现](spec/v0.4.0.md)，[实机验收部分完成](acceptance/v0.4.0.md) |
| v0.5.0 | 2026-12-30 | 统一 Swift 核心、共享展示模型与独立 CLI，提供 Agent 只读接口和原生 macOS 三栏只读工作区 | 已发布，见[统一架构](unification/architecture.md)、[Agent 接口](spec/agent-cli.md)和[macOS 工作区](unification/macos.md) |
| M4 | 延后 | Atomium 在 Agent 任务前后调用快照与空间体检，生成依赖与空间变更报告 | [本地模拟已核对](notes/2026-12-12-multi-environment-design.md#atomium)，真实任务待验收 |

时间是建议值。每个阶段以"完成标准"全部满足为准，进度取决于实机验收和扫描质量。

## 与纪要相比的变化

2026-12-10 纪要（[notes/2026-12-10-project-notes.md](notes/2026-12-10-project-notes.md)）假设已有一份原型可以导入。核对后发现：

- 纪要中的提取基线 `ab62275` 是 SwiftSweep 自身的 v1.7.6 发布提交，其中没有 `sweep-pkg` 代码，也没有 `Tests/Integration/smoke.sh`，其他分支也没有。
- 因此 M0 从"导入原型"改为"从 SwiftSweep 重新提取并实现"（见 [ADR 0001](decisions/0001-standalone-repo-and-baseline.md)）。
- SwiftSweep 仓库当时没有许可证文件，早期 SweepPkg 采用 Apache-2.0。当前公开版源码采用 GPL-3.0-only，历史决定及变更见 [ADR 0002](decisions/0002-license.md)。

---

## M0 · 重新提取与首次验收

**目标**：在本仓库里跑通 `providers`、`list`、`search`、`snapshot save`、`snapshot diff` 五个命令，并在真实 Mac 上验收。

**交付物**

- 可构建的 Swift 包：扫描库 `SweepPkgCore` + 命令行程序 `sweep-pkg`（结构见 [architecture.md](architecture.md)）
- 历史 M0 的 `LICENSE` 为 Apache-2.0 全文，现保存于 `LICENSES/Apache-2.0.txt`。当前公开版源码许可为 [GPL-3.0-only](../LICENSE)，声明见 [NOTICE](../NOTICE)。
- 根目录 `README.md` 提供安装与用法
- 单元测试、`Tests/Integration/smoke.sh` 端到端检查、CI（持续集成，每次提交自动构建和测试）
- `doc/acceptance/m0.md`：实机验收记录（验收时创建）

**任务拆分**

| 编号 | 内容 | 依据 | 工作类型 |
| --- | --- | --- | --- |
| M0.1 | 仓库骨架：`Package.swift`、目录、`LICENSE`、`.gitignore`、`README.md` | architecture.md | 工程配置 |
| M0.2 | 提取数据模型、扫描器、`ToolLocator`、`ProcessRunner`，按规格修正查找规则 | architecture.md、spec/providers.md | 源码实现 |
| M0.3 | 提取 5 个适配器的只读部分，修复多版本和 `default:` 解析问题，补解析测试 | spec/providers.md | 源码实现 |
| M0.4 | 快照保存与比较逻辑，补比较规则测试 | spec/snapshot-diff.md、spec/json-output.md | 源码实现 |
| M0.5 | 命令行入口、文本输出、JSON 输出、退出码 | spec/cli.md、spec/json-output.md | 源码实现 |
| M0.6 | `smoke.sh` 与 CI 配置 | spec/cli.md | 工程配置 |
| M0.7 | 真实 Mac 验收并写验收记录 | 下方完成标准 | 实机复核 |

**完成标准**

1. `swift build -c release --product sweep-pkg` 和 `swift test` 在本地和 CI 都通过。
2. `smoke.sh` 对构建产物检查 5 个命令的退出码和 JSON 结构。
3. 真实 Mac 上逐项核对：
   - `list` 结果和各包管理器自己列出的结果一致（抽查每个包管理器至少 5 个包）。
   - 同一个包装了多个版本（如 Homebrew 的 `openssl@3` 旧版本未清理），能看到全部版本。
   - 某个包管理器不存在时，显示为未安装，不报错。
   - 人为让某个包管理器扫描失败（如临时改坏 `PATH`），`snapshot diff` 把它标为无法比较，不会报成整批移除。
   - 装一个 npm 全局包前后各存一份快照，`diff` 正确报告新增。
4. 验收结果写入 `doc/acceptance/m0.md`，路标图状态更新。

**风险**

- 没有原型可对照，工作量比纪要估计的大。
- 包管理器输出格式随版本变化。对策：解析测试使用从真实机器采集的输出样本。

---

## M1 · 多环境与稳定实例标识

**目标**：同一个包在不同环境各装一份时，能分别查到。例如两个 Python 虚拟环境各装一份 NumPy，结果是两条记录。

**交付物**

- 环境发现：找出机器上的多个 Python 解释器 / 虚拟环境、多个 Node 版本等，具体范围在 M1 规格中确定。
- 安装实例标识：评估复用 SwiftSweep 的 `PackageIdentity`（包身份）和 `PathNormalizer`（路径规范化）。
- 新适配器：优先 Cargo、uv，其次 pipx、pnpm。
- 若 JSON 结构有不兼容变化，`schemaVersion` 升到 2，`diff` 能读旧版快照。

**完成标准**

- 两个虚拟环境各装一份 NumPy，`list` 显示两条记录，标识不同。
- 同一环境连续扫描两次，所有标识不变。
- 新适配器各自有解析测试和实机核对记录。

**已知问题与决策**：M1 相关技术选型（D5 跨平台 SHA-256、D7 `schemaVersion: 2`、D8 多环境默认范围、D9 `uv_tool` 与范围边界）已确认并记入 [ADR 0004](decisions/0004-m1-tech-decisions.md)。

---

## M2 · 依赖、重复安装与磁盘占用

**目标**：回答"哪些包重复装了""删掉某个包会影响谁""这些包一共占多少空间"。

**交付物**

- 依赖关系：评估复用 SwiftSweep 的 `DependencyGraphService`（依赖图服务），先在内存里计算，不引入数据库。
- 重复安装：同名包在多个环境 / 多个包管理器中出现。
- 失效路径：记录的安装目录已不存在。
- 磁盘占用：评估复用 `PackageSizeCalculator`。区分共享依赖和独占空间，共享部分不重复计数。
- 快照比较报告新增依赖变化。
- 新增命令的名称和参数在 M2 规格中确定。

**完成标准**

- 对一台真实 Mac，磁盘统计的总数与 `du` 结果误差在可解释范围内，并在验收记录中说明误差来源。
- 重复安装和失效路径各有测试用例。

---

## M3 · 体验打磨与 v0.1.0 发布

**目标**：工具可以给别人用。

**交付物**

- 终端输出：表格对齐；输出到管道（非终端）时自动去掉颜色。
- Shell 补全（按 Tab 自动补全命令和参数），支持 zsh、bash、fish。
- 错误提示：告诉用户出了什么错、可以怎么做。
- 使用文档：根目录 `README.md` 和 `sweep-pkg --help`。
- Homebrew Tap（自维护的安装配方仓库）和安装配方。
- 发布 v0.1.0。

**完成标准**

- 全部验收项通过后才打 `v0.1.0` 标签。
- 在一台干净的 Mac 上用 `brew install` 实际装一遍并跑通 5 个命令。

---

## M4 · Atomium 集成（延后）

**目标**：Atomium 在 Agent 任务前后各保存一份快照，生成依赖变更报告。

**分工**：Sweepkg 提供快照和比较数据；任务隔离、报告展示由 Atomium 负责。

**交付物**

- 双方核对实际使用的字段和失败处理后，将[现有 JSON v2 规格](spec/json-output.md)标记为已确认，作为对 Atomium 的接口约定。
- 一份集成示例：Atomium 调用 `sweep-pkg snapshot save` 和 `sweep-pkg snapshot diff --json` 的方式。
- 如 Atomium 需要新字段，按 JSON 版本规则加字段，不破坏已有字段。

### 使用现有 v2 的调用示例

假设 Atomium 已分配隔离环境，工作目录里已有可信的 Python 虚拟环境 `.venv`。`$EVIDENCE_DIR` 指向控制端为本次任务创建的独立证据目录，Agent 无权修改其中的文件。以下命令分步调用，每一步都要检查结果。`--only-env-path` 只限定扫描范围。

```bash
sweep-pkg snapshot save "$EVIDENCE_DIR/before.json" --provider pip --env-path ./.venv --only-env-path --strict --json
sweep-pkg disk ./.venv --json
# 基线核验通过后，由 Atomium 运行已授权的依赖安装与测试任务
sweep-pkg snapshot save "$EVIDENCE_DIR/after.json" --provider pip --env-path ./.venv --only-env-path --strict --json
sweep-pkg disk ./.venv --json
sweep-pkg snapshot diff "$EVIDENCE_DIR/before.json" "$EVIDENCE_DIR/after.json" --json
```

1. 每次保存要求退出码为 0，并核对 `snapshot_saved` 摘要中只有 `pip`，其 `status=ok`、`complete=true`、`environmentCount=1`。打开快照核对环境 ID、根目录和解释器确实属于本次任务，前后两次一致。未发现解释器时，`--strict` 也可能返回 0。严格检查失败时，已写出的文件仅作失败证据。
2. 比较时要求 `summary.incomparable=0`，核对 `changes[]` 中的环境、包名、变更类型和版本。检查依赖采集警告及涉及包的 `dependencies`。缺少依赖证据时单列未知，不能据此断言依赖未变化。详见[比较规则](spec/snapshot-diff.md)。
3. 控制端分别保存两次 `disk` 的 JSON 输出，核对 `targetPath`、`warnings` 和实际覆盖范围。只比较同一授权目录的逻辑大小和已分配空间，不能将差额解释为宿主已释放的空间。

本地模拟发现，两个路径可能因为父目录别名而写法不同。前后采集沿用同一工作目录和路径写法，核验时同时检查环境 ID、规范化后的环境根和环境内的解释器入口。多个虚拟环境可能共用一个解释器。详见[模拟记录与局限](notes/2026-12-12-multi-environment-design.md#atomium)。

**完成标准**

Atomium 运行一个真实安装依赖的 Agent 任务，报告能追到任务、前后快照、原生安装结果和两次目录测量，新增或变化项逐一相符。模拟测试单列，不计作真实任务验收。

---

## v0.4.0 · 跨目标只读盘点与比较

按 [ADR 0009](decisions/0009-v040-read-only-targets.md) 实施。先验证本机兼容、操作目标的身份与可用能力，再用一个已授权 Docker 端点和一台已有 Lima Linux 虚拟机核对软件清单，查看本地镜像身份。只读范围限定新增的跨目标能力，原有本机命令保留。

完成标准见[功能规格](spec/v0.4.0.md)。实机对照必须区分同路径的不同安装实例、真正的版本差异和无法比较的范围。新目标的启停、创建、删除和包写入另行评估。[镜像深度分析](decisions/0015-image-analysis.md)安排在本版之后，尚未排期。

---

## v0.5.0 · 统一架构与 macOS 只读工作区

已于 2026-12-30 发布。`SweepPkgCore`、`SweepPkgPresentation` 和独立 `sweep-pkg` CLI 共用数据模型，CLI 无 GUI 依赖。新增 Agent 只读命令、JSON v2 Schema 契约和本机只读元数据读取模式。macOS 14+ 三栏 SwiftUI 工作区提供概览、开发空间分块图、软件包星图、依赖闭包、内存基线比较与只读回收预览、示例复测。详见[统一架构](unification/architecture.md)、[Agent 接口](spec/agent-cli.md)和[macOS 工作区](unification/macos.md)。M4 的 Atomium 实际任务验收仍延后。

---

## 后续选项（未排期）

以下方向尚未排期。

- SQLite 数据库保存历史快照
- 交互式终端界面
- MCP（Model Context Protocol，模型上下文协议，让 Agent 以标准方式调用工具）服务
- macOS 工作区的正式分发与旧 App 用户偏好迁移
- 跨目标写操作和资源清理

---

## 下一阶段已确认的技术决定

| 编号 | 问题 | 状态 |
| --- | --- | --- |
| D27 | 保留 M4 真实任务验收，v0.4.0 限于跨目标只读验证 | 已确认，见 [ADR 0009](decisions/0009-v040-read-only-targets.md) |
| D28 | 统一 JSON v2，目标快照以 `kind: "target_snapshot"` 区分，共用数据模型 | 已实现，见 [ADR 0010](decisions/0010-v040-unified-json-v2.md) |
| D29 | 临时查看无需登记，长期追踪由用户主动登记，每次获准读取复核实例 | 已实现，Docker 可登记，见 [ADR 0011](decisions/0011-v040-target-identity.md) |
| D30 | 通过已有 Docker、Lima 命令行工具按授权批量读取同一目标 | 已实现，实机验收部分完成，见 [ADR 0012](decisions/0012-v040-target-read-access.md) |
| D31 | 后续优先接入用户已有虚拟机，暂不自建运行平台 | Lima 已接入，未实机验收，见 [ADR 0013](decisions/0013-existing-vms.md) |
| D32 | 未来跨目标写入只执行已批准的演练计划，执行前复核，条件变化后重新演练并确认 | 已确认，待实现，见 [ADR 0014](decisions/0014-target-write-approval.md)。v0.4.0 跨目标能力仍为只读 |
| D33 | 先导入已有 SBOM（软件物料清单），按需评估用户已安装的 Syft，必要时再自行解析镜像层 | 已确认，待实现，见 [ADR 0015](decisions/0015-image-analysis.md) |
| D34 | 首轮只读验证后，用 12 对真实任务比较正确完成率、人工核对与返工时间，以及四类严重错误的发生次数 | 标准已确认，尚未试验，见 [ADR 0016](decisions/0016-expansion-criteria.md) |

D27–D34 的范围已确认。[ADR 0017](decisions/0017-v040-before-m4.md) 将 v0.4.0 提前到 M4 之前。D34 只用于判断之后是否扩大投入。[完整设计报告](notes/2026-12-12-multi-environment-design.md#decisions)保留原讨论顺序。

### 历史决定

M0 相关的 5 项决定（D1–D4、D6）已确认并记入 [ADR 0003](decisions/0003-m0-tech-decisions.md)；M1 相关的 4 项决定（D5、D7–D9）已确认并记入 [ADR 0004](decisions/0004-m1-tech-decisions.md)；M2 相关的 4 项决定（D10–D13）已确认并记入 [ADR 0005](decisions/0005-m2-tech-decisions.md)；M3 相关的 4 项决定（D14–D17）已确认并记入 [ADR 0006](decisions/0006-m3-release-and-ux.md)。

| 编号 | 问题 | 结论 / 建议 | 理由 | 代价 | 状态 |
| --- | --- | --- | --- | --- | --- |
| D1 | 命令行参数怎么解析 | 用 swift-argument-parser（苹果官方的命令行参数库，SwiftSweep 已在用） | 自动生成 `--help` 和 Shell 补全（M3 需要），子命令写法清晰 | 命令行程序多一个依赖；扫描库仍只依赖 Foundation | 已确认（ADR 0003） |
| D2 | 最低 Swift 版本和 macOS 版本 | `swift-tools-version: 6.0`，macOS 13 及以上 | Swift 6 的并发检查能提早发现数据竞争；macOS 13 覆盖绝大多数在用机器 | 更老的系统用不了 | 已确认（ADR 0003） |
| D3 | CI 跑哪些平台 | macOS + Linux | 原型记录在 Linux 上测过；Linux 跑得快、免费额度多；Homebrew 也能装在 Linux 上 | 需要保证扫描库不用苹果专有框架 | 已确认（ADR 0003） |
| D4 | 部分包管理器扫描失败时退出码 | 仍返回 0，失败信息写在输出里 | Agent 能拿到其余结果；失败已在 JSON 的 `status` 字段中体现 | 只看退出码的脚本发现不了失败；可在 M3 加 `--strict` 选项 | 已确认（ADR 0003） |
| D5 | M1 指纹计算不用 CryptoKit 怎么做 | macOS 使用系统内置 `CryptoKit`，Linux 回退使用内置纯 Swift SHA-256（不引入 `swift-crypto`） | 保持扫描库零外部依赖，避免 Linux 编译 BoringSSL，双平台输出逐字节一致 | 需维护约 70 行标准 SHA-256 实现并交叉测试 | 已确认（ADR 0004） |
| D6 | 去掉 `ProcessRunner` 的可执行文件白名单 | 去掉，改为"只运行规格里写死的只读子命令" | 白名单是固定路径，会挡住虚拟环境、nvm 等目录里的工具，和"优先使用当前 `PATH`"冲突 | 失去一层防护；用测试检查每个适配器只发出规定的命令来补偿 | 已确认（ADR 0003） |
| D7 | M1 JSON `schemaVersion` 是否升到 2 | 升到 `2`，`snapshot diff` 向后兼容读取 v1 快照 | 引入多环境改变了结构和比较语义，符合版本规则 | 增加 v1 兼容解码与对齐逻辑 | 已确认（ADR 0004） |
| D8 | 多环境发现的默认扫描范围 | 默认扫当前激活环境 + 已知版本管理器固定目录 + 当前目录 `.venv`/`venv`，提供 `--env-path` 和 `--current-env-only` | 开箱可用且不递归全盘，避免隐私弹窗与性能问题 | 其他项目目录的 `.venv` 需通过 `--env-path` 指定 | 已确认（ADR 0004） |
| D9 | 新适配器 ID 与多环境边界 | `cargo` 与 `uv_tool`；M1 多环境先覆盖 Python（`pip`）和 Node（`npm`） | 与现有下划线风格一致、语义清晰、范围聚焦 | Ruby 多环境留待后续扩展 | 已确认（ADR 0004） |
| D10 | M2 新增 CLI 分析命令结构 | 4 个平级子命令：`deps`、`duplicates`、`doctor`、`size` | 少敲一层，贴近 `brew deps`/`brew doctor` 直觉 | 顶层命令增至 9 个 | 已确认（ADR 0005） |
| D11 | M2 JSON 版本与 `snapshot save` 依赖采集 | 保持 `schemaVersion: 2`（仅加可选字段）；`snapshot save` 默认采轻量依赖，提供 `--no-deps` | 零破坏，Agent 直接从 `snapshot diff` 拿依赖变更 | `snapshot save` 略增不到 1 秒 | 已确认（ADR 0005） |
| D12 | M2 磁盘占用口径 | POSIX `lstat`（`st_blocks * 512`）+ `(dev, ino)` 硬链接去重 + 不跟随符号链接 | 与 `du` 同口径，可解释且不重复计数 | 极小文件按文件系统块对齐计费 | 已确认（ADR 0005） |
| D13 | M2 依赖图存储与覆盖边界 | 纯内存计算（不引入 SQLite）；依赖图覆盖 Brew Formula / pip / npm / gem；磁盘占用覆盖全部 7 个生态 | 保持扫描库零外部依赖、跨平台构建极快 | 单次查询按需构建内存图 | 已确认（ADR 0005） |
| D14 | M3 Homebrew 分发方式 | 预编译二进制 GitHub Release（`release.yml`）+ Homebrew Formula 自动装补全 | `brew install` 秒装，无需用户安装 Xcode/Swift | 需维护 Release 工作流 | 已确认（ADR 0006） |
| D15 | M3 Tap 仓库与发布时机 | 复用现有 `JadeSnow7/homebrew-tap`，双平台 CI 与验收通过后打 `v0.1.0` 并实装验收 | 统一管理个人 Tap，避免多仓库碎片化 | — | 已确认（ADR 0006） |
| D16 | M3 是否加入 `--strict` | 加入 `--strict`，失败或不完整扫描时仍输出结果但返回退出码 `1` | 满足严格 CI 流水线需求 | — | 已确认（ADR 0006） |
| D17 | M3 终端着色策略 | TTY 自动语义着色；管道 / `NO_COLOR` / `TERM=dumb` / `--no-color` / `--json` 自动去色 | 终端更易读，脚本与管道零污染 | 列宽计算需剥离 ANSI 控制符 | 已确认（ADR 0006） |
| D18 | 原 SwiftSweep 能力取舍 | 保留并跨平台重构星图模型、语义分块树、Git/Worktree 与编译产物、白盒证据链、单次内存快照；继续舍弃提权/IO 监控/相似图/文件管理器 | 聚焦开发者空间与依赖诊断，保持跨平台零权限简洁优势 | 不覆盖非开发向个人文件管理 | 已确认（ADR 0007） |
| D19 | v0.2.0 命令布局 | 新增 7 个平级只读命令：`graph`、`memory`、`worktrees`、`artifacts`、`caches`、`disk`、`reclaim` | 与现有平级分析命令一致，便于 Agent 按需低流量调用 | 顶层命令增至 16 个 | 已确认（ADR 0007） |
| D20 | v0.2.0 JSON 版本策略 | 保持 `schemaVersion: 2`，新增命令使用独立 `kind`，坚持只读 + `suggestedCommand` | 零破坏兼容 `v0.1.x` 与 Atomium 集成 | 写操作延后独立规划 | 已确认（ADR 0007） |
| D21 | 跨平台单次内存快照 | macOS 用 `host_statistics64` + `sysctlbyname`，Linux 读 `/proc/meminfo`，Top 进程用只读 `ps` | 零外部依赖、单次调用无常驻开销、双平台可测试 | 暂不做持续采样曲线 | 已确认（ADR 0007） |
| D22 | v0.3.0 包写操作命令命名 | 分组子命令 `sweep-pkg ops <install\|upgrade\|uninstall\|autoremove>` | 避免 `sweep-pkg pkg` 叠词，清晰分隔只读与写操作边界，便于未来扩展写操作 | 比平级动词多输入 4 字符 | 已确认（ADR 0008） |
| D23 | 本地配置与自动审计快照路径 | 遵循 XDG：登记簿 `~/.config/sweep-pkg/registry.json`，审计快照 `~/.local/state/sweep-pkg/audit/`（环境变量可覆盖，保留 30 次） | 配置与运行状态分离，不污染 `$HOME`，测试 100% 隔离 | 文件位于两个标准目录 | 已确认（ADR 0008） |
| D24 | 写操作确认与安全闸门规则 | 非交互三道保险：默认 Dry-Run 并醒目提示需手动加 `--apply`；`blocked` 项必须显式 `--force` 放行 | 兼容 AI Agent 自动化不阻塞 stdin，同时防止误删 | 需手动附加 `--apply` 二次运行 | 已确认（ADR 0008） |
| D25 | 已登记环境/工作区融合边界 | 默认自动融入对应只读命令，提供 `--no-registry` 关闭；`--only-env-path` / `--current-env-only` 保持严格隔离；Core 层纯显式传参 | 登记一次全局可见，同时保持 Core 确定性与单测隔离 | 隔离测试需加开关或覆写环境变量 | 已确认（ADR 0008） |
| D26 | `manifest` 导出与复现策略 | 默认仅导出显式安装核心包与便携路径（`--include-all` 导全量）；`sync` 默认只补装缺失项并装最新兼容版（支持 `--upgrade-mismatch` / `--pin-versions`） | 清单精简可跨机移植，避免传递依赖冲突 | 默认不强锁每个小版本号 | 已确认（ADR 0008） |
