# SweepPkg 统一分支验收记录，S0 至 S3

2026-12-29 · 本机 macOS 26.7.3（25G342），arm64，Apple Swift 6.4.4，Swift 6 语言模式。只使用已安装的 Xcode、SwiftPM 缓存、Python、Node 和 Ajv。根包的产品依赖与锁文件未改动。

**本阶段结论**　独立 CLI、共享 Core、无界面展示层及其合成等价性验证通过。用户随后[确认 A](../unification/gui-review.md)。新 App 的构建、启动、交互和后续回归见[桌面版验收](macos-workspace.md)。Linux 此次只完成条件语法解析。

## 测试基线

- 宿主起点 `fc32761a31484e0d85b503097b80e40d4b569a6e`。基线 XCTest 为 34 + 151 项，Swift Testing 为 255 + 1 项，共 441 项通过。
- 实现与测试提交 `3989dd78c424113a453fcb9a77655c58dd92d513`。XCTest 为 36 + 157 项，Swift Testing 为 265 + 6 项，共 **464 项通过，零失败**。正式 CLI 构建和测试均启用警告视为错误。后续文档提交只更新说明和记录。
- 本次本地 Release 产物 `.build/release/sweep-pkg` 的 SHA-256 为 `5d3b68b4b1de54175c51c580e5ef7ca861e8a8f7b180dfae39f122301fcf1a92`。它只标识这次构建，与已发布的压缩包分别核对。
- 两个旧工作目录、HEAD、工作树状态和 9 个未跟踪文件的摘要与[资产审计](../unification/assets.md)一致。保留原有的 7 个已修改文件。没有发布、推送、合并、打标签或改写 Homebrew。
- 所有空间变化案例都在本次测试创建的临时路径完成。项目标记、包管理器、图数据、检查点和受控子进程使用测试数据。卷诊断可反映测试所在文件系统的即时统计。测试没有对用户项目或缓存执行清理。

## 核验内容

| 验收项 | 观察和结果 |
| --- | --- |
| 独立构建 | 在新的 SwiftPM 构建目录中只放入已缓存的 swift-argument-parser Git 仓库，限制 Git 使用本地文件协议。只构建 `sweep-pkg` 成功，未生成 `SweepPkgPresentation.swiftmodule`。`otool -L` 无 AppKit、SwiftUI、Cocoa 或展示层的直接链接 |
| 构建依赖 | `swift package describe --type json` 显示 CLI 和展示层各自仅引用 Core 这个本包目标，CLI 另依赖外部 ArgumentParser。Core 没有本包目标依赖。展示层可单独编译。文档中的外部 Swift 示例已用 macOS 13 目标做类型检查 |
| 旧版入口 | 将候选二进制单独复制到一次性目录，关闭 stdin（标准输入）。与 `/opt/homebrew/bin/sweep-pkg` 的 0.4.0 对照，全部 25 个旧一级命令仍可显示帮助。项目大小、磁盘、图、估算、计划五组既有字段和顺序匹配。旧版和新版均能读取对方的合成包快照和回收检查点 |
| 资源与保护 | 对比真实 CLI 输出和 Swift 展示层，包括中文路径、硬链接、折叠节点、按项目归类、软链接跳过、保护文件、未解析保护、同名替换与部分报告。显式扫描缓存子树不会列举兄弟目录或把上级缓存当作已核验 |
| 图与容量 | 比对实际模拟 npm 安装的节点、依赖方向、簇和测量大小。验证跨环境同名实例、重复边、运行时边和缺少大小的状态。`--no-size` 与请求测量失败分别处理 |
| 计划与观测 | 重排根目录不会改变复核标识。新增硬链接、相同长度的文件替换、元数据分块末尾的时间变化和保护变更会被发现。证据不足时没有复核标识。项目及工作树保护与独立子目录建议分别验证 |
| 执行与验证 | 在一次性目录中记录前后检查点，删除合成文件后恢复，再用两个检查点离线比较。结果与检查点一致。保护项变更保留报告并返回 `integrity_failed`。验证单独展示占用减少和卷可用量变化，没有把估算当成实测 |
| 取消 | 修复前一次已发出 SIGINT 的慢查询仍等待 8.07 秒。最终隔离测试在 0.543 秒内完成，确认直系查询进程已退出。独立 Release 入口在 5 秒门限内返回 130，标准输出为空，标准错误为一份 `cancelled` 诊断。取消与后发请求都能拦截迟到的旧结果。写操作的等待策略保持原样 |
| JSON | 通过真实入口采样，覆盖六种报告、能力说明和六种诊断。Ajv 8 以严格模式编译 Draft 2020-12 Schema。此次 26 份原始样例通过，65 份错误变体被拒绝。分支接受额外字段。系统卷是否有快照等因素会影响附带的诊断和样例总数 |
| 设计材料 | 3 页 PDF 包含旧视图的 5 张合成示例截图，原星图用 50 个节点、48 条关系。只编译了取图所需的旧视图和临时预览入口。截图没有替换旧 App，也没有拍摄桌面其他窗口 |

