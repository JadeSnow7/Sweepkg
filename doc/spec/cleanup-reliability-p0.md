# 规格：清理可靠性 P0（防误删护栏、空间口径与只读复测）

- 状态：已实现并完成本机验收（依据 [ADR 0018](../decisions/0018-cleanup-reliability-p0.md)）
- 日期：2026-12-15
- 平台：`SweepPkgCore` 保持零外部依赖，支持 macOS 与 Linux 双平台构建测试；APFS 本地快照诊断在 macOS 上只读生效，在 Linux 上明确标记为不支持。

## 一、统一内容保护护栏（Worktree + Artifacts + Disk + Caches）

### 1. 共享内容保护扫描（`ContentProtectionScanner`）

用于扫描候选目录内部（含 Git 忽略文件）是否存在不可重建的高价值材料，输出分类命中摘要与扫描完整性标志。

| 分类（`ProtectedContentKind`） | 典型匹配规则 | 处理策略 |
| --- | --- | --- |
| `acceptanceEvidence` | 文件名含 `evidence`、`summary.json`、`acceptance`、`validation`、`report`、`handoff`、`benchmark`（常见 `.json`/`.md`/`.txt`/`.log`/`.html`/`.csv`），或位于 `out/`、`.local/` 中的验收输出与日志 | 保护（禁止 `safe`、不生成删除命令） |
| `mediaArtifact` | `.png`、`.jpg`、`.jpeg`、`.webp`、`.gif`、`.mov`、`.mp4`、`.mkv` 等截图与录屏 | 保护（构建产物与忽略目录内命中时降级） |
| `diskImage` | `.img`、`.qcow2`、`.raw`、`.dmg`、`.iso`、`.vmdk`、`.sparseimage`、`.sparsebundle` 等镜像文件 | 保护 |
| `localHandoff` | `.local/` 目录下的非空文件 | 保护 |
| `nestedGitRepo` | 子目录中存在 `.git`（目录或工作树指针文件） | 保护 |
| `unclassifiedIgnored` | 工作树中被 `.gitignore` 忽略、且无法确认为常见可重建构建/缓存产物的文件或目录 | 人工复核（`caution`，不生成整树删除命令） |
| `incompleteScan` | 目录不可读、`lstat` 失败、或 `git status --ignored` 执行失败/输出截断 | 人工复核（`caution`，不生成删除命令） |

注意：常见标准依赖/构建产物路径（例如 `node_modules`、`target/debug`、`target/release`、`.build`、`.next`、`.nuxt`、`.vite`、`__pycache__`、`.pytest_cache`）本身仍需检查内部是否混入上述受保护文件（如 2.40 GiB Rust `target/` 中混入的验收证据或镜像文件，以及 Vela `build/ios/SourcePackages` 中的嵌套 `.git` 仓库）。只要命中受保护文件或扫描不完整，整个候选目录不得判为 `safe`。

### 2. `worktrees` 判定重排

1. **检查顺序**：
   - 先检查是否为主工作树、已锁定、有效符号链接目标、或包含受保护内容（命中即 `protected` 或 `caution`，不生成整树删除命令）。
   - 检查是否存在未完成的 Git 操作（`MERGE_HEAD`、`REBASE_HEAD`、`CHERRY_PICK_HEAD`、`REVERT_HEAD`、`BISECT_LOG`、`rebase-merge`、`rebase-apply`）、活跃进程工作目录/打开文件占用、或 `git status` 可见未提交改动。
   - 检查分支合并状态（相对默认分支）与上游未推送提交；任一检查失败或结果未知时均归为 `caution`，不生成删除命令。
   - 同步扫描被 `.gitignore` 忽略的内容（`git status --porcelain=v1 --untracked-files=all --ignored=matching --ignore-submodules=none` 并结合共享内容保护扫描）。
   - 修复最后活跃时间计算：递归检查工作树文件修改时间（排除 `.git` 自身），不再只检查顶层目录项。
2. **闲置天数定位**：
   - `staleDays` 保留为输出字段并用于同类条目排序和提示原因，**不再**把闲置满阈值当作忽略内容风险的放行依据。
   - 保留现有 `staleDaysThreshold` 参数语义（未满阈值时提示近期活跃并归为 `caution`），但满阈值仅在前述所有内容、Git 状态与进程检查全部确认安全后才允许判为 `safe`。
3. **新增只读字段（均向后兼容）**：
   - `WorktreeRecord` 可选新增 `ignoredEntryCount: Int?`、`protectedFindings: [ProtectedContentFinding]?`、`activeGitOperation: String?`、`activeProcessCount: Int?`。

### 3. `artifacts` 与 `disk` 接入保护检查

