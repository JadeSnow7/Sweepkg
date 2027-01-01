# SweepPkg 本机数据验收

2026-12-30 · macOS 26.7.3 · Apple Silicon · Apple Swift 6.4.4

桌面工作区与独立命令在相同的已授权范围内得到了一致的安装实例、依赖、空间、分类和计划。桌面使用已确认的三栏布局。真实资源只有只读查询和预览。本次没有删除真实文件、安装或卸载包、修改链接或把扫描结果发送到外部服务。

[功能矩阵与数据来源](../unification/live-data.md) · [运行与交互](../unification/macos.md) · [Agent 契约](../spec/agent-cli.md) · [历史示例验收](macos-workspace.md)

## 如何亲自检查

在这份独立工作树的根目录运行。打包脚本只生成本地临时签名的开发版，无需安装。默认启动只读取标准包记录，按 ⌘O 选择开发目录，⌘R 刷新。希望重现下图时，先关闭正在运行的同一开发版，再用下面的命令直接指定目录。

```sh
GIT_ALLOW_PROTOCOL=file swift build --disable-automatic-resolution -j 4 -c release --product sweep-pkg
GIT_ALLOW_PROTOCOL=file macOS/build-app.sh release
open -n .build/apps/release/SweepPkg.app --args --folder "$PWD/macOS"
.build/release/sweep-pkg agent capabilities
```

预期看到“本机 · 只读”。不选择目录时，开发空间提示选择文件夹。没有安装记录或读取失败时请查看“读取提示”。可在“数据来源”中切换包来源、载入示例、设置内存基线或比较记录。旧全局命令继续保留。开发版也沿用版本串 `0.4.0`，应通过工作树路径和 `agent capabilities` 的 `localMetadata` 识别。

## 实机对照

真实验证只观察 `/opt/homebrew` 与 `/usr/local` 下的标准 Homebrew 和全局 npm 安装元数据、这份工作树的 `macOS` 子目录、该目录所在卷的基本计数。这组实机对照没有对整个工作区、其他项目、用户缓存、运行进程或磁盘做普查。未主动开启递归测量安装目录，包占用显示“未测量”。下表是当时的观察值，不是对其他机器的固定断言。

| 范围 | 观测值 | 如何理解 |
| --- | --- | --- |
| 软件包 | 149 个实例，其中 Formula 119、Cask 21、npm 9 | 分为 3 个环境组，依据安装记录，未验证工具能否运行 |
| 关系 | 128 条已解析依赖，1 条运行时关系，0 条重复关联 | 27 个实例存在 `unresolved_dependency`。图为部分数据，不能据此断言可以移除 |
| 目录 | 39 个文件，物理占用 2,027,520 B | 磁盘报告完整。低风险和需检查各 0 B，其余为受保护占用 |
| 项目 | 1 个项目、2 个资源组 | 有 1 项 `allocation_unresolved`。分组占用不可直接相加 |
| `Sources` 联合估算 | 已观察占用 229,376 B | 即时回收量未知。占用、可回收量与卷可用量变化分别记账 |
| 项目清理预览 | 目标 2,000,000 B，`executionAllowed = false` | 未查询活动状态，`activity_not_queried` 导致部分覆盖。窗口另选 `Sources` 为保护项，候选 0、预计 0 B。未执行真实清理 |

[跨进程测试](../../macOS/Tests/SweepPkgMacTests/LiveParityTests.swift) 启动独立 Release 命令和窗口使用的 `WorkspaceModel`。对 `graph`、`disk`、`scan`、`plan` 和 `estimate` 分别在对应窗口读取或估算前后各取一次 Agent 报告。前后两次的报告均与窗口数据比较，另查标准错误的诊断和退出码，包括 `--strict` 的部分结果。此次对照区间为 **242 毫秒**。各次读取独立进行，期间文件系统仍可能变化。这个数字只描述本次对照。

比较时仅忽略 `generatedAt`、`observedAt`、`scanDurationMs`、`availableBytes` 和 `usedBytes`。保留每条资源 ID、顺序、分配、估算、风险、证据缺口与计划字段。另核对 `list`、`search`、`duplicates`、`doctor`、`graph`、`deps NAME`、`deps --leaves`、`disk`、`project size`、`reclaim estimate`、`reclaim plan` 的 JSON，以及一条实际 Node.js 运行时的移除影响预览。真实清单和完整报告只在内存中比较。验收输出只记录汇总、缺口代码和测试结论。

