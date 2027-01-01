# Sweepkg 文档

当前公开源码仓库为 [JadeSnow7/Sweepkg](https://github.com/JadeSnow7/Sweepkg)。本公开版的源码许可见 [GPL-3.0-only](../LICENSE)，素材与第三方声明见 [NOTICE](../NOTICE)。v0.5.0 原版 Apache-2.0 附件的当前下载入口见[安装说明](../README.md#安装)。更早验收、决策和资产归档中的旧名称及历史仓库链接按原始证据保留。

Sweepkg 延续 [SwiftSweep](https://github.com/JadeSnow7/SwiftSweep) 的开发空间和软件包分析能力。`v0.5.0` 已于 2026-12-30 发布，统一架构中的独立 CLI 和 macOS 三栏只读工作区共用 Swift 核心，保留跨目标只读盘点和比较。M4 的 Atomium 实际任务验收仍延后。

## 先读哪几份

1. [roadmap.md](roadmap.md)：分几个阶段，现在做到哪一步，还有哪些事没定。
2. [architecture.md](architecture.md)：代码分成哪几个模块，从 SwiftSweep 搬了什么。
3. [spec/](spec/)：每个功能具体怎么表现。写代码前以这里为准。

## 文档清单

| 文档 | 用途 | 状态 |
| --- | --- | --- |
| [统一架构和迁移](unification/architecture.md) | Core、命令行、界面数据、发布兼容与回退方式 | 已发布（v0.5.0，2026-12-30） |
| [来源和复用清单](unification/assets.md) | 旧界面、图形、模型、许可证和发布基线 | 已核对 |
| [GUI 设计选择](unification/gui-review.md) | [三页原界面截图](unification/Sweepkg-GUI-review.pdf)和两种布局取舍 | 已确认 A |
| [macOS 三栏工作区](unification/macos.md) | 从示例开始，浏览分块图、星图与复测结果 | 已发布（v0.5.0，2026-12-30） |
| [桌面验收](acceptance/macos-workspace.md) | 窗口、交互、同一项目的 CLI 对照及平台边界 | 在 Mac 上验证 |
| [Agent 接口](spec/agent-cli.md) | [JSON Schema](spec/agent-v2.schema.json)、退出码和接入示例 | 已发布（v0.5.0，2026-12-30） |
| [统一验收记录](acceptance/unification.md) | 独立构建、旧版互读、合成测试、平台限制 | macOS 已验证，Linux 待验证 |
| [roadmap.md](roadmap.md) | M0–M4 与 v0.5.0 的目标、完成标准和已确认决定 | 已确认范围 |
| [architecture.md](architecture.md) | 现有模块、依赖规则与跨目标读取边界 | 含跨目标实现 |
| [面向 AI 的开发环境与系统资源管理](spec/agent-resource-management.md) · [持续实施手册](spec/agent-resource-delivery.md) | 项目诊断、资源归属、空间规划、任务记录、验收用例与 Persistent 模式启动指令 | W01–W11 本机通过，Linux 待实测。[逐项验收记录](acceptance/agent-resource-management.md) |
| [ADR 0009](decisions/0009-v040-read-only-targets.md) | v0.4.0 只读范围 | 范围已确认，顺序见 ADR 0017 |
| [ADR 0010](decisions/0010-v040-unified-json-v2.md) | 统一 JSON v2、目标快照类型与旧版兼容边界 | 已实现 |
| [ADR 0011](decisions/0011-v040-target-identity.md) | 临时查看、主动登记与跨次身份复核 | 已实现，仅 Docker 可登记 |
| [ADR 0012](decisions/0012-v040-target-read-access.md) | 复用已有 Docker、Lima 工具与同一目标读取边界 | 已实现，实机验收部分完成 |
| [ADR 0013](decisions/0013-existing-vms.md) | 后续优先接入已有虚拟机，暂不自建运行平台 | Lima 已接入，未实机验收 |
| [ADR 0014](decisions/0014-target-write-approval.md) | 未来跨目标写入的计划审批与执行前复核 | 已确认，待实现 |
| [ADR 0015](decisions/0015-image-analysis.md) | 镜像分析的三个阶段，从导入已有软件物料清单开始 | 已确认，待实现 |
| [ADR 0016](decisions/0016-expansion-criteria.md) | 首轮只读之后的扩大投入判断标准与真实任务对照口径 | 标准已确认，尚未试验 |
| [ADR 0017](decisions/0017-v040-before-m4.md) | 先实现 v0.4.0，M4 延后 | 已确认 |
| [ADR 0018](decisions/0018-cleanup-reliability-p0.md) | 清理保护、空间统计和只读复测的决策依据 | 已确认 |
| [清理可靠性 P0](spec/cleanup-reliability-p0.md) | 区分目录占用与卷可用空间，用 `reclaim checkpoint` 和 `verify` 核对保护文件与本地分支 | 待实机验收 |
| [ADR 0019](decisions/0019-cleanup-reliability-p1.md) | 局部清理、缓存版本、项目恢复和残留副本比对的决策依据 | 已确认 |
| [清理可靠性 P1](spec/cleanup-reliability-p1.md) | 保留工作树时的清理选项、缓存分级、残留副本比对和失效链接恢复报告 | 已实现并完成本机验收 |
| [共享空间 P2.0–P2.5](spec/cleanup-reliability-p2.md) | 硬链接与克隆去重、指定路径估算、基线与同卷实测对照、扫描性能 | 已实现并完成 macOS 隔离验收 |
| [完整设计评审归档](notes/2026-12-12-multi-environment-design.md) | 多环境统一管理调研、设计与已确认决定 | 设计评审归档，非实现记录 |
| [spec/cli.md](spec/cli.md) | 命令、参数、输出位置、退出码、着色与补全 | 已实现（含目标命令） |
| [spec/json-output.md](spec/json-output.md) | 所有 `--json` 输出和快照文件的结构（v2 + v1 兼容） | 含目标扩展 |
| [spec/snapshot-diff.md](spec/snapshot-diff.md) | 快照比较规则：多环境比较、依赖变化、v1 兼容 | 含目标隔离与角色对齐 |
| [spec/providers.md](spec/providers.md) | 扫描适配器协议、7 个适配器、多环境发现与工具查找规则 | 已实现（M1） |
| [spec/analysis.md](spec/analysis.md) | M2 分析规格：依赖图、重复安装、失效路径、磁盘占用 | 已实现（M2） |
| [spec/v0.2.0.md](spec/v0.2.0.md) | v0.2.0 规格：星图、内存快照、Worktree、编译产物、缓存、语义磁盘树、可回收体检 | 已实现（v0.2.0） |
| [spec/v0.3.0.md](spec/v0.3.0.md) | v0.3.0 规格：环境登记簿、链接诊断与重链接、重复包治理、`ops` 受控写操作、跨生态清单复现 | 已实现（v0.3.0） |
| [spec/v0.4.0.md](spec/v0.4.0.md) | 本机兼容、Docker 与 Lima 只读扫描、本地镜像身份和跨环境比较 | 已实现，实机验收部分完成 |
| [acceptance/m0.md](acceptance/m0.md) | M0 真机验收记录 | 已完成 |
| [acceptance/m1.md](acceptance/m1.md) | M1 真机与双平台 CI 验收记录 | 已完成 |
| [acceptance/m2.md](acceptance/m2.md) | M2 真机与双平台 CI 验收记录 | 已完成 |
| [acceptance/m3.md](acceptance/m3.md) | M3 体验打磨与 `v0.1.0` 发布验收记录 | 已完成 |
| [acceptance/v0.2.0.md](acceptance/v0.2.0.md) | v0.2.0 真机与双平台 CI 验收记录 | 已完成 |
| [acceptance/v0.3.0.md](acceptance/v0.3.0.md) | v0.3.0 真机与双平台验收记录 | 已完成 |
| [acceptance/v0.4.0.md](acceptance/v0.4.0.md) | v0.4.0 本机、模拟运行时和 OrbStack 核对记录 | 部分实机验收 |
| [acceptance/agent-eval.md](acceptance/agent-eval.md) | 多 Agent（Antigravity / Codex / Claude）零提示盲测报告 | 已完成 |
| [decisions/](decisions/) | ADR（Architecture Decision Record，架构决策记录），每个重大决定一份 | — |
| [notes/](notes/) | 讨论纪要存档 | — |

## 文档约定

- **状态标记**：`草案`（还在讨论）→ `已确认`（用户确认过）→ `已实现`（代码已按此实现并通过测试）。状态写在每份文档开头。
- **规格先于代码**：要改变程序行为时，先改 `spec/`，再改代码。代码和规格不一致时，视为缺陷，二选一修正。
- **ADR**：编号从 `0001` 递增，文件名 `编号-简短英文名.md`。旧 ADR 不删除；被新决定取代时，在旧文件开头标"已被 00xx 取代"。
- **纪要**：放在 `notes/`，文件名以日期开头。存档后不再修改，新的结论写进路标图、规格或 ADR。
- **图**：一律用 mermaid。
- **术语**：专业词第一次出现时在括号里加简短解释。
