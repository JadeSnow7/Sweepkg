# SweepPkg 本机数据与行为对照

三栏工作区和独立 CLI 共用 Swift Core。直接打开应用会读取标准安装记录。磁盘和项目需要先选定目录。详细操作见[桌面指南](macos.md)，实测范围见[本机验收](../acceptance/live-data.md)。

## 行为契约

- 打开应用时优先读取本机标准安装目录内的 Homebrew 和 npm 包元数据。与 `sweep-pkg` 共用 Core，同一批安装记录生成列表、依赖、重复关系、星图、快照和统计。首次读取不递归测量安装目录，不启动包管理器，不读取登记簿，不访问网络。示例须主动载入，真实数据失败时保留失败原因。
- 开发目录由用户明确选择。磁盘分块按物理占用，风险由 Core 评估。列表和项目视图共享同一批资源。筛选、下钻和缩放不扩大扫描或计划范围。
- 文件占用、可回收估算、执行结果和卷可用量变化分别展示。默认本机模式只使用所选目录及所在卷的基础统计，跳过所有进程、系统快照及已删除打开文件的枚举。缺少证据时保留未知或排除原因。只有隔离示例可执行清理。另可主动选取两份记录做离线复测。
- 列表、依赖和星图共用安装实例 ID。重复关系不当作依赖，运行时关系指向环境。声明但未解析的依赖应可查，无法比较的快照不应显示成新增或删除。
- 只展示最近发起且仍有效的请求结果。取消保留原结果，晚到的旧请求无法覆盖新状态。断开某一来源将清掉该来源的结果。空集合、未选择、未测量、不可用、部分数据和实际 0 B 各有含义。
- 保留原 CLI 参数、v2 JSON 以及错误和退出码。新增的本地读取方式由调用者明确选择，所有 Agent 报告保留 `executionAllowed: false`。

## 在相同范围复现

在完整的本地重构工作树根目录下运行。以下示例只对包管理器的标准安装记录、工程自己的 `macOS` 目录及其卷计数做只读查询。命令会在终端输出本机路径与包名，分享时请先脱敏。

```sh
tool="$PWD/.build/release/sweep-pkg"
folder="$PWD/macOS"
"$tool" agent capabilities
open -n .build/apps/release/SweepPkg.app --args --folder "$folder"

"$tool" agent graph --local-metadata --no-size \
  --provider homebrew_formula --provider homebrew_cask --provider npm
"$tool" agent scan --root "$folder"
"$tool" agent disk --local-metadata --root "$folder" \
  --max-depth 5 --top-children 24 --min-percent 0.5
"$tool" agent estimate --local-metadata --path "$folder/Sources"
"$tool" agent plan --local-metadata --root "$folder" --volume "$folder" --goal-bytes 2000000
```

开发版保留 0.4.0 版本串。使用工作树内的二进制和 `agent capabilities` 探测，旧全局命令继续保持原样。上例假设本地已构建两个产品。尚未构建时见 [README](../../README.md)。

## 功能矩阵

