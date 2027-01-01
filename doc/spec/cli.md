# 规格：命令行接口

- 状态：已实现
- 适用范围　本机命令、v0.4.0 的只读目标扩展和[项目与资源管理](agent-resource-management.md)
- 相关：[json-output.md](json-output.md)、[snapshot-diff.md](snapshot-diff.md)、[providers.md](providers.md)、[analysis.md](analysis.md)、[../decisions/0006-m3-release-and-ux.md](../decisions/0006-m3-release-and-ux.md)

## 开发分支的只读 Agent 命令

用 `sweep-pkg agent capabilities` 探测能力。`scan`、`disk`、`graph`、`estimate`、`plan` 和 `verify` 共享 v2 报告和独立诊断约定。详见 [Agent 接口、范围和退出码](agent-cli.md)。以下旧命令仍使用各自的文本与 JSON 约定。

## 命令一览

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg project inspect <目录> [--root <边界>] [--include <分项>] [--pid <进程号>]` | 识别最近的项目，按需合并环境、活动和空间检查 |
| `sweep-pkg project list --root <目录>` | 列出范围内的项目及工作树，保留部分结果与缺口 |
| `sweep-pkg project doctor <目录> [--root <边界>]` | 核对声明与本次调用能找到的工具，给出阻塞项或尚缺的证据 |
| `sweep-pkg project why <目录> --tool <命令名> [--root <边界>]` | 按当前调用目录和 `PATH` 解释指定命令的候选、链接和遮蔽关系 |
| `sweep-pkg system port <端口> [--protocol tcp\|udp] [--root <目录>] [--pid <进程号>]` | 查询 TCP 监听或 UDP 绑定，保留可见的全部占用者和进程身份 |
| `sweep-pkg system activity --root <目录> [--pid <进程号>] [--samples <次数> --interval-ms <毫秒>]` | 只读检查进程的项目归属、资源指标和停止风险 |
| `sweep-pkg project impact <目录> --instance <实例标识> [--root <边界>] [--snapshot <文件>] [--manifest <文件>] [--pid <进程号>]` | 核对一个安装实例的依赖方、项目与进程，预览项目环境修复 |
| `sweep-pkg project size <目录> [--root <边界>]` | 按项目、工作树与资源类别检查占用，保留共享文件和未决字节 |
| `sweep-pkg task begin --project <目录> --id <任务标识> --out <新文件> [--root <边界>] [--pid <进程号>] [--budget-bytes <字节数>]` | 在工作树外保存只属于本次任务的基线 |
| `sweep-pkg task inspect <基线文件>` | 在基线范围内重新检查，保留原始记录 |
| `sweep-pkg task finish <基线文件> --out <新文件>` | 比较环境、空间和活动变化，按证据强度说明归属 |
| `sweep-pkg providers` | 列出支持的包管理器，以及本机是否找得到对应工具 |
| `sweep-pkg targets list [--kind host\|docker\|vm\|image]` | 默认只列本机，显式选择其他类型才调用相应工具 |
| `sweep-pkg targets inspect <目标>` | 只查看元数据和访问限制 |
| `sweep-pkg targets register docker:<实例> [--apply]` | 预览登记，提供 `--apply` 后写入本机身份记录 |
| `sweep-pkg compare <文件> <文件> [第三份文件] --role <用途>` | 离线比较同一用途的两到三份 Python 虚拟环境清单 |
| `sweep-pkg list` | 列出已安装的包（默认含多环境发现） |
| `sweep-pkg search <关键词>` | 按包名查找 |
| `sweep-pkg snapshot save <文件>` | 扫描并把结果保存为快照文件（v2 JSON，默认采集轻量依赖元数据） |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 比较两份快照（含版本与依赖变化，支持 v1 向后兼容） |
| `sweep-pkg deps [<包名>]` | 查看包的直接/传递依赖与删除影响，或列出顶层包摘要 |
| `sweep-pkg duplicates` | 查找跨环境或跨包管理器重复安装的包 |
| `sweep-pkg doctor` | 检查失效安装路径、悬空符号链接与缺失工具路径（支持 `--snapshot` 离线检查） |
| `sweep-pkg size` | 统计磁盘占用，区分自身、独占与共享依赖空间，全局不重复计数 |
| `sweep-pkg reclaim [原扫描参数]` | 只读扫描清理候选，与 `reclaim scan` 等价 |
| `sweep-pkg reclaim plan --root <目录> --volume <现有路径> --goal-bytes <字节数> [--pid <进程号>]` | 只读比较指定卷的回收方案，列出保护和排除依据、估算与缺口 |
| `sweep-pkg reclaim estimate --path <路径> [--path <路径> ...]` | 只读估算指定路径共同移除时的空间变化，不判断能否安全删除 |
| `sweep-pkg reclaim checkpoint <文件>` | 记录清理前或清理后的占用、保护路径、Git 本地分支和项目失效链接 |
| `sweep-pkg reclaim verify <基线文件> [复测文件]` | 现场复测，或离线对比两份记录 |
| `sweep-pkg completion <zsh\|bash\|fish>` | 生成对应 Shell 的自动补全脚本 |
| `sweep-pkg --version` | 显示版本号 |
| `sweep-pkg --help`、`sweep-pkg <命令> --help` | 显示帮助 |

## 显式选择目标

`list` 和 `snapshot save` 使用 `--target host`、`--target docker:<实例>` 或 `--target vm:<实例>`，同时提供 `--venv <目标内绝对路径>` 和 `--allow-exec`。只支持 pip，不与本机发现、登记簿过滤、`--summary` 或 `--no-deps` 混用。镜像限于 `targets list --kind image` 和 `targets inspect image:<引用>`。

所有需要接触 Docker 的命令都必须显式指定 `--docker-host unix:///绝对路径`。不要使用远端地址。快照文件名始终在控制端解释。见[完整用例](v0.4.0.md)。

