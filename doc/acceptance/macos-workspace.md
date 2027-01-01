# SweepPkg 三栏工作区验收

2026-12-29 UTC。独立工作树 `SweepPkg-unified`，分支 `refactor/unify-core-cli-macos`。环境为 macOS 26.7.3（25G342）、Apple Silicon、Xcode 自带 Apple Swift 6.4.4。对照[用户选择的 A 方案](../unification/gui-review.md)。操作步骤见[桌面指南](../unification/macos.md)。

本文保留首次交付时的示例窗口与数据。当前开发版默认载入本机安装记录，见[最新实测与窗口截图](live-data.md)。

## 结果

| 检查 | 观察 |
| --- | --- |
| 独立 CLI | `swift build --product sweep-pkg -c release` 通过。版本仍为 0.4.0。动态依赖没有 SwiftUI、AppKit 或 Cocoa。根包的清单、锁文件、CLI 源码、Agent v2 Schema 和 Homebrew 配方相对 `041b223` 无改动 |
| Core 和 CLI 回归 | 465 项通过。XCTest 36 + 157，Swift Testing 266 + 6。集成冒烟通过。与已安装版比较 25 个旧命令帮助、5 种报告及两种文件互读。6 类 Agent 报告在内的 26 份样例通过，65 份错误变体均被拒绝 |
| macOS 单独构建 | 新构建目录只预置本机已有的 swift-argument-parser Git 缓存，限制 Git 使用本地文件协议。生成 Core、Presentation 和 SweepPkgMac 模块，没有构建 SweepPkgCLI 或 ArgumentParser 模块。开发包 `codesign --verify --strict` 通过，发布配置不含自动窗口测试入口。`otool` 显示最低系统为 14.0，链接的 SDK 为 27.3 |
| macOS 自动测试 | 以警告为错误。调试与发布配置各通过 16 项，两个跨进程 CLI 对照用例均实际执行 |
| 正常启动 | 从开发包路径以 `open -n` 启动，按开发标识和完整路径核对进程。活动窗口为 1220 × 750 点。最后还通过 `open -gn` 确认最终签名产物创建了窗口。两次验收后仅请求本次启动的进程退出，查验同一路径进程已结束 |
| 可视化 | 以不同尺寸核对矩形面积与物理字节比例、非重叠与排序。星图验证方向、端点、环境分组、未知值和筛选。两个环境分别有 74 个和 1 个实例时，75 个实例均可见。175 个实例、11 个环境时标明节选，选中项保留，完整报告不变 |

## 本地提交与产物

| 提交 | 内容 |
| --- | --- |
| `041b223` | 完成 S0 至 S3 的基线，保留旧命令、Schema 和 Homebrew 路径 |
| `98b6867` | 让 Core 用同一验证器核对两份内存检查点 |
| `2951b77`、`75d9753` | 本机只读、临时示例、新窗口、磁盘分块和软件包星图 |
| `6596d93`、`855581a`、`88f94e6` | 来源隔离、未知值、根目录、长路径、星图分组、运行时箭头与窗口样式 |
| `f02a552`、`dbd0643` | 在合成目录和两套 npm 环境内与独立 CLI 逐字段对照 |
| `0969518`、`4673811`、`80886ea` | 原生控件、测试进程内的鼠标事件和复测证据 |

本次本机二进制的 SHA-256 只用于识别这次验收。开发包用临时签名。

- `.build/apps/release/SweepPkg.app/Contents/MacOS/SweepPkg` 为 `a21a08a7253f8567882ad1af538011aac3374699571b51bb13f16133d9249001`。
- `.build/release/sweep-pkg` 为 `b9d369a2aec035eff66434d7a4013abe94eaf555c6eac6b9b4509b323c450273`。

## 窗口和实际操作

[12 页实测 PDF](SweepPkg-macOS.pdf) · [概览](macos/overview.png) · [开发空间](macos/space.png) · [软件包星图](macos/galaxy.png) · [空间复测](macos/measured.png)

第 1 页是正常启动的开发包，其余 11 页从 19 张示例测试窗口实拍中选择。图像仅含合成数据，未拍摄桌面或其他应用。保留的 4 张 PNG 与源截图逐字节一致。截图后对星图橙色箭头的曲线做了小幅调整，使它与邻近的节点分开。布局和关系保持不变。

