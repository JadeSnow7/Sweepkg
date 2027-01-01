# SweepPkg 的 Agent 接口

本地重构分支已实现。已发布的 Homebrew `0.4.0` 继续使用旧命令。开发版保留版本字符串，调用前先探测能力。

```sh
swift build -c release --product sweep-pkg
.build/release/sweep-pkg agent capabilities
.build/release/sweep-pkg agent --help
```

`capabilities` 不触发扫描。确认 `kind == "agent_capabilities"`、`schemaVersion == 2`、`interactive == false` 和 `executionAllowed == false` 后，再检查 `documents` 是否包含所需命令。若探测失败，按现有 [CLI 规格](cli.md) 检查旧子命令是否可用。不要把旧版文本诊断当成 JSON，也不要在失败后扩大范围。

## 与桌面默认范围一致的只读调用

先检查 `agent capabilities` 的 `localMetadata`。这是可选的 v2 扩展。旧二进制缺少它时，调用方应说明缺少这一能力，不自动退回更宽的扫描。检查 `commands`、`graphProviders` 和 `graphSkipSizeFlag`，同时确认 `launchesPackageManagers`、`inspectsRunningProcesses` 均为 `false`。

```sh
tool="$PWD/.build/release/sweep-pkg"
root="$PWD/macOS"
"$tool" agent graph --local-metadata --no-size --provider homebrew_formula --provider homebrew_cask --provider npm
"$tool" agent disk --local-metadata --root "$root" --max-depth 5 --top-children 24 --min-percent 0.5
"$tool" agent scan --root "$root"
"$tool" agent estimate --local-metadata --path "$root/Sources"
"$tool" agent plan --local-metadata --root "$root" --volume "$root" --goal-bytes 2000000
```

- `graph` 只读两个标准前缀的 Homebrew 与全局 npm 安装记录，不启动包管理器，不查登记簿。只使用 `--local-metadata` 仍会测量安装目录。加 `--no-size` 与桌面初次读取对齐。不要与环境路径、仅当前环境等选项混用。
- `disk`、`estimate` 和 `plan` 仅读取范围内所需元数据和卷计数。`plan` 不允许再传 `--pid`，因缺少进程证据而返回部分结果是预期行为。检查 `activity_not_queried` 和排除项中的 `activity_unknown`。`scan` 本来就使用显式目录，`verify` 已限定两份文件，这两条命令无需该选项。
- `--local-metadata` 限制数据来源和探针，不替调用者选择安全路径。只传入已授权的具体范围。各命令读取时点独立，比较时检查文件或环境是否变化。见[数据源、结果字段和 GUI 对照](../unification/live-data.md)。

## 明确指定要观察的内容

以下示例中的 `sweep-pkg` 指已通过探测的二进制文件。路径和进程号由调用者按授权范围传入。不要直接运行报告中的命令字符串。

| 调用 | `phase` | `document.kind` | 读什么 |
| --- | --- | --- | --- |
| `agent scan --root "$ROOT"` | `scan` | `project_size` | 一个目录边界内的项目、资源组和共享文件 |
| `agent disk --root "$ROOT" --max-depth 3 --top-children 12 --min-percent 0.5` | `scan` | `disk` | 文件或目录的占用、类别与风险。深度和折叠参数只控制输出，完整测量仍需遍历 |
| `agent graph --provider npm --env-path "$ENV" --only-env-path --no-size` | `scan` | `graph` | 本机安装实例和关系。跳过可选的安装大小测量 |
| `agent estimate --path "$A" --path "$B"` | `estimate` | `reclaim_estimate` | 显式选择的联合估算，重叠路径和共享文件去重 |
| `agent plan --root "$ROOT" --volume "$VOLUME" --goal-bytes 1048576 --protect "$KEEP" --pid "$PID"` | `preview` | `reclaim_plan` | 该卷下候选项、排除依据、重建成本和预计缺口 |
| `agent verify "$BEFORE" "$AFTER"` | `verification` | `reclaim_verification` | 只读两份本地检查点，比较文件、卷和保护项的变化 |

