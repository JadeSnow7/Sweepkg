# 规格：清理可靠性 P1（局部清理、缓存扩展、残留副本与恢复报告）

- 状态：已实现并完成本机验收（依据 [ADR 0019](../decisions/0019-cleanup-reliability-p1.md)）
- 日期：2026-12-15
- 平台：`SweepPkgCore` 保持零外部依赖，兼容 macOS 与 Linux 双平台构建测试，保持 `schemaVersion: 2` 向下兼容。

## 一、工作树局部清理方案（Stage 1A）

### 1. 触发与互斥原则

- 在 `ReclaimAnalyzer` 中，不再直接丢弃落入工作树内部的 `ArtifactsAnalyzer` 候选：
  - 将落入工作树路径内的构建产物/依赖归属到最内层匹配的工作树条目，挂在 `ReclaimItem.partialOptions: [ReclaimPartialOption]?` 中（为空时 JSON 省略）。
  - **顶层去重不变量不变**：`ReclaimSummary.totalBytes`、`safeBytes`、`cautionBytes` 与 `spaceAccounting` 继续仅按顶层 `items` 计算，绝不把 `partialOptions` 重复加进整树统计。
  - 在 `ReclaimSummary` 中新增可选统计字段 `partialSafeCount: Int?` 和 `partialSafeBytes: Int64?`（仅统计**非 `safe`** 的工作树下 `safety == .safe` 的局部选项，提示「即使不删工作树，内部还有多少安全可重建空间」）。
  - 同时，被保护（`protected`）的工作树若包含安全局部清理选项，应能进入 `reclaim` 结果（标记为 `protected`、不给整树删除命令，但展示其 `partialOptions`！注意：`reclaim --only-safe` 时保持只展示顶层 `safe` 条目或保持原有语义不破坏既有测试）。

### 2. 混合保护构建目录的同级子目录拆解（解决 Vela `app/build` 场景）

- 当工作树内部匹配到一个构建产物目录（例如 `app/build`），但该目录因某个子目录含受保护内容（例如 `app/build/ios/SourcePackages` 内含嵌套 `.git` 仓库）而被 `ArtifactsAnalyzer` 判为 `protected` 时：
  - 在生成局部选项时，沿包含受保护内容的路径向下拆解（最多 2 层），将**不含任何受保护内容**且本身可安全重建的同级子目录作为 `ReclaimPartialOption` 列出，同时记录 `preservedPaths: [String]?` 明确标出原地保留的受保护路径（如 `app/build/ios/SourcePackages`）。
  - 含受保护内容或扫描不完整的子目录绝不出现在可删除局部选项中。

### 3. `ReclaimPartialOption` 结构（JSON v2 兼容新增）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `id` | `String` | 唯一标识（如 `partial_artifact:<path>`） |
| `title` | `String` | 展示名称（如 `Node dependencies · templates/standard-app`） |
| `category` | `DiskCategory` | 类别（如 `build_artifact`） |
| `safety` | `SafetyGrade` | `safe` 或 `caution`（受保护项不列为清理选项） |
| `sizeBytes` | `Int64` | 目录物理占用字节数 |
| `path` | `String` | 目录绝对路径 |
| `staleDays` | `Int?` | 闲置天数 |
| `reasons` | `[String]` | 判定依据 |
| `preservedPaths` | `[String]?` | 同目录树下需原地保留的受保护路径（若有） |
| `suggestedCommand` | `String?` | 仅 `safe` 时提供精确命令 |

---

## 二、残留/孤立工作树重复副本识别（Stage 1B）

- 适用对象：`WorktreeAnalyzer` 中 `reg == nil`（Git 管理目录缺失）且为可读目录的残留工作树记录。
- 分组方式：优先按 `repoPath`（由 `.git` 指针推断的原主仓库路径）分组；同一组内至少有 2 个残留目录时才触发只读比对。
- 比对规则（`OrphanWorktreeComparator`）：
  - 遍历每个目录，排除根目录的 `.git` 指针文件与任意层级的 `.DS_Store`（不跟随符号链接）。
  - 记录每个普通文件的相对路径、大小和 SHA-256 摘要，以及每个符号链接的相对路径和目标字符串。
  - 若任一目录扫描不完整（不可读或读取失败），标记 `isComplete: false`，绝不判定为完全一致副本。
  - 在完全一致的副本组内，按字典序取第一个作为基准，其余标为 `relation: "identical"`；有差异的条目与组内最近基准比较并报告 `differingEntryCount`（新增/缺失/内容不同条目数），标为 `relation: "divergent"`。
