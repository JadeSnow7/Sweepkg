# 规格：JSON 输出与快照文件

- 状态　包含 v0.4.0 的只读目标扩展，平台覆盖见[验收记录](../acceptance/v0.4.0.md)。
- 适用阶段：M1 + M2（`schemaVersion: 2`，向后兼容读取 `schemaVersion: 1` 快照）；M4 起作为对 Atomium 的接口约定
- 当前 `schemaVersion`：2

这份规格是 Agent 读取 SweepPkg 结果的依据，字段改动需要遵守下面的版本规则。

## 通用约定

- 字段名使用 camelCase（小驼峰，如 `displayName`）。
- 时间使用 ISO 8601 格式的 UTC 时间，如 `2026-12-10T08:00:00Z`。
- 时长使用毫秒整数，字段名以 `Ms` 结尾。
- 可选字段没有值时直接省略，不输出 `null`。
- 数组顺序固定，同样的输入每次得到同样的输出。

## 开发分支的 v2 扩展

`sweep-pkg agent` 使用 [Agent 接口](agent-cli.md) 和 [JSON Schema](agent-v2.schema.json)。`agent_capabilities` 描述能力，`resource_report` 封装一份原类型文档，`agent_diagnostic` 写到标准错误。能力和诊断不包含生成时间。报告的生成时间在 `document.generatedAt`。以下公共外层说明适用于原业务文档。

旧命令的顶层 `kind` 与退出码不变。磁盘节点新增 `id`。项目资源组新增 `id` 和 `resourceID`。回收计划项、估算目标、检查点目标、复测变化行新增 `resourceID`。只在完整回收计划中附加 `observationID`，用于比较两次独立复核。旧检查点不要求这些键，读取时按目标路径重新计算。v1/v2 快照与 `target_snapshot` 保持各自的读取约定。

## 公共外层

原业务文档的公共字段如下。

```json
{
  "schemaVersion": 2,
  "kind": "list",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" }
}
```

| 字段 | 说明 |
| --- | --- |
| `schemaVersion` | 结构版本号，整数（当前为 `2`） |
| `kind` | 文档类型：`providers`、`list`、`list_summary`、`search`、`snapshot`、`snapshot_saved`、`diff`、`deps`、`duplicates`、`doctor`、`size`（分析类文档详见 [analysis.md](analysis.md)）、`graph`、`memory`、`worktrees`、`artifacts`、`caches`、`disk`、`reclaim`（详见 [v0.2.0.md](v0.2.0.md)）、`reclaim_estimate`、`reclaim_checkpoint`、`reclaim_checkpoint_saved`、`reclaim_verification`（详见[清理可靠性规格](cleanup-reliability-p0.md)）、`env_list`、`env_mutation`、`link_check`、`operation_plan`、`operation_receipt`、`manifest`、`manifest_exported`、`manifest_check`（`v0.3.0` 新增文档详见 [v0.3.0.md](v0.3.0.md)） |
| `generatedAt` | 生成时间 |
| `tool` | 生成它的程序名和版本 |

## 本机项目和资源报告

