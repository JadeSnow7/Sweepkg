# 更新日志

## 未发布

- 公开版项目自有源码采用 `GPL-3.0-only`。旧 Apache-2.0 全文、第三方许可和素材权利声明分别保存在 `LICENSES/` 与 `NOTICE`，旧版授权保持不变。

- 品牌名称统一为 Sweepkg，公开源码仓库为 `JadeSnow7/Sweepkg`。保留 `sweep-pkg` 命令、Swift 模块、应用标识和 `SweepPkg.app` 文件名。
- 后续发布标题使用 Sweepkg。v0.5.0 原版附件原样迁移至当前仓库同版本 Release，继续采用 Apache-2.0，下载摘要不变。更早版本的历史发布和验收记录保留原出处。

## [0.5.0] - 2026-12-30

- 统一架构，采用 `SweepPkgCore`、无界面展示层 `SweepPkgPresentation` 和独立 `sweep-pkg` CLI，CLI 无 GUI 依赖。
- 新增 `agent` 只读命令组（`capabilities`、`scan`、`disk`、`graph`、`estimate`、`plan`、`verify`）与 JSON v2 Schema 契约（`agent-v2.schema.json`），支持标准错误结构化诊断和可取消只读探针，SIGINT 退出码为 130。
- 新增本机只读元数据读取模式（`--local-metadata` / `LocalPackageInventory`），直接读取标准目录的 Homebrew 和全局 npm 记录，无需启动包管理器。
- 新增原生 macOS 三栏 SwiftUI 只读工作区（`macOS/`，macOS 14+），包含概览、开发空间分块图、软件包星图、依赖闭包、内存基线比较与只读回收预览、示例复测。
- 区分扫描覆盖率与目录元数据块未决占用，修复 Linux 下 `agent scan --strict` 误报 `partial` 和大样本任务测试超时问题。

## [0.4.0] - 2026-12-29

### 跨目标只读盘点与比较
- 新增 `targets` 命令，查看本机、本地 Docker 容器和镜像、已有 Lima 虚拟机的身份和读取限制。显式登记容器后可核对后续快照的实例身份。
- `list` 和 `snapshot save` 可显式选择可信 Python 虚拟环境。沿用 JSON v2，通过 `target_snapshot` 区分目标快照，保留原本机用法和旧快照读取。
- `compare --role` 离线比较两到三份同用途清单。`snapshot diff` 遇到身份或覆盖范围不足时标明不可比。详见[验收范围](doc/acceptance/v0.4.0.md)。

### 清理可靠性与空间估算（P0–P2）
- 新增共享内容保护护栏（`ContentProtectionScanner`）与活跃进程检测（`ProcessActivityChecker`），防止误删含验收证据、镜像、嵌套 Git 仓库或正被进程使用的目录。
- 新增 APFS 本地快照与卷诊断（`VolumeDiagnostics`）、硬链接去重与共享/克隆空间估算（`SharedSpaceIndex` / `FileAllocationProbe`），明确区分目录物理占用、独占字节、保留共享与未决占用。
- 新增 `reclaim estimate --path` 联合估算指定路径共同移除的收益，以及 `reclaim checkpoint` / `reclaim verify` 只读基线存档、延迟复测与断链恢复报告。
- 支持工作树内部安全局部清理（`partialOptions`）、孤立工作树重复副本比对，以及 `node-gyp`、`electron`、`go-build`、`.gradle/.tmp`、`~/.npm/_npx` 逐项与 `pnpm` 多版本存储识别。

### 面向 AI 的本机项目、系统资源与任务诊断（W01–W11）
- 新增 `project` 命令组（`inspect`、`list`、`why`、`doctor`、`impact`、`size`），支持显式目录边界内的项目识别、命令解析解释、安装实例影响分析、项目级去重空间统计，以及 `project inspect --include` 按需总览。
- 新增 `system port` 与 `system activity`（支持 `--samples` / `--interval-ms` 多次采样），只读观测端口绑定、进程归属与资源变化。
- 新增 `reclaim plan`，在显式扫描范围与保护路径约束下按目标卷和期望释放量预览组合清理方案。
- 新增 `task begin` / `inspect` / `finish`，用独立记录文件对比任务前后的文件、进程与环境变化。

## [0.2.0] - 2026-12-11