新增命令支持 `--json`。参数错误退出 2，运行时错误退出 1。扫描结果可含失败或缺失范围，`--strict` 在输出结果后对不完整采集返回 1。离线比较成功输出也可能存在不可比项，应检查结果字段。

## 通用选项

| 选项 | 适用命令 | 说明 |
| --- | --- | --- |
| `--json` | 支持结构化输出的命令 | 输出 JSON（当前 `schemaVersion: 2`）。`snapshot save` 始终写 JSON 文件，添加此选项后在标准输出另给保存摘要 |
| `--no-color` | 全部文本输出命令 | 禁用 ANSI 终端颜色（输出到管道、重定向、设置 `NO_COLOR` 或 `TERM=dumb` 时也会自动禁用） |
| `--strict` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 若任一适配器或环境扫描失败（`failed`）或不完整（`complete = false`），在照常输出结果后返回退出码 `1` |
| `--provider <id>` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 只扫描指定包管理器。可重复使用，如 `--provider npm --provider cargo`。可用 id：`homebrew_formula`、`homebrew_cask`、`npm`、`pip`、`gem`、`cargo`、`uv_tool` |
| `--env-path <路径>` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 显式纳入扫描的虚拟环境目录、项目目录（含 `.venv`/`venv`）或解释器可执行文件路径，可重复使用 |
| `--only-env-path` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 仅扫描通过 `--env-path` 显式指定的 Python/Node 环境，跳过宿主机其他环境自动发现（必须与至少一个 `--env-path` 联用，不能与 `--current-env-only` 同时使用） |
| `--current-env-only` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 只扫描当前 `PATH` 激活的默认环境，不执行多环境发现（兼容 M0 单环境模式） |
| `--summary` | `list` | 仅输出各适配器与环境的包数量摘要（不输出完整包明细），便于快速统计与节省上下文 |
| `--summary` | `project`、`system`、`reclaim plan`、`task` | 省略明细，保留范围、覆盖、缺口、统计、阻塞代码和后续查询 |
| `--strict` | `project`、`system`、`reclaim plan`、`task` | 部分采集时先输出报告，再返回 1。业务阻塞与采集状态分别判断 |
| `--json` | 全部命令（除 `completion`） | 输出 JSON（当前 `schemaVersion: 2`）。`snapshot save --json` 在写完快照文件后向标准输出打印结构化保存摘要 |
| `--no-deps` | `snapshot save` | 跳过轻量依赖元数据采集 |
| `--leaves` | `deps` | 列出无人依赖的顶层包（不带 `<包名>` 时的默认行为） |
| `--snapshot <文件>` | `doctor` | 对已有快照文件进行离线失效路径检查（兼容 v1 与 v2 快照）。注意：发现失效路径时退出码仍为 `0`，自动化请检查 JSON 的 `summary.issueCount` |
| `--top <N>` | `size` | 仅显示按 `--sort` 排序后占用最高的前 N 个包（汇总统计仍基于全量扫描） |
| `--sort <own\|exclusive\|closure>` | `size` | 指定包明细排序指标，默认 `own`（`ownBytes` 降序）；可搭配可选 `<包名>` 参数精准查询单个包的字节归因 |