| 目标 | CLI 入口 | 三栏工作区与边界 |
| --- | --- | --- |
| 选择数据 | `providers`、`list`、`search` | 概览列出读取状态和数量。默认读三种标准安装记录，可按来源开关，也可主动选择当前环境工具。`providers` 单独检查命令行工具是否可用，收据存在不保证工具可运行。来源不可用、失败、未选中、成功但为空分别处理 |
| 定位安装实例 | `list`、`search`、`deps` | 名称片段和完整名称匹配分别复用 `PackageNameFilter`、`PackageNameQuery`。可附加来源、环境、重复、未知大小、孤立与缺失依赖筛选。默认搜索还覆盖版本与环境 |
| 检查和排序 | `doctor`、`duplicates`、`size --sort own --top N`，另支持 `exclusive` 和 `closure` | 路径检查、重复依据和三种排序共用当前安装记录。测量需主动开启。先筛选再截取前 N 项，全局汇总不随筛选改变。未测量、测量失败、估算和实际 0 B 有不同含义 |
| 关系与变更影响 | `agent graph`、`graph`、`deps NAME` | 列表、依赖、星图和检查器共享实例 ID。可查看依赖闭包、未解析声明、直接和间接引用、重复与环境运行时。`deps NAME --local-metadata` 的 `removalPreview` 列出受影响的实例、运行时环境和同环境同名实例。展示不携带可执行步骤 |
| 软件包快照 | `snapshot save`、`snapshot diff`、`graph --diff`、`compare --role` | 设内存基线后重新读取，或显式选择两份软件包快照。按角色比较接受两至三份单 pip 环境快照。保存文件仍用 CLI。快照不触发路径复扫 |
| 开发空间 | `agent disk`、`disk`、`agent scan`、`project size` | 概览、磁盘分块、目录列表和项目分组共用资源 ID。按物理占用分块，文字与颜色表示风险，双击下钻，面包屑返回。支持分类、风险、估算与保护筛选。折叠的“其他”没有可操作路径 |
| 项目与磁盘依据 | `project size` 的 `projects`、`evidence` 和 `spaceAccounting`，`disk` 的 `byCategory` 和 `volumeDiagnostics` | 项目标记、生态、工作区、工作树和仓库来自此次目录读取。概览检查器可展开分类、共享分配和当时的卷读数。未对整个开发机做缓存、构建产物或工作树普查 |
| 联合估算与保护 | `agent estimate`、`reclaim estimate`、`agent plan`、`reclaim plan` | 以已观察的路径 ID 选取多个对象，联合去重。项目资源组可共享一个目录，操作覆盖整个对应目录。保护名单、近期保留天数和目标字节可配置。预览展示候选、排除原因、预计缺口与不确定性 |
| 复测 | `agent verify BEFORE AFTER`、双文件 `reclaim verify` | 显式选择两份检查点。分别展示文件变化、卷可用量变化、保护路径和分支校验、受影响项目与新增断链。预览与复测均无本机执行授权 |
| 刷新与取消 | 单次调用、`--strict`、中断退出码 130 | ⌘R 刷新当前范围。取消保留旧结果，后到的旧请求不能覆盖新结果。更换包来源保留目录观察，更换目录保留包观察。部分报告可查看缺口和原因 |

命令行专属范围包括命令补全、环境登记、任务与进程、远端及容器目标、全局工作树和缓存发现、项目环境诊断及命令解释、链接操作、包安装与变更、清单同步和审计。图形工作区展示所选目录下相应资源和已观察到的移除影响。它不后台运行这些命令，也不导入用户历史记录。当前范围未覆盖的能力应继续使用相应 CLI 并单独确认权限。

## 两端读取什么

| 范围 | 读取依据 | 不确定性 |
| --- | --- | --- |
| Homebrew Formula | `/opt/homebrew` 和 `/usr/local` 下的 `Cellar/<包名>/<版本>/INSTALL_RECEIPT.json`。保留直接声明的运行时依赖、版本和主动安装标志 | 只有同一环境中能唯一确认的版本才连边。收据不可读时保留能确认的安装信息，依赖标为缺失 |
| Homebrew Cask | 两个前缀下 `Caskroom/<名称>/<版本>` 的直接目录项 | 此来源不采集依赖声明。可选大小只统计已观察到的安装目录，不遍历外部应用程序目录 |
| 全局 npm | 两个前缀下 `lib/node_modules/<包名>/package.json`，支持 `@scope` 目录 | 不继续查找项目或嵌套依赖。在同一环境内，精确版本只连到唯一匹配项。`*` 或空版本要求仅匹配一个同名实例。其他范围表达式、缺失和歧义保留为未解析。未解析绝不等价于没有依赖 |
| 开发空间 | 选定 `~/workspace` 子目录，使用目录项、项目识别标记、文件分配和共享身份。项目识别按需读取有大小限制的 `package.json`、`Cargo.toml`、`pyproject.toml` 和 Git 关系元数据。分块图与项目分类采用各自的 Core 报告 | 同一路径可出现在多个资源组。遍历不跨到其他挂载卷。某一报告不完整不会抹掉其他可用报告 |
| 选中项与预览 | 对当前观测中的路径再次检查边界、链接和文件类型，按设备与文件身份联合计量。读取所在卷的基础统计 | 不请求全部进程列表、APFS 快照、VM 卷或已删除但仍打开的文件。占用、预计即时回收量和卷可用量变化应分别解释 |
| 本地离线比较 | 主动选择的 `~/workspace` 内不同的常规 JSON 文件。每份非空且不超过 16 MiB，不接受软链接和多重硬链接。另支持本窗口内存基线 | 不读取归档内路径指向的文件。环境缺失、记录不完整或依赖证据不足时保留不可比较状态，不能生成关系图的目标快照只比清单。离线比较不会授权执行 |

