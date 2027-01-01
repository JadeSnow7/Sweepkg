# ADR 0019　清理可靠性 P1 扩展（局部清理、缓存覆盖、残留副本与恢复报告）

- 状态：已确认
- 日期：2026-12-15
- 相关：[ADR 0018](0018-cleanup-reliability-p0.md) · [2026-12-14 清理实测记录](../acceptance/2026-12-14-disk-cleanup.md) · [P1 功能规格](../spec/cleanup-reliability-p1.md)

## 背景

P0 解决了「高估可释放空间」与「误删验收材料、浏览器配置及运行中缓存」的底线问题。2026-12-14 的实测还暴露出 4 类直接影响清理收益与可操作性的缺口：

1. **只靠整树删除无法覆盖最大收益来源**：实测中保留工作树与验收材料、仅清内部构建产物和依赖释放了 1.51 GiB（Vela 753.02 MiB + Web Studio Lab 757.63 MiB），远高于移除 7 个已合并工作树的 210.70 MiB。当前 `reclaim` 为避免重复计数直接丢弃了工作树内部的构建产物候选。
2. **高频开发缓存漏扫且 `pnpm` 版本错配**：第一轮清理 2.88 GiB，但 `reclaim` 的安全项只减少 1.44 GiB，漏掉了 `~/.npm/_npx`（含在用与闲置混合子目录）、`~/.gradle/.tmp`（含诊断报告风险）、`node-gyp`、`electron`、`go-build`；`pnpm` 默认存储同时存在 `v10` 和 `v11`，但 `pnpm 11` 的 `store prune` 不会处理 `v10`。
3. **清理后可用性缺口未报告**：清理 Web Studio Lab 的 `node_modules` 后，子包留下 22 个失效符号链接，需要重新安装依赖才能构建。
4. **残留孤立工作树需人工逐文件比对**：Veriflow 3 份指向缺失 Git 管理目录的旧副本中，两份完全一致、一份存在差异，P0 仅标为 `caution`，仍需人工脚本校验 8,727 个文件。

## 决定

### D38　工作树局部清理采用嵌套互斥选项 `partialOptions`，严守顶层零重复计数

- **选了什么**：在 `ReclaimItem`（工作树条目）下新增可选字段 `partialOptions`，列出保留工作树和受保护材料时可单独清理的内部可重建产物（含对混合保护目录的安全同级子目录拆解）；顶层 `summary` 和 `spaceAccounting` 继续按整树统计、绝不重复相加，另提供 `partialSafeFootprintBytes` 汇总不可整树删除工作树的局部安全空间。
- **为什么**：既守住「顶层总量永不重复计数」和「工作树 `sizeBytes` 与 `worktrees` 命令口径一致」的不变量，又让用户和 Agent 直接拿到安全的局部清理方案与命令。
- **代价**：仅读取顶层 `items` 而不读取 `partialOptions` 的旧脚本无法看到局部清理项。

### D39　按子目录精细扫描 `npx` 与 `pnpm` 存储，并接入内容保护与进程检查

- **选了什么**：在 `CachesAnalyzer` 中新增动态子目录规则：`~/.npm/_npx` 按每个子目录独立做活跃进程检测，闲置项生成 `npm cache npx rm <key>`；`pnpm/store` 识别 `v*` 多版本目录并只读对照当前 `pnpm --version`，匹配当前主版本生成 `pnpm store prune`，其余旧版本单列为 `caution` 并说明命令不覆盖；`~/.gradle/.tmp` 经过 P0 的 `ContentProtectionScanner` 检查，命中报告/未知高价值文件时降级；同步补齐 `node-gyp`、`electron`、`go-build`（macOS 与 Linux 双平台）。
- **为什么**：实测证明 `_npx` 与 `pnpm/store` 不能一刀切按整个父目录给命令，否则要么误删在用工具，要么误以为已清理旧版本存储。
- **代价**：缓存条目数量会随本地 `_npx` 子目录与 `pnpm` 存储版本动态增加，但每条命令更准确且不产生误删。

### D40　在 `reclaim verify` 中增加清理后失效符号链接检测与项目恢复命令

- **选了什么**：在 `reclaim checkpoint` / `verify` 链路中新增可选 `--check-project <目录>`，未传时默认对被清理目标的所属项目根目录做只读失效链接排查，识别因本次清理而失效的符号链接（例如 `node_modules` 移除后工作区子包残留的失效链接），按锁文件或项目清单推断恢复命令（如 `pnpm install`、`npm ci`、`yarn install`、`cargo build`、`swift package resolve`），输出至 `reclaim_verification.affectedProjects`。
- **为什么**：清理完成后直接告诉用户和 Agent「哪些项目暂时不能直接构建、跑哪条命令能恢复」，形成完整的清理闭环。
- **代价**：`reclaim verify` 在清理目标减少时会多一次对所属项目目录的只读遍历（跳过 `.git` 与巨大的第三方依赖树内部冗余递归）。

### D41　对同源孤立工作树提供只读内容比对与重复副本标记

- **选了什么**：当 `WorktreeAnalyzer` 发现多条 `reg == nil`（Git 管理目录缺失）且指向同一原仓库路径或同项目前缀的残留工作树时，只读比对目录内容（排除根目录 `.git` 指针和 `.DS_Store`，按相对路径、类型、大小与 SHA-256 核对），在 `WorktreeRecord` 上输出 `duplicateAnalysis`（标明完全一致的基准副本、一致文件与链接数，或差异项数量）。安全级别保持 `caution`，不自动生成整树删除命令。
- **为什么**：将 12-14 实测中人工校验 8,727 个文件的步骤产品化，让用户和 Agent 立刻区分「无损重复副本」与「含独有改动的版本」。
- **代价**：仅在检测到 2 个及以上同源孤立工作树时触发内容比对，对正常注册工作树零开销。

## 边界

- P1 仍坚持纯只读分析、建议生成与复测验证，不引入自动删除。
- APFS 多快照组合专用大小的精确程序化估算仍保留在 P2。