`--provider` 给了不存在的 id 时，按用法错误处理（退出码 2），并列出可用 id。
`--env-path` 给了不存在的路径时，按用法错误处理（退出码 2），给出清晰错误提示。

## 各命令行为

### 项目检查

以下示例中的 `$PID` 指获准观察的进程号，`$PORT` 指要核对的端口。请传入实际值。

```sh
sweep-pkg project inspect .
sweep-pkg project inspect ./apps/api/src --root . --summary --json
sweep-pkg project list --root ./workspace --strict --json
```

默认检查起点目录。显式给出 `--root` 才向上查找，最多查到该根。起点越界返回 2，路径不存在返回 1。可读目录没有标记时返回 0 和 `unrecognized`。识别出项目只说明找到了清单，不判断能否运行。

`project inspect` 默认只做项目识别。需要时重复传入 `--include`。同一分项只执行一次。

| 分项 | 检查内容 | 独立查询 |
| --- | --- | --- |
| `environment` | 声明、当前工具和静态阻塞 | `project doctor` |
| `activity` | 一次进程采样、监听和归属线索 | `system activity` |
| `space` | 项目目录的占用、共享与未决字节 | `project size` |

```sh
sweep-pkg project inspect . --include environment --summary --json
sweep-pkg project inspect ./apps/api/src --root . --include environment \
  --include activity --include space --pid "$PID" --json
```