- 显式 `disk --root` 只遍历所选子树，仍可读取所在卷的统计。若上级缓存或项目标记超出边界，会保留可测数据并返回部分报告。旧 `disk PATH` 仍可按原规则检查上级标记和缓存整体，比较两者时要保持观测范围一致。
- 包查询至少指定一个 `--provider`。可重复选择 `homebrew_formula`、`homebrew_cask`、`npm`、`pip`、`gem`、`cargo`、`uv_tool`。不带 `--local-metadata` 时会运行选定的本地查询工具并读取元数据。只使用可信工具及环境，不自动读取登记簿。`--no-registry` 可省略。
- npm 和 pip 的 `--env-path` 默认向发现结果增加环境。仅查指定环境时同时传 `--only-env-path`。`--current-env-only` 单独使用。不能用环境路径约束全局适配器，混用时在启动查询前返回 2。跳过测量与测量失败要分开处理，后者会产生 `package_size_unavailable` 或 `package_size_estimated`。
- `plan` 的 `--root`、`--protect`、`--pid` 可重复。`--preserve-recent-days` 接受非负整数。未启用 `--local-metadata` 且省略 `--pid` 时会检查所有可见进程。限定进程时，证据只覆盖传入的进程，不能据此认定其他进程没有占用。
- `verify` 要求两份常规文件，不能从 stdin（标准输入）接收待执行计划。已有的 `reclaim checkpoint` 是单独的文件写入命令。只有用户已授权记录时才指定输出文件，并在两次记录中使用相同目标和保护范围。旧 `reclaim verify` 单文件模式会做实时复测，`agent verify` 固定使用双文件离线模式。`reclaim checkpoint` 和单文件 `reclaim verify` 的 `--volume-counters-only` 只限制卷工具，不限制对显式保护路径的内容哈希或仓库分支查询。
- 新命令组没有安装、卸载、改链接或清理入口。`--apply`、`agent apply` 和缺少必要范围都返回 2。旧版写命令的独立复核、显式执行和审计规则保持原样。

## 消息与退出码

[JSON Schema](agent-v2.schema.json) 采用 Draft 2020-12。一个消息可以是能力说明、报告或诊断。解析器要容忍新增字段。标准输出至多一份完整的 UTF-8 JSON，允许多行，以换行结尾。标准错误中的 Agent 诊断为单行 JSON。`--json` 可省略。`--help` 和 `--version` 是供人阅读的文本。

**先收集两个输出流和退出码，再解析已有报告。** `resource_report` 含 `tool`、`phase`、`coverage`、按主体和原因排序的 `gaps`、`executionAllowed: false` 和保留 v2 字段的 `document`。时间戳在 `document.generatedAt`。`agent_diagnostic` 含 `schemaVersion`、`code`、`message` 和 `exitCode`。按 `code` 分支，不匹配可变的错误文案。

| 退出码 | 标准错误的 `code` | 标准输出 | 调用方处理 |
| --- | --- | --- | --- |
| 0 | 无 | 能力说明或完整报告 | 仍要检查风险、阻断项和完整性 |
| 0 | `partial` | 部分报告 | 保留可用行，显示 `gaps`，缺失值保持未知 |
| 1 | `partial` | `--strict` 的部分报告 | 保留证据，停止依赖完整数据的后续步骤 |
| 1 | `unavailable` | 含缺口的报告 | 当前范围无可用结果 |
| 1 | `integrity_failed` | 验证报告 | 核查 `integrity`，停止扩大操作 |
| 1 | `report_failed` | 通常为空 | 读取或运行失败，不能推断占用为零 |
| 2 | `invalid_arguments` | 空 | 修正参数、范围或命令 |
| 130 | `cancelled` | 未输出的结果丢弃 | 收到 SIGINT（中断信号），停止此次请求。底层同步系统调用可能先完成 |