- 输出：在 `WorktreeRecord` 上新增可选字段 `duplicateAnalysis: WorktreeDuplicateAnalysis?`（含 `groupId`、`relation` (`canonical`/`identical`/`divergent`/`incomplete`)、`comparedWithPath`、`matchedFileCount`、`matchedSymlinkCount`、`differingEntryCount`、`isComplete`）。
- 安全边界：残留工作树仍保持 `caution`，不自动生成整树删除命令。

---

## 三、高频缓存扩展与包管理器版本识别（Stage 2）

### 1. 新增静态高频缓存规则（`CacheCatalog`）

| 名称 | 生态 | 类别 | macOS 路径 | Linux 路径 | 默认命令 |
| --- | --- | --- | --- | --- | --- |
| Node-gyp Cache | `node-gyp` | `package_cache` | `Library/Caches/node-gyp` | `.cache/node-gyp` | `rm -rf '<path>'` |
| Electron Cache | `electron` | `package_cache` | `Library/Caches/electron` | `.cache/electron` | `rm -rf '<path>'` |
| Go Build Cache | `go` | `package_cache` | `Library/Caches/go-build` | `.cache/go-build` | `go clean -cache` |
| Gradle Temp Files | `gradle` | `package_cache` | `.gradle/.tmp` | `.gradle/.tmp` | 经内容保护扫描安全时才给命令 |

- `.gradle/.tmp` 必须经过 `ContentProtectionScanner` 检查：若命中诊断报告、日志或其他受保护文件，安全级别降为 `caution`（或 `protected`）并省略 `suggestedCommand`；仅当确认为纯临时下载/残留文件且无进程占用时才为 `safe`。

### 2. `~/.npm/_npx` 逐子目录扫描与精准命令

- 在 `CachesAnalyzer` 中动态枚举 `~/.npm/_npx` 下的一级子目录（忽略非目录及符号链接，不跟随符号链接）：
  - 每个子目录 `<key>` 独立做占用统计与 `ProcessActivityChecker` 活跃进程检查。
  - 未被进程占用且测量完整时：标为 `safe`，生成精确命令 `npm cache npx rm '<key>'`（若 `<key>` 为标准哈希标识）。
  - 正在被进程占用、或无法验证进程、或扫描不完整时：降级为 `caution`，省略 `suggestedCommand`，并在 `reasons` 中写明占用进程。

### 3. `pnpm` 多版本存储识别

- 当 `~/Library/pnpm/store`（Linux: `~/.local/share/pnpm/store`）下存在 `v<数字>` 版本子目录（如 `v10`、`v11`）时：
  - 通过可注入的只读版本探测器查询当前 `pnpm --version`（如 `11.25.0` → 主版本 `v11`）。
  - 与当前 `pnpm` 主版本匹配的子目录（如 `v11`）：若无活跃进程占用且测量完整，标为 `safe`，命令为 `pnpm store prune`（或仅对该版本说明适用范围）。
  - 其他版本子目录（如 `v10`），或无法确认当前 `pnpm` 版本时：单独列出为 `caution`，省略 `pnpm store prune` 命令，并在 `reasons` 明确说明当前 `pnpm` 版本与存储版本不一致（如 `"Store version v10 does not match active pnpm v11; 'pnpm store prune' will not prune this directory"`）。
  - 若 `pnpm/store` 下没有 `v*` 子目录（传统平铺结构），回退沿用单条目规则，保持兼容。
- 统计去重：动态子条目继续参与全局 `FileIdentity` 硬链接去重，且 `DiskTreeAnalyzer` 也遵循新的安全分类。

---

## 四、清理后可用性与失效链接恢复报告（Stage 3）

### 1. 命令与采集范围