面向 AI 时代开发者的深度空间诊断、单次内存快照与未来 UI（依赖星图 / 语义分块磁盘图）数据底座升级（保持 JSON `schemaVersion: 2` 向后兼容）：

- 新增 `sweep-pkg graph`：导出完整依赖星图数据结构（节点、依赖/重复边、环境星团、凭真实路径验证的跨生态运行时供养关联 `clusterLinks`），并支持 `--diff <before> <after>` 离线标注快照变更态。
- 新增 `sweep-pkg memory`：跨平台单次内存状况快照（macOS `host_statistics64` + `sysctlbyname`，Linux `/proc/meminfo`，通用 `ps` Top N 进程排行）。
- 新增 `sweep-pkg worktrees`：纯只读（`GIT_OPTIONAL_LOCKS=0`）审计 Git 仓库与工作树，自动覆盖 T3 Code / Codex / Cursor 工作树目录，检查未追踪文件、未合并、未推送、`prunable` 失效记录、外接卷符号链接与 `.git` 体积。
- 新增 `sweep-pkg artifacts`：按项目特征文件识别 14 类编译产物与本地依赖，结合锁文件与闲置天数给出 `safe` / `caution` 白盒评级。
- 新增 `sweep-pkg caches`：声明式跨平台缓存注册表，覆盖包管理器缓存（Brew/npm/pnpm/Yarn/pip/uv/Cargo/SwiftPM/Xcode/Gradle/CocoaPods）与 AI Agent 缓存/历史数据/本地模型。
- 新增 `sweep-pkg disk [路径]`：基于显式栈 + POSIX `lstat` + inode 去重的语义磁盘分类树（8 大语义分类 + 小项折叠面积守恒），直接为未来 Treemap / Sunburst 图形界面供数。
- 新增 `sweep-pkg reclaim`：一站式聚合孤儿包、废弃工作树、编译产物与包/AI 缓存，自动排除嵌套重叠路径防止重复计数。
- 修复 `GemProvider` 对 Ruby 内置 `default:` 标准库路径的解析，消除 `doctor` 误报。
- 更新官方 Agent Skill [skills/sweep-pkg/SKILL.md](skills/sweep-pkg/SKILL.md) 覆盖全部 v0.2.0 能力。

## [0.1.1] - 2026-12-11

面向 AI Agent 调用效率与上下文控制的专项打磨（基于 Antigravity / Codex / Claude 三方盲测反馈，保持 JSON `schemaVersion: 2` 向后兼容）：

- 新增 `--only-env-path`：与 `--env-path` 联用时仅扫描显式指定的 Python / Node 环境，跳过宿主机其他环境自动发现，大幅缩减快照体积与耗时。
- 新增 `list --summary`：输出按适配器与环境汇总的包数量（`kind: "list_summary"`），查数量无需倒出全量包列表。
- 增强 `size [<包名>] --sort own|exclusive|closure`：支持按包名精准查询单包磁盘归因，并在 JSON 中补充 `query` 与 `sortBy` 字段。
- 新增 `snapshot save --json`：写完快照文件后向标准输出打印结构化保存摘要（`kind: "snapshot_saved"`）。
- `deps` JSON 新增 `directDependentCount` 与 `transitiveDependentCount`；`v1 vs v2` 比较产生的 `not_in_scope` 补充解释性 `detail`；在 `doctor` 与 `snapshot diff` 的 `--help` 中明确退出码语义。
- 新增官方 Agent Skill：[skills/sweep-pkg/SKILL.md](skills/sweep-pkg/SKILL.md)。

## [0.1.0] - 2026-12-11

- 只读扫描 7 个来源，覆盖 Homebrew Formula、Homebrew Cask、npm、pip、RubyGems、Cargo 和 uv Tools。
- 自动发现多个 Python 和 Node.js 环境，为每个安装实例提供稳定的 `instanceId`。
- 输出 v2 JSON，支持保存和比较快照，并兼容 v1 快照对比。
- 查看依赖图和移除影响，查找重复安装，检查失效路径并分析磁盘占用。
- 交互式终端自动着色，支持 `--no-color` 禁用着色，以及 `--strict` 用退出码报告失败或不完整的扫描。
- 提供 zsh、bash、fish 补全，支持通过 Homebrew Tap 分发 macOS arm64 和 Linux x86_64 预编译包。