## 复现

从本工作树根目录运行。`--disable-automatic-resolution` 使用现有锁定版本，本机缓存必须已具备对应依赖。旧版互读的 `--baseline` 可选。将 `--samples` 指向新建目录，测试不会覆盖旧样本。示例用 `mktemp` 创建外层目录。

```sh
swift test --disable-automatic-resolution -j 4 -Xswiftc -warnings-as-errors
swift build --disable-automatic-resolution --target SweepPkgPresentation -j 4 -Xswiftc -warnings-as-errors
swift build --disable-automatic-resolution --product sweep-pkg -c release -j 4 -Xswiftc -warnings-as-errors
Tests/Integration/smoke.sh .build/release/sweep-pkg
.build/release/sweep-pkg agent capabilities
sample_dir=$(mktemp -d)
python3 -I -S Tests/Integration/agent_smoke.py .build/release/sweep-pkg \
  --baseline /opt/homebrew/bin/sweep-pkg --samples "$sample_dir/reports"
node Tests/Integration/validate-agent-schema.cjs "$sample_dir/reports"
```

最后一步使用已有 Ajv 8。若 Node 默认搜索路径中没有 Ajv，本机运行时将 `NODE_PATH` 设为现有的 `/opt/homebrew/lib/node_modules/expo-cli/node_modules`。它只服务于可选的契约校验，Swift 包和默认冒烟测试均不依赖 Node。仓库原有的 macOS 和 Linux CI 已调用 `Tests/Integration/smoke.sh`，新增的 Python 测试随该脚本运行。

本地原始日志位于本工作树忽略的 `.build/` 中。基线为 `baseline-test.log`。最终实现对应 `unification-verified-tests.log`、`unification-verified-build.log`、`unification-verified-smoke.log`、`unification-verified-compat.log`、`unification-verified-schema.log` 和 `unification-verified-linkage.log`。独立构建见 `final-standalone-build.log`。最后一次帮助文案更新后，在同一独立构建目录复核的记录为 `final-standalone-recheck.log`、`final-standalone-compat-recheck.log`。这些日志不会随 Git 提交分发。

## 仍需验证的部分

**Linux x86_64**　`swift sdk list` 未发现本机安装的 Swift SDK。目标类型检查报告缺少该目标的标准库。OrbStack 处于停止状态，没有运行中的可用 Linux 构建环境。没有启动服务、虚拟机或下载镜像。以下命令完成 196 个 Swift 文件的目标语法解析，类型检查未能加载 Linux 标准库，未完成链接或运行测试。

```sh
find Sources Tests -name '*.swift' -print0 |
  xargs -0 swiftc -frontend -parse -target x86_64-unknown-linux-gnu -swift-version 6
```

既有 [main 的 Linux CI](https://github.com/JadeSnow7/SweepPkg/actions/runs/52531927163/job/162527321401) 与[另一次 Linux CI](https://github.com/JadeSnow7/SweepPkg/actions/runs/52524740443/job/162502838752) 都在 5000 个合成文件的任务测试中遇到 15 秒受控进程计时导致的退出码 91。两次用时约 20.47 秒和 17.78 秒。`e87d245` 将该子进程绑定到测试输入管道的生命周期，并增加存活断言。macOS 上该回归通过，修复后的 Linux 结果仍待核验。[已发布的 Linux 构建](https://github.com/JadeSnow7/SweepPkg/actions/runs/52525638844/job/162515785795)与本分支使用不同提交。

**macOS GUI**　S3 的 PDF 记录了旧组件。后续 [A 方案桌面版](../unification/macos.md)的证据单独记录。

## 本地提交索引

| 提交 | 变更 |
| --- | --- |
| `2074656` | 旧资产、版本、许可证与两种原界面截图方案 |
| `1badbff` | 共享身份、观测阶段、依赖图与覆盖率 |
| `e87d245` | Linux 大样本任务进程测试的生命周期 |
| `8bb5560` | Agent 入口、诊断与退出码 |
| `ed66db4` | 无界面展示层与跨端等价性 |
| `ad345fa` | 可取消的只读工具查询和扫描 |
| `e248612` | 计划复核和同名替换检测 |
| `3a1cc82` | 显式包查询预检，分离验证发现与观测缺口 |
| `d33c621` | 贯通估算、检查点和复测的位置键 |
| `0025dc7` | Agent 接口、机器契约与发布文件测试 |
| `391c65d` | 显式磁盘扫描边界 |
| `3989dd7` | 范围帮助和独立进程中断校验 |