- `sweep-pkg reclaim checkpoint <file>` 新增可选参数 `--check-project <dir>`（可重复），记录清理前这些项目目录中**已存在的**失效符号链接（用于区分「原本就坏的链接」与「本次清理新造成的失效链接」）。
- 现场 `sweep-pkg reclaim verify <before.json>` 继承基线中的项目，可重复传入 `--check-project <dir>` 补充项目。两处都未指定时，从占用减少的 `node_modules`、`.build`、`target`、`build`、`dist`、`.next`、`.nuxt`、`.vite`、`.venv`、`venv`、`out`、`DerivedData` 向上查找项目清单，优先选工作区根目录。推断出的嵌套项目只检查最外层。
- 离线 `sweep-pkg reclaim verify <before.json> <after.json>` 仅比较两份记录，禁止传入 `--check-project` 和 `--wait`。两次采集应指定相同的项目。检查点未记录清单，离线报告的 `recoveryCommands` 留空。

### 2. 失效链接识别与恢复命令推断

- 扫描不沿目录符号链接递归，跳过 `.git`、`.build`、`target`、`.venv`、`venv` 和 `DerivedData`。每个 `node_modules` 只检查直接条目、`.bin/*` 与 `@scope/*`，不进入第三方包源码和 `.pnpm` 存储。仅将目标不存在的链接计为失效。
- 有项目基线时按链接路径与目标路径排除已有断链。无基线时只计指向占用减少目标或其内部的断链。
- 识别指向已清理目标路径（或清理后新变失效）的符号链接，生成 `AffectedProjectReport`：
  - `projectPath: String`
  - `brokenSymlinkCount: Int`（本次新出现的失效链接数，或清理后指向已删目标的链接数）
  - `sampleBrokenLinks: [BrokenSymlinkSample]`（最多 20 条，含 `linkPath`、`targetPath`）
  - `recoveryCommands: [String]`：根据项目根目录存在的锁文件/清单自动推断：
    - `pnpm-lock.yaml` → `pnpm install`
    - `package-lock.json` → `npm ci`（或无锁文件仅有 `package.json` → `npm install`）
    - `yarn.lock` → `yarn install`
    - `bun.lock` / `bun.lockb` → `bun install`
    - `Cargo.toml` → `cargo build`
    - `Package.swift` → `swift package resolve`
    - Python 依次采用首个匹配项。`uv.lock` → `uv sync`，`requirements.txt` → `python3 -m pip install -r requirements.txt`，仅有 `pyproject.toml` 时提示重新安装依赖
  - `reasons: [String]`
  - `isComplete: Bool`（项目扫描与对比是否完整）
- `affectedProjects` 仅列出有断链的项目和显式指定但扫描不完整的项目，空时省略。文本输出在 `Affected projects` 下展示样本与恢复建议。断链本身不改变 `integrity.passed`，扫描不完整会使 `--strict` 退出 1。

---

## 五、验收标准

1. **局部清理验收**：含受保护验收材料的 `protected` 工作树下存在 `node_modules`（带锁文件）或含嵌套 `.git` 的 `build/` 同级安全子目录时，`reclaim` 保持顶层零重复计数，并在 `partialOptions` 准确给出安全局部清理命令与 `preservedPaths`。
2. **残留副本验收**：3 份无 Git 管理目录的同源残留目录（2 份完全一致 + 1 份有差异）能准确标出 `canonical`、`identical`（含一致文件与链接数）和 `divergent`（含差异数），且全部保持 `caution` 无删除命令。
3. **缓存扩展验收**：模拟 `~/.npm/_npx`（1 个在用 + 1 个闲置）、`~/.gradle/.tmp`（含诊断报告 vs 纯临时文件）、`pnpm/store/{v10,v11}`（配合 `pnpm 11.x`）及 `node-gyp`/`electron`/`go-build` 均按规格分级并生成准确命令。
4. **恢复报告验收**：模拟清理 `node_modules` 后留下工作区子包失效符号链接，`reclaim verify` 准确报告失效链接数量、样本及 `pnpm install` 恢复命令。
5. **工程质量**：macOS 与 Linux 全量测试 `-warnings-as-errors`、Release 构建与 `Tests/Integration/smoke.sh` 全部通过。