- `ArtifactsAnalyzer` 在匹配到 `out`、`target`、`build`、`dist` 等构建目录后，必须执行共享内容保护检查：
  - 若命中受保护内容（如 `out/` 含验收证据、`target/` 含镜像或验收证据、`build/` 含嵌套 Git 仓库），降级为 `protected`（若为 `onlyReclaimable: true` 时仍可按规则过滤，或在 `artifacts` 中标明 `protected` 并清空删除命令；`suggestedCommand` 改为可选 `String?`，受保护或不可可靠清理时不生成删除命令）。
  - 注意：`ArtifactRecord.suggestedCommand` 若保持兼容，只在非受保护且安全/明确可清理时提供，受保护条目省略。
- `DiskTreeAnalyzer` 对匹配的构建目录与缓存目录复用同样的安全降级结论，避免 `disk` 将含验收材料的 `out/`、`target/` 计入安全可回收字节数。

### 4. `caches` 安全修复

- [CacheCatalog.swift](../../Sources/SweepPkgCore/Analysis/CacheCatalog.swift)：将 `Antigravity Browser Profile`（`.gemini/antigravity-browser-profile`）从 `.aiCache` 改为 `.aiData`，默认 `caution`，不给自动删除建议。
- `CachesAnalyzer`：增加只读进程/打开文件检测（可注入测试替身，macOS 默认结合只读 `lsof` / `ps` 检查目录路径是否正被运行中进程引用）。命中活跃进程占用时：
  - 安全级别降级为 `caution`（不得为 `safe`）；
  - `reasons` 追加明确说明（如 `"In use by active process (...)"`）；
  - 省略 `suggestedCommand`（改为 `String?`），防止 Agent 删除正在运行的环境（如 `.cache/codex-runtimes`）。

---

## 二、空间统计口径重构与 APFS 空间诊断

### 1. 磁盘卷与 APFS 诊断（`VolumeDiagnostics`）

按扫描涉及的目标路径所在挂载卷分组（自动识别内置盘、外置盘以及指向另一磁盘卷的符号链接）：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `mountPoint` | `String` | 挂载点路径（如 `/System/Volumes/Data` 或 `/Volumes/...`） |
| `fileSystemType` | `String?` | 文件系统类型（如 `apfs`、`ext4`） |
| `isExternal` | `Bool?` | 是否外置卷 |
| `totalBytes` | `Int64?` | 卷总容量（来自 `statvfs`） |
| `availableBytes` | `Int64?` | 卷当前可用空间（来自 `statvfs`） |
| `usedBytes` | `Int64?` | 卷当前已用空间 |
| `vmVolumeUsedBytes` | `Int64?` | macOS 同容器虚拟内存卷（`/System/Volumes/VM`）已用量（若存在） |
| `localSnapshotStatus` | `String` | `supported` / `unsupported` / `failed` |
| `localSnapshotCount` | `Int?` | APFS 本地快照数量（只读调用 `diskutil apfs listSnapshots` 或 `tmutil listlocalsnapshots`） |
| `oldestSnapshotAt` / `newestSnapshotAt` | `String?` | 最早 / 最新本地快照时间 |
| `deletedOpenFileCount` | `Int?` | 同卷已删除但仍被进程打开的文件数（只读 `lsof +L1`） |
| `warnings` | `[String]` | 诊断限制或空间延迟释放风险说明 |

### 2. `reclaim` 与 `disk` 的空间口径（遵循 ADR 0018 D36）

- 保留原有 `sizeBytes`、`safeBytes`、`reclaimableBytes` 字段以保证 v2 向后兼容。
- 新增清晰的空间估算块 `spaceAccounting`（在 `ReclaimDocument` 与 `DiskTreeDocument` 中提供）：
  - `footprintBytes: Int64`：候选目录/目标目录的物理占用字节数（去重后）。
  - `safeFootprintBytes: Int64`：`safe` 项的目录物理占用字节数。
  - `estimatedImmediateReclaimBytes: Int64?`：预计删除后可立即增加的卷可用空间。**当所在卷存在 APFS 本地快照、检测到共享块/克隆风险、快照状态检查失败、或存在未知卷归属时，必须为 `nil`（JSON 省略该字段）**，绝不用目录大小代替，也不填 `0`。
  - `mayBeDelayedBySnapshots: Bool`：是否检测到本地快照可能导致延迟释放。
  - `reclaimConfidence: ReclaimConfidence`：`high` / `medium` / `low` / `unknown`（必填）。
  - `confidenceReasons: [String]`：可信度判定依据（如 `"3 APFS local snapshots detected on /System/Volumes/Data"`）。