### 标准安装记录

- `LocalPackageInventory` 对每个来源的所有前缀共用 8,192 个目录项和 48 MiB 元数据的预算，每份记录不超过 2 MiB。目录超限时只额外探测一项以确认溢出，舍弃该目录的不完整清单，已消费的额度不再复用。跳过隐藏目录，拒绝重定向和非常规记录。读不到一个前缀时保留另一前缀的可用数据，区分目录不存在、读取失败、部分可读和成功但为空。
- `PackageGraphAnalyzer.observe` 创建 `PackageObservation`，内含原始记录、依赖、可选尺寸、关系报告和同一时点的快照。`PackageProjection` 提供各视图所需索引。运行时、重复和依赖分别表示环境服务关系、重复安装证据与包引用。星图的坐标、截取和相机只影响显示。
- 默认 GUI 对应 `agent graph --local-metadata --no-size`。普通 CLI 查询可用 `list`、`search`、`doctor`、`duplicates`、`deps`、`graph`、`size`，以及显式写文件的 `snapshot save` 配合 `--local-metadata`。Agent 图命令必须显式指定至少一个来源。普通查询省略来源时使用上述三种。`graph` 和 `duplicates` 默认会测量占用，使用 `--no-size` 才与桌面默认一致。`size` 总会测量。
- `--local-metadata` 与环境路径、仅当前环境、跨目标选项互斥。桌面选择“当前环境工具”并确认后，才通过原有适配器运行所选工具，相当于带 `--current-env-only --no-registry` 的相应读取。此模式取决于进程的环境，Finder 和终端的 PATH 可能不同。本轮真实验收仅用标准安装记录。
- `agent graph` 报告的 `coverage` 和 `gaps` 是自动化判断依据。普通本地查询中，`list` 和 `search` 保留逐来源状态，`deps`、`size`、`graph`、`duplicates` 和 `doctor` 通过 `warnings` 补充来源证据。读到空目录且开启测量时占用为 `0 B`。未测量、所有记录不可用或测量失败时 GUI 不把汇总字段中的零当成实测值。存在未知依赖时，闭包和独占数字仅覆盖可确认部分。
- 沿用 v0.4.0 普通命令的 `--strict` 判定。未找到来源可能仍返回 0。若要求明确区分不可用或部分结果，请读取报告并使用 [Agent 的退出码与诊断约定](../spec/agent-cli.md)。无需也不应为了消除缺口自动扩大权限。

### 开发目录与复测

- `--folder` 接受一个绝对路径。桌面拒绝工作区根目录、外部目录与符号链接。CLI 的 `--root` 和 `--path` 仍由调用者显式指定，桌面选择器的目录限制不会自动作用于 CLI。完整读取会遍历所选目录，分块的深度、子项数量和阈值只限制展示。请选择具体项目。
- 软件包与目录分别保留上一次观测。只有重新读取当前范围才会一起更新。切换来源、筛选、切换视图和图形选中不会改变根目录。点击“清理预览”使用整个所选目录、目标卷、保护路径、目标字节和近期保留天数。联合估算只使用勾选的实际路径。
- 刷新会移除消失或改变文件类型的待估算项。暂时不可见或类型变化的保护项仍阻止预览，须恢复原范围或由用户重新选择。不同项目间切换会清空旧选择。未查询活动的本机计划保留 `activity_not_queried`，相关对象因 `activity_unknown` 被排除。`executionAllowed` 始终为 `false`。
- 真实资源没有图形执行入口。双文件 `agent verify` 及桌面复测使用已有检查点。`reclaim checkpoint` 单独写入用户指定文件，单文件 `reclaim verify` 会重新访问此前记录的路径。`--volume-counters-only` 只收窄卷探测，不能阻止显式保护文件的哈希、Git 检查或项目恢复分析。不要把单文件复测当成离线读取。
- 安装记录与依赖差异沿用 `SnapshotDocument` 的 v2 结构。旧快照按名称保存依赖，无法无损表示多版本歧义时省略该列表。桌面依据 `PackageComparison` 对原始图差异复核证据，暂无法确认的变化单列，旧 `graph --diff` 原始输出保持兼容。`snapshot save` 独立写文件，窗口内存基线退出后消失。