## 原生窗口

这 10 张图来自 [WindowTest](../../macOS/Tests/Window/WindowTest.swift) 启动的同一套 SwiftUI 源文件。测试包使用独立标识，在屏幕可用且已有授权时，按本应用的窗口编号抓取主窗口或附着面板。这里没有使用渲染替代图。公开依赖子图只保留白名单中的包和标准安装路径。图中使用工作区相对位置，不含用户名、私人项目或完整安装清单。已移除文本和 EXIF 元数据，按 ImageIO 逐像素比对，10 张均与源截图相同，分辨率 2440 × 1500。

[![真实目录的分块图、左侧页面与常驻检查器](live-data/live-02-space.png)](live-data/live-02-space.png)

| 目录与估算 | 预览、软件包与比较 |
| --- | --- |
| [01 概览和数据覆盖](live-data/live-01-overview.png) | [06 只读清理预览](live-data/live-06-preview.png) |
| [02 风险分块与占用](live-data/live-02-space.png) | [07 安装实例和筛选](live-data/live-07-packages.png) |
| [03 下钻和面包屑](live-data/live-03-folder.png) | [08 依赖与反向引用](live-data/live-08-dependencies.png) |
| [04 按项目分组](live-data/live-04-projects.png) | [09 依赖星图与选中实例](live-data/live-09-galaxy.png) |
| [05 联合估算和未知量](live-data/live-05-estimate.png) | [10 内存基线比较](live-data/live-10-compare.png) |

[![同一个安装实例的依赖星图，与清单及检查器联动](live-data/live-09-galaxy.png)](live-data/live-09-galaxy.png)

- 真实模式记录了 51 项通过结果，包含 10 次抓图和最终通过标记。覆盖三页、目录进入和返回、列表与项目分组、估算和保护、预览关闭、依赖子图、列表与星图联动、刷新取消、基线比较，以及仅 Formula 与全部三来源相互切换。更换来源不重新扫描目录，刷新保留选中 ID 与过滤范围。
- 示例模式记录了 49 项通过结果，覆盖未测得大小、重复安装、运行时环境、保护状态、取消与确认。取消后示例文件仍在，确认后只移除临时生成的单个测试文件。复测确认保护文件完整，文件占用降低，缺失的卷变化保持未知。再次复测沿用原基线。
- 侧栏、表格和分段控件走 AppKit。`--buttons` 在本测试进程内触发原生按钮。真实下钻走“查看内容”，取消刷新和部分选中直接调用窗口模型。未模拟全局键鼠、真实文件选择器或本轮的双击动作。示例双击记录见[上一轮验收](macos-workspace.md)。
- 最终开发包经 `codesign --verify --strict` 验证。先后通过 `open -gn` 默认入口和带 `--folder` 的入口启动。各自核对开发包路径、进程启动完成和 1098 × 675 原生窗口，再关闭刚启动的进程。复测时 Mac 已锁屏，未唤醒或改变权限，未从这两个进程取得截图。上述实拍来自屏幕可用时的原生测试窗口。最终 Core 另跑了一遍不抓图的真实按钮检查，41 项通过。

## 离线回归与兼容

以下脚本需要本地已有的依赖、Xcode 和 macOS 的 `sandbox-exec`。仅在上述授权范围下另行运行后两组实机用例。普通离线回归不选择真实数据。

```sh
/bin/bash Tests/Integration/scoped-macos.sh debug
/bin/bash Tests/Integration/scoped-macos.sh release

# 同一工作树，已构建 Release CLI
SWEEPPKG_LOCAL_PARITY=1 GIT_ALLOW_PROTOCOL=file swift test --package-path macOS \
  --scratch-path .build/macOS --disable-automatic-resolution -j 4 -c release \
  -Xswiftc -warnings-as-errors --filter LiveParityTests

# 按钮检查和窗口捕获只使用现有权限。未授权时省略这些标志
GIT_ALLOW_PROTOCOL=file macOS/test-window.sh --live --buttons --capture
GIT_ALLOW_PROTOCOL=file macOS/test-window.sh --buttons
```