`coverage` 只表达取证范围。完整报告仍可能发现被保护的文件发生变化。验证时保护检查不通过优先返回 `integrity_failed`。系统快照或并发写入的提示保留在 `document.warnings` 和 `recommendations`，不单独导致本次观察被标为不完整。对未知退出码、无效 JSON、断管、外部强制终止或不支持的主版本，拒绝继续自动决策。

## Python 调用示例

调用者传入二进制文件与已经授权的根目录。示例只读，显式关闭标准输入，同时捕获两条输出流。使用整数解码字节数和设备编号，避免用浮点数存储大整数。

```python
import json
import subprocess


def observe(binary, root):
    def call(*arguments):
        return subprocess.run(
            [binary, "agent", *arguments], stdin=subprocess.DEVNULL,
            capture_output=True, encoding="utf-8", timeout=120, check=False,
        )

    probe = call("capabilities")
    if probe.returncode or probe.stderr:
        raise RuntimeError("Agent interface unavailable")
    caps = json.loads(probe.stdout)
    if (caps.get("schemaVersion") != 2 or caps.get("kind") != "agent_capabilities"
            or caps.get("documents", {}).get("scan") != "project_size"
            or caps.get("interactive") is not False or caps.get("executionAllowed") is not False):
        raise ValueError("Unsupported contract")

    result = call("scan", "--root", root, "--strict")
    issue = json.loads(result.stderr) if result.stderr else None
    report = json.loads(result.stdout) if result.stdout else None
    if issue is not None and (issue.get("kind") != "agent_diagnostic"
                              or issue.get("schemaVersion") != 2
                              or issue.get("exitCode") != result.returncode):
        raise ValueError("Invalid diagnostic")
    if report is None:
        raise RuntimeError(issue or result.returncode)
    if (report.get("schemaVersion") != 2 or report.get("kind") != "resource_report"
            or report.get("phase") != "scan" or report.get("executionAllowed") is not False
            or report["document"].get("kind") != "project_size"
            or report["document"].get("schemaVersion") != 2):
        raise ValueError("Invalid scan report")
    if result.returncode or issue or report["coverage"] != "complete":
        return {"status": "review", "issue": issue, "report": report}
    return {"status": "complete", "resources": report["document"]["resources"]}
```

## 对齐资源和复核结果

- `host:path:…` 对应本次观测的绝对路径。`disk.root` 及其子节点使用 `id`。资源组、计划项、估算目标、检查点目标和验证变化行使用 `resourceID`。同名路径被替换后位置键可能不变。主机之间应另带主机上下文。
- `host:group:…` 区分同一路径在项目、工作树、类别和来源上的多个资源组。`host:fold:…` 是折叠的“其他”区，借用父路径供旧客户端显示，不能作为操作对象。路径键和分组键使用带字节长度的 UTF-8 字段，通过 SHA-256 取前 16 字节，输出 32 位小写十六进制。旧计划项的 `id` 仍为路径。
- 包节点按 `instanceId` 和环境区分，不能以显示名合并。`depends_on` 从使用方指向依赖项。`duplicate_of` 表示重复实例。`runtime_provides` 由包指向环境分组。未测的 `ownBytes` 会省略，不能用零替代。
- 完整计划才有 `observationID`。复核时根据本次授权重新请求同一范围，比较范围、选择、保护情况和目录元数据对应的标识。缺失时按不完整处理，变化时重新审阅。未变化只表明两次观测相符。它不包含文件内容校验，也不能消除复核后的竞态。
- `pathBytes` 可重复计入共享路径。`footprintBytes` 表示去重后的占用。`estimatedImmediateReclaimBytes` 是可能缺失的联合估算，`footprintReducedBytes` 是两次记录中占用的减少量。实际卷可用量变化看 `volumeDeltas[].availableDeltaBytes`，可为负数。不可把三者相加，也不能从执行回执推断卷空闲量。

测试入口为 [agent_smoke.py](../../Tests/Integration/agent_smoke.py)，重放及平台状态见[验收记录](../acceptance/unification.md)。