见[统一字段与退出约定](agent-resource-management.md#31-机器可读结果)。`scope` 表示请求范围，`coverage` 与 `gaps` 表示采集情况，`summary` 按完整结果统计。`findings[].evidenceRefs` 只引用本报告的 `evidence[].id`。加 `--summary` 可省略明细，保留缺口和下一步查询方法。

| `kind` | 结果 |
| --- | --- |
| `project_inspect` | `projectState` 区分识别状态。完整模式的 `projects` 给出根、生态和可追溯的标记。`--include` 时另见[项目总览](#项目总览)。 |
| `project_list` | `projects` 按项目根排序。同名子项目分别列出。`repositoryRoot` 表示已核实的共同仓库，`worktreeRoot` 表示具体工作树。 |
| `project_doctor` | `summary.readiness` 按 `blocked`、`unknown`、`checks_passed` 取值。完整采集也可能有必要命令缺失。 |
| `project_why` | `tools[].searchPath` 保留搜索顺序，无候选的位置用占位符代替。`candidates` 区分断链、不可执行、选中和遮蔽。`selectedPath` 表示这次调用的选择，解释器未执行。 |
| `system_port` | `bindings` 给出协议、地址、端口、状态和进程号。用 `processes` 核对启动时间，用 `scope.visibility` 核对可见范围。无可见绑定不能保证稍后可用。 |
| `system_activity` | `processes[].ownership` 区分 `exclusive`、`shared`、`unattributed`。共享进程只计一次。用 `evidenceRefs` 和 `resourceReferences` 检查归属依据及资源引用。`rssBytes` 含共享内存，不能按进程求和作为独占量。连续采样的 `sampling` 给出起止时间，`successfulSamples` 只数完整采集的样本。`samples` 保留每次读数和缺口，`intervals` 给出同一身份在相邻样本间的变化。跨次查询证据用 `observedAt` 标明实际观察时间。摘要保留窗口和覆盖，省略这两组明细。 |
| `project_impact` | 用 `instanceId`、环境和目标核对安装身份。`dependents` 列出直接与传递依赖方，`affectedProjects` 给出声明到实例的依赖路径。`requirements` 列明本地要求的满足状态，`processes` 只列观察到引用该实例资源的进程。`previews` 只供审查。范围外的使用者未知，缺口不能解释为可安全移除。 |
| `project_size` | `scanRoot` 是实际测量起点。`resources` 按项目、工作树和来源归类，`sharedFiles[].sources` 保留同一文件的多处入口。`spaceAccounting.pathBytes` 按目录项累计，`footprintBytes` 按设备与文件编号去重。只有 `measurementComplete` 为真时才提供 `stableFootprintBytes`。仍被引用、条件可释放和未决字节沿用 P2 口径，均不能当作实测净增。 |
| `reclaim_plan` | `executionAllowed` 始终为 `false`。`plans` 保留所选数、排除数、重建代价和目标卷的联合估算。完整结果用 `selected`、`excluded` 列出对象与依据。`estimated_met` 只表示预计达标，`shortfall` 时读取 `shortfallBytes`，`unknown` 时不推算收益和缺口。`unavailable` 时没有可用方案。 |
| `task_baseline` | 绑定任务、目标、项目和工作树身份、采集范围与时间。`--summary` 仅精简终端输出，`--out` 仍保存完整记录。 |
| `task_inspection` | 同一基线可重复查看。按稳定且同范围的去重占用计算有符号增长，缺少可比读数时不推断预算状态。 |
| `task_report` | `changes` 记录前后值、来源和归属。只有能独立核实的具体操作结果才可标为 `confirmed`。`observed_during_task` 表示在任务期间观察到，`unattributed` 表示无法归属。 |

### 项目总览

未传 `--include` 时，`project_inspect` 只做项目识别，不输出 `sections`。传入时，`sections` 只含点名的分项。每项保留独立命令的 `kind`、`scope`、`generatedAt`、`coverage`、`gaps`、`summary` 和 `nextQuery`。各项分别采集，时间可能不同。

- `environment` 对应 `project_doctor`，`activity` 对应 `system_activity` 的单次采样，`space` 对应 `project_size`。活动归属按识别出的项目根判断。未指定 `--pid` 时，可见范围仍为全部可见进程。
- 完整报告将证据集中到顶层 `evidence`。编号带 `project:`、`environment:`、`activity:` 或 `space:` 前缀。所有层级的 `evidenceRefs` 都在这里查找。汇总按对象、问题代码和严重程度合并同一问题，保留各来源的引用。
- 项目本身不可查询时，总体为 `unavailable`，不采集进程或内存。项目可查但某项采集不完整时，总体为 `partial`。有阻塞时 `summary.readiness` 为 `blocked`，没有阻塞但有缺口时为 `unknown`，其余沿用环境结论。未查环境时，不会仅凭识别和空间结果判定检查通过。
- `--summary` 同时精简顶层和分项，省略证据与对象明细，保留阻塞代码、缺口、统计和复查参数。顶层 `nextQuery` 保留完整的分项选择和进程范围。

### 任务证据

`hostIdentity` 只保存本机身份的摘要。macOS 基于主机标识，Linux 基于本次系统启动标识。Linux 重启后不能用旧基线确认同一目标。

`baseline` 和 `current` 是同一范围的两次观察。通过 `items[].id` 核对对象，通过 `observedAt`、`identities` 和 `gaps` 判断采集是否可比。`environmentIdentities` 单独记录环境目录，`fileGaps` 列出无法核实的文件范围。项目或工作树身份改变时检查 `comparability: "incomparable"`，不能把未观察到的对象当成已移除。快照对还须核对目标、环境和采集状态。仅快照不可比时，其余项目观察仍可使用。

`budget.growthBytes` 是同范围已占用字节的差值。未设置预算时 `status` 为 `not_requested`。设置后按 `within`、`reached`、`exceeded`、`unknown` 区分尚有余量、刚好达到、已经超出和无法判定。

可信控制端需要独立保存基线和回执。对每次成功操作，用一份 JSON 文件记录下列字段，再由控制端独立保存该文件原始字节的 SHA-256 摘要。基线内的 `integritySHA256` 用来发现记录损坏，无法单独证明来源。

| 回执字段 | 对应证据 |
| --- | --- |
| `schemaVersion`、`kind` | 固定为 `2` 和 `task_controller_receipt` |
| `taskID`、`target`、`baselineSHA256` | 基线任务标识、`host`、完整基线文件原始字节的 SHA-256 摘要 |
| `observedAt`、`result` | 基线和当前观察之间的 UTC 时间、`succeeded` |
| `changeID` | 与 `changes[].id` 对应的具体对象，不能用空间汇总或整个进程代替 |
| `operation` | 文件用 `create`、`modify`、`remove`，监听服务用 `start_service`、`stop_service`，包用 `install`、`uninstall` |
| `beforeFingerprint`、`afterFingerprint` | 与变化两侧的 `fingerprint` 分别一致。新增时省略前值，移除时省略后值 |

对象指纹是 `id`、`source`、`value` 用换行符 `\n` 连接后，按 UTF-8 编码计算的 SHA-256 小写十六进制值。文件对象的 `value` 记录文件身份、占用和时间等元数据，不包含文件正文。控制端应根据自身实际操作记录这些证据。

`--receipt-sha256` 接收控制端预存的 64 位十六进制摘要。普通操作回执缺少任务与基线绑定，不能确认归属。一个匹配回执只确认具体变化，不能由此推断整个目录或共享服务由任务独占。

## `providers`

```json
{
  "schemaVersion": 2,
  "kind": "providers",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "providers": [
    {
      "id": "homebrew_formula",
      "displayName": "Homebrew Formulae",
      "available": true,
      "executablePath": "/opt/homebrew/bin/brew"
    },
    { "id": "cargo", "displayName": "Cargo (Rust)", "available": true, "executablePath": "/Users/me/.cargo/bin/cargo" },
    { "id": "uv_tool", "displayName": "uv Tools", "available": false }
  ]
}
```

## `list`

```json
{
  "schemaVersion": 2,
  "kind": "list",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "providers": [
    {
      "id": "pip",
      "displayName": "pip (Python)",
      "status": "ok",
      "complete": true,
      "executablePath": "/opt/homebrew/bin/python3",
      "scanDurationMs": 320,
      "environments": [
        {
          "id": "homebrew:1a2b3c4d",
          "label": "homebrew",
          "kind": "homebrew",
          "executablePath": "/opt/homebrew/bin/python3",
          "rootPath": "/opt/homebrew",
          "status": "ok",
          "complete": true,
          "scanDurationMs": 140
        },
        {
          "id": "venv:9e8f7a6b",
          "label": "venv (projA/.venv)",
          "kind": "venv",
          "executablePath": "/Users/me/projA/.venv/bin/python3",
          "rootPath": "/Users/me/projA/.venv",
          "status": "ok",
          "complete": true,
          "scanDurationMs": 180
        }
      ],
      "packages": [
        {
          "name": "numpy",
          "version": "2.1.0",
          "installPath": "/Users/me/projA/.venv/lib/python3.12/site-packages",
          "environmentId": "venv:9e8f7a6b",
          "fingerprint": "a1b2c3d4e5f60718",
          "instanceId": "pip::::numpy::2.1.0#a1b2c3d4e5f60718"
        }
      ]
    },
    {
      "id": "gem",
      "displayName": "Ruby Gems",
      "status": "notInstalled",
      "complete": true,
      "scanDurationMs": 0,
      "environments": [],
      "packages": []
    }
  ]
}
```

### 适配器结果字段

| 字段 | 必有 | 说明 |
| --- | --- | --- |
| `id` | 是 | 适配器 id |
| `displayName` | 是 | 显示名 |
| `status` | 是 | `ok`：至少一个环境扫描成功；`notInstalled`：找不到任何工具；`failed`：全部已发现环境均扫描失败 |
| `complete` | 是 | 结果是否完整。全部已发现环境均为 `ok` 且 `complete = true` 时为 `true` |
| `error` | 否 | `status` 为 `failed` 时的错误信息 |
| `warning` | 否 | 非致命问题（如部分环境失败、npm 退出码非 0 但输出完整） |
| `executablePath` | 否 | 主工具路径。找不到工具时省略 |
| `scanDurationMs` | 是 | 扫描总耗时 |
| `environments` | 否（v2 输出，v1 缺失） | 按环境拆分的扫描状态数组；`notInstalled` 时为空数组 |
| `packages` | 是 | 包列表，聚合所有 `status == ok` 环境的包并按固定顺序排序 |

### 环境结果字段（`environments[]`）

| 字段 | 必有 | 说明 |
| --- | --- | --- |
| `id` | 是 | 稳定环境标识，如 `venv:9e8f7a6b`、`homebrew:1a2b3c4d` |
| `label` | 是 | 可读短标签，如 `venv (projA/.venv)`、`nvm v22.11.0` |
| `kind` | 是 | 环境类型：`system`、`homebrew`、`venv`、`pyenv`、`uv`、`conda`、`mise`、`asdf`、`nvm`、`fnm`、`volta`、`custom`、`default` |
| `executablePath` | 是 | 该环境实际调用的工具路径 |
| `rootPath` | 否 | 该环境的根目录绝对路径 |
| `status` | 是 | `ok` 或 `failed` |
| `complete` | 是 | 该环境结果是否完整 |
| `error` | 否 | 该环境失败时的错误信息 |
| `warning` | 否 | 该环境的非致命警告 |
| `scanDurationMs` | 是 | 该环境扫描耗时 |

### 包字段（`packages[]`）

| 字段 | 必有 | 说明 |
| --- | --- | --- |
| `name` | 是 | 包名，保持包管理器给出的原样 |
| `version` | 是 | 版本号字符串，保持原样，不做解析 |
| `installPath` | 否 | 安装目录。适配器能确定时才输出 |
| `environmentId` | 否（v2 输出，v1 缺失） | 所属环境 ID，对应 `environments[].id` |
| `fingerprint` | 否（v2 输出，v1 缺失） | 16 位小写十六进制实例指纹 |
| `instanceId` | 否（v2 输出，v1 缺失） | 全局唯一实例标识（`PackageIdentity.canonicalKey`） |
| `dependencies` | 否（M2 可选） | 该包直接依赖的包名数组（已排序）；未采集或该生态不支持时省略 |

同一个包装了多个版本或装在多个环境时，每个安装实例各占一条记录。

排序规则：`name`（小写）→ `version` → `name`（原样）→ `environmentId` → `installPath` → `instanceId`。

## `search`

与 `list` 相同，另加 `query` 字段；`packages` 只包含包名包含 `query`（不区分大小写）的条目。失败或未安装的适配器与环境记录仍然保留。

## `snapshot`（快照文件）

与 `list` 相同，`kind` 为 `snapshot`，另加两个字段：

| 字段 | 说明 |
| --- | --- |
| `scope` | 本次扫描范围：适配器 id 数组。不带 `--provider` 时为全部 7 个适配器 |
| `host` | 扫描时的机器信息：`os`（如 `macOS`、`Linux`）、`osVersion`、`arch`（如 `arm64`、`x86_64`） |

`host` 不包含主机名和用户名。`installPath`、`executablePath` 和 `rootPath` 中可能含有用户目录，分享快照前需注意。

## `diff`

```json
{
  "schemaVersion": 2,
  "kind": "diff",
  "generatedAt": "2026-12-10T08:05:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "before": { "file": "before.json", "generatedAt": "2026-12-10T08:00:00Z" },
  "after": { "file": "after.json", "generatedAt": "2026-12-10T08:04:00Z" },
  "summary": { "added": 1, "removed": 0, "changed": 1, "incomparable": 1 },
  "changes": [
    {
      "kind": "added",
      "provider": "pip",
      "environment": "venv:9e8f7a6b",
      "name": "numpy",
      "before": [],
      "after": ["2.1.0"]
    }
  ],
  "incomparable": [
    {
      "provider": "pip",
      "environment": "venv:deadbeef",
      "reason": "scan_failed",
      "side": "after",
      "detail": "..."
    }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `before`、`after` | 两份快照的文件路径（按命令行原样）和生成时间 |
| `summary` | 各类结果的数量 |
| `changes[].kind` | `added`、`removed`、`changed` |
| `changes[].environment` | 可选。v2 多环境/按环境比较时输出环境 ID；v1 兼容且无环境 ID 时省略 |
| `changes[].before`、`changes[].after` | 比较前后的版本集合，已排序；不存在时为空数组 |
| `incomparable[].environment` | 可选。问题仅影响某个具体环境时输出该环境 ID |
| `incomparable[].reason` | 无法比较的原因，取值见 [snapshot-diff.md](snapshot-diff.md) |
| `incomparable[].side` | `before`、`after`、`both` |
| `incomparable[].detail` | 可选，补充说明 |
| `dependencyChanges` | 可选（M2 新增）。当两份快照包含依赖信息且存在依赖集合变化时输出数组，每项含 `provider`、`environment`（可选）、`name`、`added`、`removed` |

## 版本变更记录

### v1 → v2（M1）
- `ProviderScanRecord` 新增 `environments` 数组（记录多环境扫描状态与路径）。
- `PackageRecord` 新增 `environmentId`、`fingerprint`、`instanceId` 三个字段。
- `DiffDocument` 的 `changes[]` 与 `incomparable[]` 新增可选 `environment` 字段，比较粒度细化至环境维度。
- `SnapshotStore` 与 `SnapshotDiffer` 向后兼容读取 `schemaVersion: 1` 快照。

### v2 追加可选字段（M2 / v0.1.1，不升版本）
- `PackageRecord` 追加可选 `dependencies` 字段（直接依赖包名列表）。
- `DiffDocument` 追加可选 `dependencyChanges` 字段（记录同环境内已有包的直接依赖新增/移除）。
- 新增 4 类分析文档：`kind` 为 `deps`、`duplicates`、`doctor`、`size`（结构见 [analysis.md](analysis.md)）。
- v0.1.1 新增轻量 Agent 摘要文档：`list --summary --json`（`kind: "list_summary"`）与 `snapshot save --json`（`kind: "snapshot_saved"`）；`DepsMatchRecord` 追加 `directDependentCount`、`transitiveDependentCount`；`SizeDocument` 追加可选 `query`、`sortBy`；v1→v2 `not_in_scope` 补充 `detail` 解释。

### v2 追加可选字段（v0.3.0，不升版本）
- `duplicates` 的 `DuplicateInstance` 追加可选 `ownBytes`、`exclusiveBytes`、`inDegree`、`installedOnRequest`、`pathHit`，`DuplicateGroup` 追加可选 `recommendation` 与文档级可选 `warnings`。
- 新增 `env_list`、`env_mutation`、`link_check`、`operation_plan`、`operation_receipt`、`manifest`、`manifest_exported`、`manifest_check`（详见 [v0.3.0.md](v0.3.0.md)）。

<a id="target-v2"></a>

### v2 目标扩展

[ADR 0010](../decisions/0010-v040-unified-json-v2.md) 确认所有目标共用 JSON v2 与同一套环境、软件包、依赖数据模型。原本机调用保持原文档类型、字段含义、标识、排序和退出码，历史 v1/v2 快照继续可读。

显式指定目标（含本机）的快照使用 `kind: "target_snapshot"`，`target` 必填。文件读取方先核对 `schemaVersion` 和 `kind`，再校验对应的必填字段及组合。拒绝不支持的文档类型、缺失必填字段和矛盾组合。普通 `snapshot` 只要存在 `target` 键就拒绝，包括值为 `null` 的情况。原 v1/v2 本机快照照常读取。

| 命令 | `kind` | 主要字段 |
| --- | --- | --- |
| `targets list` | `targets` | `targets[]` 保留成功目标，`failures[]` 按 `name`、`reason`、`candidates` 记录失联或歧义等单项失败。枚举本身失败时命令报错 |
| `targets inspect` | `target_inspect` | `targets[]` 只有所选目标 |
| `targets register` | `target_registration` | `targets[]` 与 `applied`，区分预览和实际登记 |
| `list --target`、显式目标的快照文件 | `target_snapshot` | `target` 和原有的 `host`、`scope`、`providers[]`。客体系统版本没有证据时为 `unknown` |
| `snapshot save --target … --json` 的标准输出 | `snapshot_saved` | 保存摘要增加 `target`。完整清单在文件中 |
| `snapshot diff` | `diff` | 身份无法复核时 `incomparable[].reason` 为 `target_identity` |
| `compare --role` | `environment_comparison` | `role`、`files[]`、`pairs[]`。每对列出前后文件、可用的目标记录、`differences[]`、`incomparable[]` |

目标中的 `kind` 为 `host`、`docker`、`vm` 或 `image`。镜像只用于元数据查看。核对目标时请区分以下证据。

- `id` 是 SweepPkg 标识，`nativeID` 是平台给出的原始标识，`name` 用于展示。`verified` 表示本次读取核实了已登记的实例，不能用它授权另一次读取。
- `supportStatus` 说明支持程度，`state` 说明运行状态。`allowsGuestExecution` 说明目标是否具备执行条件，`executionAuthorized` 说明本次是否提供执行授权。`accessLimitations` 列出限制。
- `platform`、`user`、`mounts`、`restartToken` 和 `endpoint` 记录可用的运行证据。读取包后，`user` 来自执行用户编号，`interpreter` 与 `interpreterVersion` 记录解释器位置和版本。
- `imageID` 为本地镜像标识。`tags` 是本地标签，`contentDigests` 来自运行时报告的仓库摘要，不能据此认定已独立核验某个平台的全部内容。`references` 列出已核对的直接引用容器，`platformCandidates` 是运行时可提供的平台候选。
- `metadataComplete` 对应目标元数据。包清单看适配器和环境的 `status`、`complete`。依赖另看 `dependenciesComplete` 和各包 `dependencies`，缺少该数组表示未知，空数组表示已读且未发现依赖。失败记录中的零计数不能证明环境为空。

每条角色差异含 `category`、`name` 和两侧值数组 `before`、`after`。类别为 `unique`、`version`、`dependencies`、`path`、`interpreter`、`platform`。独有项在缺失的一侧使用空数组。读取失败和歧义写入 `incomparable`，不可据此建议卸载。

本机 Homebrew 安装的 v0.3.0 和留存的本地构建均已验证 `doctor --snapshot`、`snapshot diff` 和 `graph --diff` 会拒绝 `target_snapshot`。第三方读取器未验收。

## 版本规则

- **加字段**：`schemaVersion` 不变。读取方必须忽略不认识的字段。
- 新增文档类型可沿用当前版本，已有文档类型的契约保持。文件读取方必须拒绝不支持的类型。
- **改名、删字段、改变字段含义或取值范围**：`schemaVersion` 加 1，并在本文件记录变化。
- `snapshot diff` 读到高于自身支持的 `schemaVersion`（当前 > 2）时，以退出码 1 报错；读到低版本（v1）时，按旧版兼容规则读取。
- 文本输出不承诺格式稳定，脚本和 Agent 应使用 `--json`。

### 清单文件与命令输出

`manifest export <file> --json` 把 `manifest` 写入目标文件，标准输出为 `manifest_exported`，含 `file`、`selectionMode`、`environmentCount`、`packageCount` 和 `warnings`。
文件中的 `environments[]` 按环境类型和路径排序。`packages[]` 按生态、环境路径、包名和版本排序。绑定环境的包带有 `environmentPath`，主目录下的路径使用 `~/`。

`manifest check <file> --json` 返回 `manifest_check`，含环境存在性、逐包状态与嵌套的 `plan`。`summary.missingEnvironments` 统计缺失环境，`summary.missing` 统计可核对环境中缺失的包。
包状态 `items[].status` 可取 `satisfied`、`missing`、`version_mismatch`、`missing_environment`。`items[].version` 是清单要求的版本，`installedVersions` 列出本机匹配环境中已安装的版本。

`manifest sync <file> --json` 默认返回 `operation_plan`，传入 `--apply` 返回 `operation_receipt`。

## 清理可靠性与复测（v2）

- `reclaim`、`disk` 保留原有字节字段。`spaceAccounting.footprintBytes`、`safeFootprintBytes` 表示物理占用。`estimatedImmediateReclaimBytes` 不确定时省略，结合 `reclaimConfidence`、`confidenceReasons`、`mayBeDelayedBySnapshots` 和按卷排列的 `volumeDiagnostics` 判断。受保护或扫描不完整的目录不计入安全项，可能省略 `suggestedCommand`。
- [P2.0–P2.2](cleanup-reliability-p2.md) 在 `spaceAccounting` 增加可选的 `privateBytes`、`reclaimableSharedBytes`、`retainedSharedBytes`、`unresolvedBytes`。它们描述安全候选涉及的文件数据。完整克隆组可能仍有部分共享的副本，不能用这些字段替代缺失的 `estimatedImmediateReclaimBytes`。`reclaim` 先对所有来源按设备号和文件编号去重，再汇总各来源、类别和安全等级。多个条目仍可分别列出同一个文件的占用。
- `reclaim_estimate` 的 `targets` 给出每个指定路径的占用，`totalFootprintBytes` 是这组路径的去重总量。`spaceAccounting` 沿用文件级指标和预计立即释放量，不含 `safeFootprintBytes`。先检查 `isComplete` 和 `warnings`，再结合 `volumeDiagnostics` 判断估算条件。范围扫描完整时也可能因快照或共享状态未知而省略预计值。
- `reclaim_checkpoint` 文件包含 `targets`、按设备和文件标识去重的 `totalFootprintBytes`、`volumeDiagnostics`、`protectedTargets` 和 `repositories`。普通文件记录 SHA-256 内容摘要，符号链接只记录指向，权限以整数保存。`reclaim_checkpoint_saved` 是标准输出摘要，不能用作复测输入。
- `reclaim_verification` 的 `footprintDeltaBytes` 为后减前，`footprintReducedBytes` 为非负减少量。`targetDeltas` 可能重叠，不可直接求和。`volumeDeltas` 分卷给出 `availableDeltaBytes`、`usedDeltaBytes`、`vmUsedDeltaBytes`、快照列表及数量和已删除仍打开文件数。`--wait` 追加 `samplingPoints`，从第 0 秒开始，后续按等待秒数累计，主差值仍取即时样本。现场复测省略 `afterFile`。
- 带 `--path` 的新检查点及保存摘要可携带 `spaceAccounting`。`reclaim_verification.baselineSpaceAccounting` 引用基线中的同一估算。基线没有该字段时保持缺失，无需从当前文件系统补算。
- 全部目标已移除且可在同一卷完整比较时，`volumeDeltas[].availableDeltaMinusEstimateBytes` 等于即时 `availableDeltaBytes` 减去基线中的 `estimatedImmediateReclaimBytes`。已知零值参与比较，未知值、部分移除和跨卷范围不输出此差值。延迟采样不改写即时差值。
- 先检查 `isComplete` 和 `integrity.passed`，再看 `missingProtectedPaths`、`modifiedProtectedPaths`、`addedProtectedPaths`、`missingBranches`、`changedBranches` 与警告。卷空间净变化受并发写入影响，结合 `reclaimConfidence` 和 `recommendations` 判断。有可比估算时，按估算判断增量是否偏小。否则沿用目录占用减少量作参考，多卷按各卷单个目标的最大减少量比较。快照状态 `unsupported` 表示不支持，`failed` 表示检查失败，两者都不能当作零个快照。

### [清理可靠性 P1](cleanup-reliability-p1.md) 的可选字段

- `reclaim.items[].partialOptions` 列出保留工作树时的局部选项，含 `path`、`sizeBytes`、`safety`、`reasons`，按需附上 `preservedPaths` 和 `suggestedCommand`。为空时省略。仅非 `safe` 工作树下的安全选项计入 `summary.partialSafeCount` 和 `summary.partialSafeBytes`，零值省略。局部占用已包含在整树中，不再加到顶层总量或 `spaceAccounting`。
- `worktrees.worktrees[].duplicateAnalysis` 描述同源残留副本。按 `groupId` 分组，`relation` 分为基准 `canonical`、完全一致 `identical`、有差异 `divergent`、扫描不完整 `incomplete`。结合 `isComplete`、可选的 `comparedWithPath`、`matchedFileCount`、`matchedSymlinkCount` 和 `differingEntryCount` 判读。残留副本仍为 `caution`。
- `caches.entries` 中 npx 按 `~/.npm/_npx/<key>` 动态列出，安全项建议 `npm cache npx rm '<key>'`。pnpm 按 `store/v<主版本>` 动态列出，仅匹配当前主版本且安全的条目建议 `pnpm store prune`。无版本子目录时保留单条存储记录。查看各条目的 `path`、`safety` 与 `reasons`，不要假定每种工具只有一条记录。
- `reclaim_checkpoint.projectBaselines[]` 按 `projectPath` 排序，每项记录 `isComplete` 和全部 `existingBrokenLinks`。每条链接包含绝对路径 `linkPath` 和 `targetPath`。未检查项目时省略该字段和 `reclaim_checkpoint_saved.checkedProjectCount`。
- `reclaim_verification.affectedProjects[]` 包含 `projectPath`、`brokenSymlinkCount`、按 `linkPath` 排序的前 20 条 `sampleBrokenLinks`、`recoveryCommands`、`reasons` 和 `isComplete`。有基线时按链接路径与目标路径比对新增断链，否则只计入指向占用减少目标的断链。显式指定的项目扫描不完整时也会列出。无报告时省略该字段。
- 离线复测只读两份文件，检查点未记录项目清单，故 `recoveryCommands` 为空数组。断链本身不改变 `integrity.passed`。扫描不完整会将顶层 `isComplete` 置为 `false`，触发 `--strict` 退出 1。