| 本地套件 | Debug | Release |
| --- | --- | --- |
| Core | XCTest 36 通过，Swift Testing 273 通过、1 跳过 | XCTest 36 通过，Swift Testing 273 通过、1 跳过 |
| CLI | XCTest 131 通过，Swift Testing 6 通过 | XCTest 131 通过，Swift Testing 6 通过 |
| macOS | Swift Testing 29 通过、1 跳过 | Swift Testing 29 通过、1 跳过 |
| 单独实机对照 | 未重复 | Release 命令与窗口模型比对通过 |
| 集成脚本 | Agent、隔离目标和冒烟通过 | Agent、隔离目标和冒烟通过 |

每种离线配置实际通过 **475** 项，另有 2 项跳过。预编译时单独跑的筛选用例没有重复计数。跳过项是整机打开文件枚举和需要主动启用的真实数据对照。CLI 另有 26 项依赖宿主进程、任务、内存、卷活动或完整复测证据的用例未纳入此配置，具体过滤项见[脚本](../../Tests/Integration/scoped-macos.sh)。两种配置的集成脚本都使用独立 Release CLI。

- 合成目录检验空结果、不可用、权限或链接错误、部分数据、跨卷边界、记录超限、版本冲突、共享文件、目录保护、文件类型变更、快照不可比较和检查点复测。独立复核后补测目录额度不能在超限后复用、刷新时文件与目录互换、来源失败与真实零字节区分，以及来源缺口随 JSON 返回。
- 早期运行的旧测试包含只读的系统卷和进程探针，部分发现路径还可能访问本机包工具。最终配置在临时 HOME 下运行 Core 与 macOS 测试包，对 CLI 子进程、原生测试包和冒烟脚本限制宿主安装工具、相关系统探针及外连。旧 `reclaim` 用例也应用相同限制。涉及 Python 选择的回归用例只比较自己创建的两个解释器。测试没有对真实资源执行清理或包变更。
- [独立命令测试](../../Tests/Integration/agent_smoke.py) 将单个可执行文件复制到临时目录。与本机 Homebrew 的 `v0.4.0` 核对了 25 个老命令帮助入口、2 种合成报告的稳定字段，并用新旧两版分别写入和交叉读取软件包快照、仅含保护文件的检查点。未在旧版上重跑需要整机探针的另外三类对照。
- [JSON Schema 验证](../../Tests/Integration/validate-agent-schema.cjs) 用本机已有的 Ajv 8 校验 35 份合成 JSON，覆盖 6 类报告、能力声明与错误流，拒绝 74 个无效变体。旧 v2 能力对象仍可读取。真实包清单没有写入样本目录。

单独复现兼容与 Schema 测试时，请使用已安装的旧版命令、Python 3 和能解析 `ajv/dist/2020` 的 Node.js 环境。下面只写入临时目录中的合成样本。

```sh
samples="$(mktemp -d "$PWD/.build/check-agent.XXXXXX")/json"
python3 -I -S -B Tests/Integration/agent_smoke.py .build/release/sweep-pkg --scoped \
  --baseline /opt/homebrew/bin/sweep-pkg --samples "$samples"
node Tests/Integration/validate-agent-schema.cjs "$samples"
```

## 仍未覆盖

只在上述 Apple Silicon Mac 上实际运行。`otool -L` 检查显示独立命令未链接 AppKit 或 SwiftUI。二进制声明 CLI 最低 macOS 13，GUI 最低 macOS 14，未在这些最低版本或 Intel Mac 上运行。本机无 Linux Swift SDK，Linux 编译与运行未验证。未对真实安装目录做递归计量，未调用可选的当前环境工具做本机对照，未选择历史快照、真实缓存或其他项目做验收。示例验证不能证明真实删除的结果。本机模块未开放真实执行。

代码以 `f203476` 为本轮起点。截图对应 `b1a5f85` 的 SwiftUI 源码。其后的 `52e36e4` 调整 Core 的超限计数，未改变窗口源码和这次真实范围的汇总。`614ff90` 收紧测试隔离，`03e0341` 保存脱敏实拍。工作均在本地重构分支进行，未合并、推送、发布或更新全局命令。