- 同时在文档顶层新增 `volumeDiagnostics: [VolumeDiagnostic]?`（按涉及卷去重排序）。
- 终端文本输出同步改写：明确展示「Directory footprint（目录占用）」「Estimated immediate reclaim（预计立即释放：unknown 时直接写 unknown）」「Reclaim confidence（可信度）」以及 APFS 本地快照提示。

---

## 三、只读清理前后复测（`reclaim checkpoint` / `reclaim verify`）

### 1. 命令接口

```mermaid
flowchart LR
  A["清理前：sweep-pkg reclaim checkpoint before.json<br/>--path <目标> --protect <保留路径> --repo <仓库>"] --> B["外部或人工执行清理"]
  B --> C["清理后：sweep-pkg reclaim verify before.json<br/>[--after after.json] [--wait 30] [--json]"]
```

- **保留默认用法**：`sweep-pkg reclaim [--root ...] [--only-safe] [--json]` 行为与退出码保持完全兼容。
- **`sweep-pkg reclaim checkpoint <output-file>`**：
  - `--path <path>`（可重复）：要追踪占用变化的清理目标路径。
  - `--protect <path>`（可重复）：清理前后必须保持完好的受保护目录或文件（记录每个普通文件的相对路径、权限模式、字节数、SHA-256 摘要，以及符号链接目标）。
  - `--repo <path>`（可重复）：记录清理前本地分支名与对应提交哈希（`git for-each-ref refs/heads`）。
  - `--json`：输出保存摘要（`kind: "reclaim_checkpoint_saved"`）。
  - 写入的基线文件使用 `schemaVersion: 2`、`kind: "reclaim_checkpoint"`，同时记录各目标所在卷的 `volumeDiagnostics`（`availableBytes`、`usedBytes`、`vmVolumeUsedBytes`、APFS 本地快照列表与时间、`lsof +L1` 数量）。
- **`sweep-pkg reclaim verify <before-file> [after-file]`**：
  - 若提供 `after-file`，完全离线读取两份 `reclaim_checkpoint` 对比。
  - 若省略 `after-file`，按 `before-file` 记录的相同 `--path` / `--protect` / `--repo` 范围现场只读采集当前状态并对比。
  - 可选 `--wait <seconds>`（默认 0，可重复或单值，例如 `--wait 30`）：现场复测时额外等待指定秒数后再采样一次卷可用空间与快照状态，形成时间序列采样点。
  - 输出文档 `kind: "reclaim_verification"`，包含：
    - `footprintDeltaBytes`（目录占用变化，减少为负值）和 `footprintReducedBytes`（目录占用减少量）
    - 各卷实测变化：`availableDeltaBytes`、`usedDeltaBytes`、`vmUsedDeltaBytes`、`snapshotsBefore` / `snapshotsAfter`、`samplingPoints`
    - `reclaimConfidence` 与建议文案（例如当目录减少明显但卷可用空间未净增且存在本地快照时，明确提示检查本地快照、暂缓扩大清理范围）
    - `integrity`：受保护文件对比（`checkedFileCount`、`missingPaths`、`modifiedPaths`、`addedPaths`、`passed: Bool`）与 Git 分支对比（`checkedBranchCount`、`missingBranches`、`changedBranches`、`passed: Bool`）
  - 当完整性校验失败（受保护文件缺失/被修改，或保留分支丢失/提交变更）且传入 `--strict` 时，返回退出码 `1`。

---

## 四、验收标准

1. **防误删验收**：构造或实测包含被 `.gitignore` 忽略的 `out/p1-1b-doctor/evidence.json` 与 `out/p1-1b-validation/summary.json` 的已合并 15 天闲置工作树，必须被拦截（非 `safe`、无删除命令）；含镜像或验收证据的 `target/`、`out/` 构建目录必须被拦截；`Antigravity Browser Profile` 与运行中的缓存目录不得判为 `safe`。
2. **空间口径验收**：当模拟或真实 macOS 存在 APFS 本地快照时，`reclaim` 与 `disk` 的 `estimatedImmediateReclaimBytes` 必须省略、`reclaimConfidence` 为 `low`、`mayBeDelayedBySnapshots` 为 `true`，且终端输出明确区分目录占用与立即释放空间。
3. **复测与完整性验收**：`reclaim checkpoint` + 删除目标文件 + `reclaim verify` 能准确报告目录减少字节数、卷空间净变化、快照数量，并在受保护文件或分支被改动时准确报出差异。
4. **工程质量**：`swift test -Xswiftc -warnings-as-errors`、`swift build -c release --product sweep-pkg -Xswiftc -warnings-as-errors` 与 `Tests/Integration/smoke.sh` 全部通过；Linux 路径条件编译无警告、不依赖苹果专有框架。