在 `project inspect` 中，`--pid` 只与 `--include activity` 一起使用，可重复传入获准观察的进程号。省略它时会检查全部可见进程，项目根只限定归属判断。返回字段见[项目总览](json-output.md#项目总览)。要持续观察进程变化，单独运行 `system activity`，同时指定 `--samples` 和 `--interval-ms`。分项采集时间不同，应按各自的时间和覆盖状态解读。例如，缺少 Node 且进程权限不足时，仍保留已完成的空间结果，总体为 `partial`，就绪状态为 `blocked`。

`project list` 必须指定根。它递归查找独立项目，跳过 Git 内部目录、依赖、构建目录和目录链接。只有能在范围内核实共同仓库时才合并仓库归属。遇到不可读取的目录或损坏清单，请同时查看 `projects` 和 `gaps`。静态检查按文件名识别生态，读取 `package.json` 时要求有效的 JSON 对象。对 `Cargo.toml` 和 `pyproject.toml` 只检查明显损坏的字符串、分隔符等，不校验完整 TOML 语法或依赖是否满足。

[新增报告](agent-resource-management.md#31-机器可读结果)支持 `--json`、`--summary`、`--strict`。完整检查即使有业务阻塞也返回 0。部分采集先输出结果，默认返回 0，严格模式返回 1。完全不可用返回 1，参数错误返回 2。请同时检查覆盖状态、阻塞项和缺口。

### 项目环境

```sh
sweep-pkg project doctor . --summary --json
sweep-pkg project why . --tool python --json
```

在终端和 Agent 的实际调用目录分别运行 `project why`。先对照项目根、声明和选中的命令，再查断链与被遮蔽的候选。工具名只能是单个命令名。Python 诊断默认查找 `python3`，要核对 `python` 请单独指定。查询不会加载 shell 配置、运行解释器、安装依赖或更改全局链接。

`project doctor` 只比较能核实的静态要求。版本 `3.12` 允许 `3.12.1`，复杂范围或动态选择保留为缺口。锁文件只说明可能使用哪种包管理器。检查结果为 `checks_passed` 时，已检查的条件满足，仍需另行验证项目运行。若同时有明确阻塞和证据缺口，返回 `blocked` 和 `partial`。

### 安装实例的影响

```sh
sweep-pkg project impact ./apps/api --root . --instance "$INSTANCE_ID" --json
sweep-pkg project impact ./apps/api --root . --instance "$INSTANCE_ID" \
  --snapshot ../evidence/packages.json --manifest ../evidence/manifest.json --json
```

从同一台机器的包清单中选取 `instanceId`。同名同版本的包可能来自不同环境。先核对安装位置和依赖链，再看哪些项目声明了相关依赖、哪些进程实际引用了对应文件。`project impact` 只有在显式给出 `--pid` 时才检查进程。该参数可重复。未观察到引用时，仍需考虑权限、未扫描的项目以及已关闭的文件。

不提供快照时，从范围内的 `.venv`、`node_modules` 读取静态元数据。提供 `--snapshot` 时，用本机记录与现有文件交叉核对。可选的 `--manifest` 用来比对迁移清单，`~/` 按当前用户的主目录解释。只核实项目内的精确依赖要求，分别报告缺失、版本不同、目标不明和未覆盖项。不会安装、升级或停止进程。

范围之外可能还有使用者，因此找到实例的报告会保留 `outside_scope_unknown`，覆盖为 `partial`。加 `--strict` 时先返回报告再退出 1。无法核实指定实例时，查看 `instance_not_verified` 和具体缺口。

### 端口和进程

```sh
sweep-pkg system port "$PORT" --protocol tcp --root . --pid "$PID" --json
sweep-pkg system activity --root . --pid "$PID" --summary --json
sweep-pkg system activity --root . --pid "$PID" --samples 3 --interval-ms 1000 --json
```

端口范围为 1 到 65535，默认查 TCP 监听，UDP 查绑定。`--root` 用于查找项目归属。端口查询可以省略根，活动查询要求提供根。默认检查本机可见的进程。重复传入 `--pid` 可将观测范围限制到这些进程，结果不能外推到其他进程。

用进程号和启动时间一起核对身份。工作目录、可执行文件、打开文件和入口脚本可以提供关联线索。共享进程可能还有其他使用者。命令只说明停止风险，不发送信号。单次查询显示累计 CPU（处理器）时间、读写量和 RSS（驻留内存），不能据此判断负载趋势或内存泄漏。

连续采样须显式指定次数和间隔，两者均为正整数。CPU 百分比以实际经过时间为分母，100% 表示占满一个核心。只对进程号和启动时间均相同的相邻读数计算差值。若进程退出、身份改变或读数不可用，请查看对应区间的缺口。

### 项目空间

```sh
sweep-pkg project size . --summary --json
sweep-pkg project size ./apps/api/src --root . --json
```

`size` 从指定边界内最近的项目根开始，找不到项目时从输入目录开始。它会进入依赖和产物目录，不跟随符号链接，也不会自动遍历用户主目录。按项目、工作树和类别查看时，多个位置可能指向同一文件。实际占用以去重结果为准。仍有链接、克隆范围不明或扫描中发生变动时，不能用目录大小预测会释放多少空间。

### 任务记录

先在项目工作树和扫描范围之外准备独立的证据目录，限制任务进程对该目录的写权限。每个任务使用自己的标识和一组新文件。下面假设当前目录就是工作树根，`../evidence` 已存在。

```sh
sweep-pkg task begin --project . --id demo-1 --out ../evidence/demo-1-before.json \
  --budget-bytes 1073741824 --pid "$PID" --json
sweep-pkg task inspect ../evidence/demo-1-before.json --json
sweep-pkg task finish ../evidence/demo-1-before.json --out ../evidence/demo-1-report.json --json
```

检查嵌套项目时，在开始时用 `--root` 指定可向上确认工作树的边界。默认只看 `--project` 指向的目录。可重复传 `--pid`，只观察指定的进程号，并用启动时间区分进程身份。任务开始后，查看与结束都沿用基线范围。中断后可反复查看同一基线，结束时必须使用新文件名。基线和报告拒绝覆盖已有文件，创建时仅允许文件所有者读写。基线最大为 64 MiB，传入的每份快照或回执最大为 8 MiB。

预算按同范围去重后的占用增长计算。增长可以为负数，不等于卷可用空间变化。达到预算时只提示，不中断任务，不自动移除文件或停止服务。

要核对包变化，在 `inspect` 或 `finish` 时同时提供已保存的 `--before-snapshot` 和 `--after-snapshot`。环境、范围或目标无法对齐时检查不可比原因，不能推断包已被移除。虚拟环境被替换时，该环境的包无法连续核对，其他项目文件和端口仍可比较。

如有独立控制端的操作记录，可重复传 `--receipt <文件>` 和 `--receipt-sha256 <预存摘要>`。控制端应在操作完成时另存回执原始字节的 SHA-256 摘要。不要在验收时从待验文件现算预期值。只有与任务、基线、目标、操作、对象前后状态和成功结果全部匹配的变化才能确认归属。字段见[任务证据](json-output.md#任务证据)。

程序无法单靠文件位置证明任务进程无权修改证据，因此会记录独立性缺口。此时默认返回 0，`--strict` 先输出部分报告再返回 1。即使使用 `--summary`，成功写入的基线和结束报告仍是完整文件。

### 工作树与缓存清理建议

- 保留工作树时，用 `reclaim --top 0 --json` 查看 `partialOptions`。局部清理与删除整树互斥。查看受保护工作树时省略 `--only-safe`，并保留 `preservedPaths` 中的路径。
- 用 `worktrees --json` 比对同源残留副本的 `duplicateAnalysis`。即使内容一致，残留工作树仍需人工确认。
- `caches`、`disk` 和 `reclaim` 支持 node-gyp、Electron、Go 构建缓存和 Gradle 临时目录。npx 按子目录检查占用，pnpm 按存储版本列出。版本不匹配或无法确认时不建议运行 `pnpm store prune`。

### 按目标卷规划可用空间

```sh
sweep-pkg reclaim plan --root ./workspace --volume ./workspace --goal-bytes 30000000000 \
  --protect ./workspace/current --preserve-recent-days 30 --pid "$PID" --summary --json
```

`--root` 只指定要扫描的目录，`--volume` 用现有路径指定要增加可用空间的卷。扫描根、保护路径都可重复。这里的目标是 30 GB，同一块磁盘上的其他卷也不能抵扣。用完整 JSON 查看候选的选择理由、保护与恢复条件。同一文件有多个名字时，要按整个组合重新估算。

默认检查本机可见进程。可重复指定 `--pid` 缩小可见范围，此时没有命中只能说明指定进程中未观察到引用。若保护的是目录，应将它放在获准的扫描范围内。范围外的目录不会被自动遍历，无法核实其内容时会阻止候选入选。保留天数按生成时间向前计算，检查文件变更和活动进程，无法确认时保留。

先看只含可直接再生缓存的保守方案，再看允许重新下载和编译的推荐方案。两者相同只列一次。预览不授予操作权限。实际操作前需重新核实范围、保护和在用状态。复测即使退出 0，也要独立检查新增断链、保护结果和卷的即时与延迟净变化。出现异常即停止扩大清理范围。

### `reclaim` 清理前后复测

```sh
sweep-pkg reclaim estimate --path ./dist --path ./node_modules --json
sweep-pkg reclaim checkpoint before.json --path ./dist --path ./node_modules --protect ./out --repo . --check-project . --json
# 由用户在命令之外执行已确认的清理
sweep-pkg reclaim verify before.json --wait 30 --strict --json
```

- `estimate` 至少需要一个非空的 `--path`。把想一起评估的文件或目录放在同一条命令中。重复路径、父子目录及硬链接按实际指向的文件去重，末级符号链接只计链接自身。该命令不扫描默认工作区或包管理器，不生成删除建议。
- `estimate` 返回的 `isComplete` 只说明选中路径的遍历是否完整。缺失路径、未到达的符号链接子项和未遍历的嵌套挂载点会产生警告，结果标记为不完整。即使遍历完成，也要检查预计值是否存在。
- `checkpoint` 的 `--path`、`--protect`、`--repo`、`--check-project <目录>` 均可重复，至少提供一个，路径不能为空。只有 `--path` 参与释放量估算。记录文件会替换同名文件，请放在测量与保护目录之外。命令不会执行清理或删除快照。
- `verify` 会展示基线中的估算。全部目标确已移除、估算已知且可在同一卷上完整比较时，报告即时可用空间增量与估算的差值。正值表示卷空间增量更大，负值表示更小。卷上其他写入也会影响差值。
- `checkpoint --check-project` 记录已有失效链接。现场 `verify` 继承这些项目，也可重复传入 `--check-project <目录>` 添加项目。两处都未指定时，从占用减少的依赖或构建目录向上查找项目，优先检查工作区根目录。
- 有基线的项目只报告新增失效链接。没有基线时只报告指向占用减少目标的失效链接。查看 `Affected projects` 中的样本和恢复建议，命令不会自动执行。
- 省略复测文件时，按基线范围现场检查。默认立即采样，每个 `--wait <非负整数秒>` 在上次采样后追加一次卷采样。提供复测文件时完全离线，须使用相同的 `--path`，已删除路径也保留参数。如需离线核对项目，在两次 `checkpoint` 时传入相同的 `--check-project`。离线 `verify` 传入 `--wait` 或 `--check-project` 退出 2。
- `--strict` 先输出完整报告。保护路径丢失或改变、原分支消失或移动、扫描不完整均退出 1。仅发现依赖断链、新增文件或空间增量较小不触发完整性失败。详见[清理可靠性 P1](cleanup-reliability-p1.md)。
- `reclaim` 与 `disk` 分开报告目录占用和预计立即释放量。忽略文件中的验收材料、镜像、嵌套仓库、活跃缓存和不完整扫描均不可按安全项处理。遇到本地快照且卷可用空间增加远小于目录减少量时，暂停扩大清理范围并检查快照。详见[清理可靠性规格](cleanup-reliability-p0.md)。
- `reclaim` 跨来源去重后，单项占用之和可能大于汇总值。查看安全候选的独占、共享和未决字节时，使用 [P2 的文件级估算](cleanup-reliability-p2.md)。例如一个构建文件在保留目录中还有硬链接，清理构建目录后该文件的数据仍然保留。实际变化以同一卷的复测结果为准。

### `providers`

对每个适配器只查找主工具，不执行扫描，所以速度快。

文本输出示例：

```
ID                NAME                AVAILABLE  EXECUTABLE
homebrew_formula  Homebrew Formulae   yes        /opt/homebrew/bin/brew
homebrew_cask     Homebrew Casks      yes        /opt/homebrew/bin/brew
npm               npm Global          yes        /Users/me/.nvm/versions/node/v22.11.0/bin/npm
pip               pip (Python)        yes        /opt/homebrew/bin/python3
gem               Ruby Gems           yes        /usr/bin/gem
cargo             Cargo (Rust)        yes        /Users/me/.cargo/bin/cargo
uv_tool           uv Tools            yes        /opt/homebrew/bin/uv
```

### `list`

扫描后按以下顺序输出：适配器注册顺序 → 包名（不区分大小写）→ 版本 → 环境 → 安装路径。同一个包装了多个版本或装在多个环境时，每个安装实例占一行。

文本输出示例（当有包输出时包含 `ENVIRONMENT` 列以区分不同运行环境）：

```
PROVIDER          ENVIRONMENT         NAME        VERSION
homebrew_formula  homebrew            openssl@3   3.3.2
pip               venv (projA/.venv)  numpy       2.1.0
pip               venv (projB/.venv)  numpy       2.1.0
cargo             cargo               ripgrep     14.1.1
```

扫描失败或未安装的包管理器（以及部分失败的环境）在标准错误输出一行说明，例如：

```
gem: not installed
pip [venv:deadbeef]: scan failed: <错误信息>
```

### `search <关键词>`

在包名中查找关键词，不区分大小写，包含即算匹配。输出格式与 `list` 相同。JSON 输出保留失败和未安装的适配器及环境记录。

### `snapshot save <文件>`

- 扫描并写入 `schemaVersion: 2` 快照文件，结构见 [json-output.md](json-output.md)。
- 文件已存在时覆盖。先写到同目录的临时文件，再改名替换，避免中途出错留下半个文件。
- 成功后在标准错误输出一行摘要，例如 `saved 412 packages from 6 providers to before.json`。标准输出不写内容。

### `snapshot diff <旧快照> <新快照>`

- 规则见 [snapshot-diff.md](snapshot-diff.md)。
- 文本输出按"新增 / 移除 / 变化 / 无法比较"分组。带环境标识时附在适配器后方括号内，例如：

```
+ pip [venv:9e8f7a6b]  numpy      2.1.0
- npm [nvm:3a4b5c6d]   typescript 5.7.2
~ homebrew_formula     openssl@3  3.3.2 -> 3.3.2, 3.4.0
? pip [venv:deadbeef]  scan_failed (after)
```

- 两份快照没有差异时输出 `no changes`。
- 有没有差异都返回 0。

## 输出位置

- **标准输出（stdout）**：只放结果数据。使用 `--json` 时，标准输出只有一个完整的 JSON 文档。
- **标准错误（stderr）**：提示、警告、错误信息。

## 终端着色与错误提示（M3）

- **自动去色**：仅当输出连接到交互式终端（TTY）、环境变量 `NO_COLOR` 未设置（或为空）、`TERM != "dumb"` 且未传 `--no-color` / `--json` 时输出 ANSI 语义着色。输出到管道或文件时自动完全去除颜色控制符。
- **错误引导**：运行时错误与用法错误不仅说明原因，还给出下一步建议（例如拼错 `--provider` 别名时推荐最接近的 ID；读取高版本快照时提示升级 `sweep-pkg`；找不到快照文件时提示先运行 `snapshot save`）。

## 退出码

| 退出码 | 含义 | 例子 |
| --- | --- | --- |
| 0 | 命令执行完成 | 默认模式下包括部分包管理器或部分环境扫描失败的情况 |
| 1 | 运行错误或严格扫描失败 | 快照文件读不了或写不了；文件不是合法 JSON；快照 `schemaVersion` 高于支持版本（> 2）；开启 `--strict` 且存在失败或不完整扫描 |
| 2 | 用法错误 | 未知命令、缺少参数、未知的 `--provider` id、不存在的 `--env-path`、不支持的补全 Shell |