测试包独立编译相同 SwiftUI 源文件，另加 `SWEEPPKG_WINDOW_TEST` 和 [WindowTest.swift](../../macOS/Tests/Window/WindowTest.swift)。标识为 `com.jadesnow7.sweeppkg.windowcheck`，窗口中只使用临时生成的 `Orchid` 示例。正常开发包和 CLI 均不链接这个测试入口。

- 在 AppKit 的实际侧栏、表格和分段控件上验证概览、开发空间、软件包切换，读取右侧检查器的文字值。关闭部分数据和来源面板后仍为示例，没有发起主机软件包查询。
- 切换目录和列表，确认 `Resources` 为已保护。1040 × 650 点深色窗口显示三层长路径，当前面包屑右端超出可视区 0 点。
- 搜索 `vite`，选择 Studio 实例后切换到依赖和星图。检查器仍指向 Studio。清空搜索后保留同一 ID。选中 `node` 可看到所服务的两个环境。未测得 `Orchid Tools` 占用时检查器显示“未知”。
- `--pointer` 向当前测试进程自己的前台窗口发送 AppKit 鼠标事件。单击 `.pytest_cache` 只选中，双击 `.build` 进入目录，点击面包屑返回 `Orchid`。这项检查使用进程内生成的事件，未接入实体鼠标。
- `--buttons` 实际触发了 16 次原生控件操作，包括打开和关闭提示、关闭来源、查看内容、返回、清空搜索、选择星图节点，以及从预览到复测的全部按钮。清理面板依次展示预览、单文件确认、执行回执和独立复测。第一次取消后目标仍在。重新确认后仅移除测试进程创建的 `.pytest_cache/test-index.bin`。计划目标为 2,000,000 字节，单项估算为 3,145,728 字节。概览显示的 8 MB 统计整个项目的低风险部分，范围不同。两次独立复测均显示文件占用减少 3,145,728 字节。1 个源码保护项校验通过。示例卷的可用空间变化为未知。
- 另外用合成夹具验证读取取消、重复确认、未确认调用、同名替换、软链接、硬链接、新增文件、保护文件变化、清理范围和文件身份。额外添加的文件不会被示例的释放逻辑递归移除。真实文件夹来源即使指向示例目录也不具备执行入口。

## 同一数据的 CLI 对照

[CLIParityTests.swift](../../macOS/Tests/SweepPkgMacTests/CLIParityTests.swift) 直接调用根包生成的 `.build/release/sweep-pkg`。检查版本、执行禁用标志、标准输出文档与标准错误诊断。没有这个二进制时两项对照会跳过。要复现跨端对照，先构建 CLI。

1. `agent scan` 对照原始资源、汇总、覆盖率、共享文件和空间计量。`agent disk` 对照完整显示树、汇总和类别。按相同卷信息与显式进程范围比较 `agent plan` 的范围、计划、覆盖率、阻挡原因及汇总。独立示例使用虚拟卷，单独核对候选资源和保护根目录。
2. 在示例的 Web 和 Studio 环境内准备一次性的 npm 查询工具，只返回这两套元数据。通过 `agent graph --provider npm --only-env-path` 加两个显式路径，与桌面投影逐字段比较节点、边、环境、环境连接和汇总。2 个 npm 环境包含 14 个实例、3 组重复安装。再核对安装路径、依赖关系、重复关系、自身与含依赖占用，以及图形的端点。单独查询 npm 不具备 Homebrew 运行时证据。合成完整图补充了 Homebrew 和 Cask，共 20 个实例、4 个环境、2 条运行时关系。

## 独立复审

第一轮发现来源切换会触发另一侧刷新、未知与零的显示、项目根目录误选、缺少两个包来源、绘图时重复计算邻接关系。修正后复审确认五项已解决。复审还指出长路径会遮住当前位置，已补充窄窗口测试并修正滚动位置。

