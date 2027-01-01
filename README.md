# Sweepkg

Sweepkg 是面向开发者和 AI Agent 的包管理与开发空间诊断工具，提供**多环境包盘点与依赖图、单次内存快照、Git Worktree 安全审计、编译产物与包/AI 缓存分析，以及语义磁盘树与一站式可回收空间体检**。

项目源码位于 [JadeSnow7/Sweepkg](https://github.com/JadeSnow7/Sweepkg)。本公开版采用 GNU GPL 第 3 版，仅此版本（`GPL-3.0-only`）。商标、图标、截图和美术的权利边界及第三方声明见 [NOTICE](NOTICE)。更早版本的历史 Release 和验收链接保留原出处。

命令行和 Homebrew 安装名沿用 `sweep-pkg`，macOS 应用文件名仍为 `SweepPkg.app`。

## v0.5.0 统一架构与 macOS 工作区

`v0.5.0` 已合入主线，新增 [Agent 只读接口](doc/spec/agent-cli.md)、[共享展示数据](doc/unification/architecture.md) 和 [macOS 三栏工作区](doc/unification/macos.md)，延续原有安装入口和命令。

只构建 CLI（命令行程序）并查看能力说明，无需启动 App 或扫描本机。

```sh
swift build -c release --product sweep-pkg
.build/release/sweep-pkg agent capabilities
```

在 macOS 14 及以上试用桌面版时，首次打开会读取标准位置的 Homebrew 和全局 npm 安装记录。默认不启动包管理器、不遍历安装占用，也不扫描项目。用 ⌘O 选择 `~/workspace` 内的具体目录，或在启动时指定目录。真实资源只提供读取、估算和预览，示例需要在“数据来源”中主动载入。

```sh
macOS/build-app.sh release
open -n .build/apps/release/SweepPkg.app --args --folder "$PWD/macOS"
```

[功能矩阵及读取范围](doc/unification/live-data.md) · [桌面使用指南](doc/unification/macos.md) · [本机窗口与跨端验收](doc/acceptance/live-data.md) · [原有资产和数据模型](doc/unification/assets.md) · [Agent JSON Schema](doc/spec/agent-v2.schema.json) · [原版兼容和测试记录](doc/acceptance/unification.md)

## 安装

通过 Homebrew Tap（第三方软件源）安装预编译版本，支持 macOS arm64 和 Linux x86_64，并自动安装 zsh、bash、fish 补全脚本。[v0.5.0 Release](https://github.com/JadeSnow7/Sweepkg/releases/tag/v0.5.0) 提供原版附件的原样副本，版本和摘要不变，继续采用 Apache-2.0。当前主线的项目自有源码采用 GPL-3.0-only。

```sh
brew install jadesnow7/tap/sweep-pkg
sweep-pkg --version
```

也可直接下载适合平台的原版压缩包，并下载 [SHA256SUMS.txt](https://github.com/JadeSnow7/Sweepkg/releases/download/v0.5.0/SHA256SUMS.txt) 核对摘要。

| 平台 | 直接下载 | SHA-256 |
| --- | --- | --- |
| macOS arm64 | [sweep-pkg_0.5.0_darwin_arm64.tar.gz](https://github.com/JadeSnow7/Sweepkg/releases/download/v0.5.0/sweep-pkg_0.5.0_darwin_arm64.tar.gz) | `3b89c3180205286e9894e88103579790fc95a00b5051a20189d71407928c14c2` |
| Linux x86_64 | [sweep-pkg_0.5.0_linux_x86_64.tar.gz](https://github.com/JadeSnow7/Sweepkg/releases/download/v0.5.0/sweep-pkg_0.5.0_linux_x86_64.tar.gz) | `c996131afce43443631af4e3fbccdba815b036a60b041cbf15ac0b2618e10b6e` |

在下载目录运行对应平台的命令，将输出与摘要文件中同名文件的记录逐字比对。一致后再解压使用。

```sh
# macOS arm64
shasum -a 256 sweep-pkg_0.5.0_darwin_arm64.tar.gz
# Linux x86_64
sha256sum sweep-pkg_0.5.0_linux_x86_64.tar.gz
```

从源码构建需要 Swift 6.0 或更新版本，macOS 最低支持 13。在仓库根目录运行以下命令，构建产物位于 `.build/release/sweep-pkg`。

```sh
swift build -c release --product sweep-pkg
export PATH="$PWD/.build/release:$PATH"
```

## 快速上手

查看可用的包管理器、列出已安装的包或按包名查找。

```sh
sweep-pkg providers
sweep-pkg list
sweep-pkg search openssl
```

扫描默认发现多个 Python 和 Node.js 环境。可以显式加入项目虚拟环境，也可以只扫描当前 `PATH` 对应的环境。

```sh
sweep-pkg list --provider pip --env-path "$HOME/projects/my-project/.venv" --only-env-path --json
sweep-pkg list --summary --json
sweep-pkg list --provider npm --current-env-only
```

在软件包变更前后各保存一份快照，再比较差异。

```sh
sweep-pkg snapshot save before.json --json
# 软件包变更后运行以下命令
sweep-pkg snapshot save after.json --json
sweep-pkg snapshot diff before.json after.json --json
```

查看依赖与删除影响、重复安装、失效路径和占用最高的软件包。

```sh
sweep-pkg deps openssl@4 --provider homebrew_formula
sweep-pkg duplicates
sweep-pkg doctor --snapshot after.json
sweep-pkg size openjdk@17 --provider homebrew_formula --json
sweep-pkg size --sort own --top 10
```

深度开发空间诊断、依赖图导出与单次内存快照（v0.2.0 新增）：

```sh
sweep-pkg memory --top 10
sweep-pkg graph --provider homebrew_formula --provider pip --no-size --json
sweep-pkg worktrees --root ~/workspace --only-reclaimable
sweep-pkg artifacts --root ~/workspace --stale-days 14
sweep-pkg caches
sweep-pkg disk ~/workspace/my-project --max-depth 2
sweep-pkg reclaim --root ~/workspace --top 20
sweep-pkg reclaim estimate --path ./dist --path ./node_modules --json
```

依赖分析支持 Homebrew Formula、pip、npm 和 RubyGems，在同一包管理器的同一环境内解析依赖。删除影响基于已采集的依赖信息。

## v0.4.0 项目和资源检查

检查项目能否运行，先看环境要求，再用 `project why` 解释实际选中的命令。需要观察服务或统计磁盘占用时再增加对应检查。示例中的 `$PID` 是获准查看的进程号。

```sh
sweep-pkg project inspect . --include environment --summary --json
sweep-pkg project why . --tool python3 --json
sweep-pkg project inspect . --include environment --include activity --include space --pid "$PID" --json
```

`summary.readiness` 为 `blocked` 时先处理明确阻塞，`unknown` 时查看缺少的证据。`checks_passed` 只覆盖已核实的静态条件，程序不会运行项目脚本。再看 `coverage` 和 `gaps`，部分采集也可能发现明确阻塞。

要在指定卷增加 30 GB 可用空间，先确定扫描范围和必须保留的目录。下面保留 `./workspace/current` 和近期活跃的内容，只检查指定进程的引用。

```sh
sweep-pkg reclaim plan --root ./workspace --volume ./workspace --goal-bytes 30000000000 \
  --protect ./workspace/current --preserve-recent-days 30 --pid "$PID" --json
```

计划只读。检查每份方案的 `goalStatus` 和排除理由。其他卷的空间不能抵扣目标，未检查的进程仍可能在用这些文件。实际新增空间要在另行获准的操作前后用同卷的 `reclaim checkpoint` 和 `reclaim verify` 复测。

[命令示例](doc/spec/cli.md#项目检查) · [任务记录](doc/spec/cli.md#任务记录) · [报告字段](doc/spec/json-output.md#本机项目和资源报告) · [本机验收记录](doc/acceptance/agent-resource-management.md)

## v0.4.0 跨目标只读盘点

同一项目在本机正常、容器里却缺包时，可以用两份快照比较。以下示例要求两个环境可信且已获准读取，`$SOCKET` 指向已运行的本地 Docker 端点，例如 `unix:///var/run/docker.sock`。

```sh
sweep-pkg targets inspect docker:dev --docker-host "$SOCKET" --json
sweep-pkg snapshot save local.json --target host --venv "$PWD/.venv" --allow-exec --strict --json
sweep-pkg snapshot save dev.json --target docker:dev --docker-host "$SOCKET" --venv /opt/venv --allow-exec --strict --json
sweep-pkg compare local.json dev.json --role project-tests --json
```

`--allow-exec` 允许运行指定虚拟环境已有的 Python 读取包元数据。`compare` 离线核对同一用途的两到三份清单，分别报告版本、路径、解释器、平台、依赖和两侧独有项。先检查每一对结果的 `incomparable`，避免把读取失败当成缺包。

还可查看本地镜像、读取已经运行的 Lima Linux 虚拟机，或登记 Docker 容器后追踪同一实例的变化。见[命令示例与边界](doc/spec/v0.4.0.md)和[验收记录](doc/acceptance/v0.4.0.md)。不指定目标的旧命令仍只操作本机。

## v0.3.0 环境登记与清单迁移

在源机器登记 Python 虚拟环境后导出清单。在目标机器准备相应环境，再核对差异并预览补装命令。清单中的 `~/` 按目标用户的主目录展开。

```sh
sweep-pkg env add ~/projects/my-project/.venv
sweep-pkg manifest export packages.json
sweep-pkg manifest check packages.json
sweep-pkg manifest sync packages.json
sweep-pkg manifest sync packages.json --apply
```

默认导出显式安装的包，pip 只包含已登记环境中的顶层包。`--include-all` 导出所选生态的全部扫描结果。`sync` 默认补装缺失项。`--upgrade-mismatch` 追加版本不一致项的升级步骤，`--pin-versions` 让 pip、npm、Cargo 和 RubyGems 按清单版本补装。Homebrew 按名称安装。

`ops`、链接修复和 `manifest sync` 默认演练。查看计划和拦截原因后，用 `--apply` 执行。需要覆盖可执行步骤的拦截时再加 `--force`。缺失环境须先恢复并使其能被本机发现。包操作和清单同步默认保存执行前后快照及回执，可用 `SWEEP_PKG_STATE_DIR` 指定状态目录。登记簿可用 `SWEEP_PKG_REGISTRY_PATH` 指定，`--no-registry` 可忽略登记簿。

## 命令

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg project inspect / list` | 识别指定项目或工作区，可按需合并环境、活动和空间报告 |
| `sweep-pkg project doctor / why` | 核对静态运行条件，解释命令选择和版本依据 |
| `sweep-pkg project impact / size` | 追踪安装实例的依赖方，或按项目与工作树统计空间 |
| `sweep-pkg system port / activity` | 核对端口、进程身份和项目归属，可连续采样 |
| `sweep-pkg reclaim plan` | 按目标卷、字节目标和保护范围预览方案 |
| `sweep-pkg task begin / inspect / finish` | 将基线和结束报告写入指定的新文件，中途可重复检查 |
| `sweep-pkg agent capabilities` | 当前开发分支的只读能力探测。另有 `scan`、`disk`、`graph`、`estimate`、`plan`、`verify`，详见 [Agent 接入](doc/spec/agent-cli.md) |
| `sweep-pkg providers` | 查看支持的包管理器及其可用状态 |
| `sweep-pkg targets list / inspect / register` | 枚举指定运行时、查看目标或登记本地容器身份 |
| `sweep-pkg compare <文件> <文件> [第三份文件] --role <用途>` | 按共同项目角色离线比较 Python 虚拟环境 |
| `sweep-pkg list` | 列出已安装的软件包及其环境；支持 `--summary` 仅输出包数量摘要 |
| `sweep-pkg search <关键词>` | 按包名查找软件包 |
| `sweep-pkg snapshot save <文件>` | 保存 v2 JSON 快照（默认含轻量依赖），支持 `--json` 输出保存摘要 |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 比较包、版本和可比较的依赖变化，兼容 v1 与 v2 快照 |
| `sweep-pkg deps [包名]` | 查看直接依赖、传递依赖与删除影响。省略包名或使用 `--leaves` 可列出无人依赖的包 |
| `sweep-pkg duplicates` | 根据依赖方数量、命令搜索路径及磁盘占用给出保留与移除建议。`--no-size` 跳过体积统计 |
| `sweep-pkg env add/list/remove/prune` | 登记、检查和移除 Python、Node 或工作区路径，预览并清理失效登记 |
| `sweep-pkg link check/repair/switch/relink` | 检查命令遮蔽与断链，修复链接、切换 Homebrew 公式或改写迁移后的链接目标 |
| `sweep-pkg ops install/upgrade/uninstall/autoremove` | 预览并执行原生包管理命令，检查受影响的依赖方和运行环境 |
| `sweep-pkg manifest export/check/sync` | 导出便携清单、核对环境与版本、补装缺失包 |
| `sweep-pkg doctor` | 检查失效的安装路径、工具路径和符号链接 |
| `sweep-pkg size [包名]` | 统计包自身、独占与共享依赖空间，支持单包查询与 `--sort`，全局对硬链接去重 |
| `sweep-pkg graph` | 导出依赖星图结构（节点、边、环境星团、跨生态运行时关联，以及 `--diff` 快照变更标注） |
| `sweep-pkg memory` | 单次本机内存快照（压力等级、Swap、构成明细与 Top N 进程） |
| `sweep-pkg worktrees` | 审计 Git 仓库与工作树（覆盖 `--root` 与 T3/Codex/Cursor 目录），按安全等级输出清理依据 |
| `sweep-pkg artifacts` | 按项目特征文件扫描可重建的编译产物与本地依赖（`.build`、`target`、`node_modules`、`out` 等） |
| `sweep-pkg caches` | 扫描包管理器下载缓存与 AI Agent 缓存/历史会话/本地模型足迹 |
| `sweep-pkg disk [路径]` | 生成带 8 大语义分类、安全等级与小项折叠守恒的目录树（为分块磁盘可视化预埋数据） |
| `sweep-pkg reclaim` | 一站式聚合孤儿包、废弃工作树、编译产物与包/AI 缓存，自动去重并输出分级可回收清单 |
| `sweep-pkg reclaim estimate --path <路径>` | 只读估算一组指定文件或目录共同移除后能释放的空间。可重复传入 `--path`，不对删除安全性作判断 |
| `sweep-pkg reclaim checkpoint` / `verify` | [记录清理前的估算，复测同一卷的实际增量](doc/spec/cli.md#reclaim-清理前后复测)，核对保护文件和项目完整性 |
| `sweep-pkg completion <Shell>` | 生成 zsh、bash 或 fish 的自动补全脚本 |
| `sweep-pkg --version` | 显示版本 |
| `sweep-pkg --help` 或 `sweep-pkg <命令> --help` | 查看帮助 |

## 常用选项

扫描选项适用于 `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor` 和 `size`。使用 `doctor --snapshot` 时请省略扫描选项。

| 选项 | 作用 |
| --- | --- |
| `--json` | 将 v2 JSON 结果写到标准输出，供脚本和 AI Agent 读取。每个安装实例都有稳定的 `instanceId`。`snapshot save --json` 在写完快照后向标准输出打印保存摘要 |
| `--provider <id>` | 限定扫描的包管理器，可重复使用 |
| `--env-path <路径>` | 加入环境目录、含 `.venv` 或 `venv` 的项目目录或解释器路径，可重复使用 |
| `--only-env-path` | 仅扫描通过 `--env-path` 显式指定的 Python/Node 环境，跳过宿主机其他环境自动发现 |
| `--current-env-only` | 只扫描当前 `PATH` 对应的默认环境 |
| `--summary` | 运行 `list` 时仅输出各适配器与环境的包数量摘要 |
| `--no-color` | 禁用终端颜色。通过管道或重定向输出时也会自动去色 |
| `--strict` | 所选适配器或环境扫描失败或不完整时，照常输出结果并返回退出码 1 |
| `--no-deps` | 保存快照时跳过依赖信息采集 |
| `--leaves` | 运行 `deps` 时列出无人依赖的包 |
| `--snapshot <文件>` | 让 `doctor` 检查快照中记录的路径。发现问题时退出码仍为 0，自动化可读取 JSON 的 `summary.issueCount` |
| `--top <N>` | 让 `size` 仅显示按 `--sort` 排序后占用最高的前 N 个包，汇总覆盖全量扫描结果 |
| `--sort <指标>` | 让 `size` 按 `own`（默认）、`exclusive` 或 `closure` 排序 |

`--provider` 支持 `homebrew_formula`、`homebrew_cask`、`npm`、`pip`、`gem`、`cargo` 和 `uv_tool`。

## AI Agent 技能文件（Skill）

仓库内置了官方 Agent Skill [skills/sweep-pkg/SKILL.md](skills/sweep-pkg/SKILL.md)，包含规范适配器 ID、环境隔离、紧凑 JSON 查询与快照审计闭环，可直接交给 Antigravity、Codex、Claude Code 或 Atomium 使用，省去重复探索 `--help` 的上下文开销。

## 手动配置 Shell 补全

**zsh** — 生成补全文件，然后把最后两行加入 `~/.zshrc`，让 `fpath` 在 `compinit` 执行前包含补全目录。若已有 `compinit`，只需在它前面加入 `fpath` 设置。

```zsh
mkdir -p ~/.zfunc
sweep-pkg completion zsh > ~/.zfunc/_sweep-pkg
fpath=(~/.zfunc $fpath)
autoload -Uz compinit && compinit
```

**bash** — 将下面这行加入 `~/.bashrc`，再启动新的 Bash 会话。

```bash
source <(sweep-pkg completion bash)
```

**fish** — 在 Fish 中将脚本写入补全目录。

```fish
mkdir -p "$__fish_config_dir/completions"
sweep-pkg completion fish > "$__fish_config_dir/completions/sweep-pkg.fish"
```

## 退出码

`project`、`system`、`reclaim plan` 和 `task` 支持 `--summary` 查看摘要。`--strict` 在部分采集时先打印报告，再返回 `1`。采集完整但发现业务阻塞仍返回 `0`，完全不可用返回 `1`。脚本应同时核对退出码、覆盖状态和检查结论。

| 退出码 | 含义 |
| --- | --- |
| `0` | 命令执行完成。默认模式下，局部扫描失败仍返回 0，失败详情会随结果输出 |
| `1` | 运行错误，例如无法读取快照，或 `--strict` 检测到扫描失败或不完整 |
| `2` | 用法错误，例如缺少参数、未知包管理器 ID 或不支持的补全 Shell |

[项目文档](doc/README.md) · [命令行规范](doc/spec/cli.md) · [更新日志](CHANGELOG.md) · [GPL-3.0-only 许可证](LICENSE) · [许可与素材声明](NOTICE)