后续复审还发现，如果第二次复测未实际完成，旧结果也可能满足“数值相同”。现在复测窗口检查要求同一执行前基线、不同观测时间、无错误和相同保护结果。按钮验收中基线为 18:03:18 UTC，两次观测分别为 18:03:19 和 18:03:21 UTC。默认窗口检查也独立复核了相同条件。新增的回归测试先取消复测，再从回执重试。它还在临时目标路径创建一个 64 KiB 的替代文件，确认重新测量时能看到新占用并保留该文件。最终独立复审覆盖 `88f94e6..80886ea`，确认误报已消除，按钮验收只作用于自身示例窗口，未发现新的阻断问题。

## 复现命令

从工作树根目录运行。此处使用已有工具和本机 SwiftPM 缓存。`GIT_ALLOW_PROTOCOL=file` 只允许 Git 通过本地文件协议取得依赖。

```sh
export GIT_ALLOW_PROTOCOL=file
swift test --disable-automatic-resolution -j 4 -Xswiftc -warnings-as-errors
swift build --product sweep-pkg -c release --disable-automatic-resolution -j 4 -Xswiftc -warnings-as-errors
Tests/Integration/smoke.sh .build/release/sweep-pkg
swift test --package-path macOS --scratch-path .build/macOS --disable-automatic-resolution -j 4 -Xswiftc -warnings-as-errors
swift test --package-path macOS --scratch-path .build/macOS --disable-automatic-resolution -j 4 -Xswiftc -warnings-as-errors -c release
macOS/build-app.sh release
codesign --verify --strict .build/apps/release/SweepPkg.app
open .build/apps/release/SweepPkg.app
```

独立的窗口检查只用测试包。脚本会输出本次专用的构建目录。下列命令分别执行，记录中的 PASS 数包含各自末尾的完成标记，不能相加当作不同的测试用例。

| 模式 | 观测记录 |
| --- | --- |
| 默认 | 31 行 PASS。通过 AppKit 侧栏、表格和分段控件操作真实窗口，其他流程调用窗口模型。无需屏幕录制或辅助功能权限 |
| `--buttons` | 49 行 PASS。仅在已有辅助功能访问权时初始化测试进程自己的控件树，通过按钮标识或文字逐个触发。没有系统级输入、授权弹窗或外部应用操作 |
| `--pointer` | 33 行 PASS。在桌面可用且本测试窗口为前台时验证原生鼠标手势，其他路径同默认检查 |
| `--capture` | 49 行 PASS，其中 19 张实拍。在已有截屏权限且桌面可用时，按本进程示例窗口的编号取图 |

鼠标和截屏的记录来自桌面可用时的较早轮次。补充原生按钮与新观测检查后重新跑了默认和按钮两种模式。

```sh
macOS/test-window.sh
macOS/test-window.sh --buttons
macOS/test-window.sh --capture
macOS/test-window.sh --pointer
```

本地日志在忽略的 `.build/` 目录。主要文件包括 `desktop-root-all.log`、`desktop-compat.log`、`desktop-agent-schema.log`、`mac-cli-release-smoke.log`、`mac-isolated.log`、`mac-shipping-debug.log`、`mac-shipping-release.log`、`window-style.log`、`mac-acceptance-default.log`、`mac-acceptance-buttons.log`、`window-live.F9VLjz/pointer.log`、`mac-evidence/launch-release.log` 和 `mac-evidence/launch-final.log`。旧版互读与 Schema 测试命令见[根包验收](unification.md)。

## 边界

- macOS 14 是新应用的部署下限，CLI 仍为 macOS 13。实际构建和运行仅在本机 Apple Silicon 上验证。未在较早 macOS 或 Intel Mac 上复测。没有调用真实项目清理、真实包管理器操作或读取历史扫描记录。
- Linux x86_64 未实际构建或执行。已做目标语法解析，提示缺少 libc。本机无可用 Swift Linux SDK 或正在运行的 Linux 环境，未安装工具、启动虚拟机或下载镜像。
- 原 `SweepPkg` 的 main 仍为 `fc32761` 且干净。原 `SwiftSweep` 保留 `ab62275`、7 处已跟踪改动和 9 份未跟踪草稿，9 份草稿的摘要前缀均与[原始审计](../unification/assets.md)一致。已安装的 Homebrew 版本仍为 0.4.0。没有发布、推送或合并。
