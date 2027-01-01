import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

struct ReviewPanel: View {
    let model: WorkspaceModel
    @State private var planID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let review = model.review {
                switch review {
                case .preview(let preview): previewBody(preview)
                case .confirmation(let preview): confirmation(preview)
                case .executing:
                    ProgressView("正在重新核对计划与文件身份…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .executed(let receipt): executed(receipt)
                case .measured(let receipt, let result): measured(receipt, result)
                case .stopped(let message):
                    title("操作已停止", "exclamationmark.shield")
                    Text(message)
                    Text("本次未执行清理。关闭后会重新读取。").foregroundStyle(.secondary)
                    Spacer()
                    HStack { Spacer(); close("关闭") }
                }
            }
        }
        .padding(26).frame(width: 620, height: 510, alignment: .topLeading)
    }

    private func title(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.title2.weight(.semibold))
    }

    private func close(_ label: String) -> some View {
        Button(label) { model.closeReview() }.keyboardShortcut(.cancelAction)
    }

    private func previewBody(_ preview: PlanProjection) -> some View {
        let current = preview.choices.first { $0.id == planID } ?? preview.choices.first
        let ready = model.data?.eligible(for: preview) == true
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                title("清理预览", "checklist")
                Spacer()
                Text(model.isExample ? "仅示例进程" : "未查询运行进程")
                    .font(.caption).foregroundStyle(.secondary)
                Text(preview.report.coverage.label).foregroundStyle(.secondary)
            }
            Text("范围 · " + preview.report.document.scope.roots.map { model.data?.source.display($0) ?? $0 }
                .joined(separator: "、")).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            if !model.isExample {
                let scope = preview.report.document.scope
                Text("保护 \(scope.protect.count) 项 · 近期保留 " + (scope.preserveRecentDays.map { "\($0) 天" } ?? "未限定"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if preview.choices.count > 1 {
                Picker("方案", selection: Binding(get: { current?.id ?? "" }, set: { planID = $0 })) {
                    ForEach(preview.choices) { choice in
                        Text(choice.id == "conservative" ? "保守" : "推荐").tag(choice.id)
                    }
                }.pickerStyle(.segmented)
            }
            if let current {
                HStack(spacing: 24) {
                    InspectorField("目标", desktopBytes(current.plan.goalBytes))
                    InspectorField("候选占用", desktopBytes(current.plan.spaceAccounting.footprintBytes))
                    InspectorField("预计即时可回收", desktopBytes(current.estimatedBytes))
                }.padding(14).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let current, !model.isExample {
                        switch current.plan.goalStatus {
                        case "estimated_met":
                            Text("预计达到目标，实际释放量仍需复测。")
                        case "shortfall":
                            Text("预计还差 " + desktopBytes(current.plan.shortfallBytes) + " 达到目标。")
                        default:
                            Text("即时可回收量未知，无法判断是否达到目标。")
                        }
                        let protection = preview.report.document.scope.protect
                        if !protection.isEmpty {
                            DisclosureGroup("核对保护路径 · \(protection.count)") {
                                ForEach(protection, id: \.self) { path in
                                    Text(model.data?.source.display(path) ?? path)
                                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    if !preview.report.gaps.isEmpty {
                        Label("证据不全，保留已知结果", systemImage: "exclamationmark.triangle").font(.headline)
                        ForEach(preview.report.gaps.indices, id: \.self) { index in
                            let gap = preview.report.gaps[index]
                            Text(gap.code == "activity_not_queried" ? "只读模式不检查进程。活动状态未知的项目已排除。"
                                 : model.data?.source.display(gap.reason) ?? gap.reason)
                                .font(.callout).textSelection(.enabled)
                        }
                    }
                    if let current {
                        Text("建议范围 · \(current.proposed.count)").font(.headline)
                        ForEach(current.proposed) { item in row(item, proposed: true) }
                        Divider()
                        Text("已排除 · \(current.excluded.count)").font(.headline)
                        ForEach(current.excluded) { item in row(item, proposed: false) }
                    } else {
                        Text("没有足够证据生成计划。")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Text(ready ? "预览仅供复核。下一步只可确认一个合成文件，目录保留。"
                 : model.isExample ? "本次没有可执行的单文件演示。可以重新载入示例。" : "本机目录只提供预览。未授权任何文件操作。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                close(ready ? "取消" : "关闭")
                if ready {
                    Button("复核示例文件…") { model.requestConfirmation() }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("review-example")
                }
            }
        }
    }

    private func row(_ item: ReclaimPlanItem, proposed: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if let grade = SafetyGrade(rawValue: item.grade) { RiskLabel(grade: grade) }
            else { Text("风险未知").font(.caption) }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.data?.source.display(item.path) ?? item.path)
                    .fontWeight(.medium).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Text(proposed ? recovery(item) : item.reasonCodes.map(reason).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let bytes = item.spaceAccounting?.footprintBytes {
                Text(desktopBytes(bytes)).monospacedDigit()
            }
        }.help(item.reasons.joined(separator: "\n"))
    }

    private func reason(_ code: String) -> String {
        switch code {
        case "user_protected": "用户保护范围"
        case "source_or_worktree_unverified": "保留项目源码与工作树"
        case "protected_content": "含受保护内容"
        case "unverified_recovery": "恢复方式尚未验证"
        case "rebuild_cost_outside_plan": "超出本方案的重建成本"
        case "goal_already_estimated": "其他候选已达到预计目标"
        case "mutually_exclusive": "与其他候选重叠"
        case "active_resource": "正在使用"
        case "recent_activity": "近期仍有活动"
        case "recent_activity_unknown": "缺少活动时间"
        case "activity_unknown": "活动状态未知"
        case "incomplete_evidence": "证据不完整"
        case "other_volume": "不在目标卷"
        default: code
        }
    }

    private func recovery(_ item: ReclaimPlanItem) -> String {
        switch item.rebuildCost {
        case "regenerate": "可由对应工具重新生成"
        case "download": "需要重新下载"
        case "compile": "需要重新编译"
        default: "恢复方式未知"
        }
    }

    @ViewBuilder private func confirmation(_ preview: PlanProjection) -> some View {
        if let source = model.data?.source, let sample = source.example {
            title("确认移除示例文件？", "exclamationmark.shield")
            Text("只移除当前临时工作区内的一个文件。示例目录和受保护源码将保留。")
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            InspectorField("即将移除", source.display(sample.file.path))
            InspectorField("保持原样", source.display(sample.protectedSource.path))
            Metric(title: "计划预计即时可回收", value: desktopBytes(preview.choices.first?.estimatedBytes))
            Divider()
            Text("确认后将重新核对计划与文件身份。如有变化，操作会停止。关闭示例时其余临时文件会自动释放。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack {
                Spacer()
                close("取消")
                Button("确认移除示例文件", role: .destructive) { model.confirmExample() }
                    .accessibilityIdentifier("confirm-example")
            }
        }
    }

    private func executed(_ receipt: ExampleReceipt) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            title("已移除 1 个示例文件", "checkmark.circle")
            if let path = receipt.before.targets.first?.path { InspectorField("执行对象", receipt.source.display(path)) }
            Metric(title: "执行前物理占用", value: desktopBytes(receipt.before.totalFootprintBytes))
            Divider()
            Text("尚未复测").font(.headline)
            Text("文件操作已完成。复测将比较前后占用，并重新核对受保护源码。")
                .foregroundStyle(.secondary)
            Spacer()
            measureButtons("立即复测")
        }
    }

    private func measured(_ receipt: ExampleReceipt, _ result: VerificationProjection) -> some View {
        let integrity = result.integrity
        let delta = result.volumeDeltas.first?.availableDeltaBytes
        let target = result.targetDeltas.first
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                title("空间复测", "chart.bar")
                Spacer()
                Text(result.report.coverage.label).foregroundStyle(.secondary)
            }
            if let target { InspectorField("示例文件", receipt.source.display(target.path)) }
            Metric(title: "此前文件估算", value: desktopBytes(result.priorEstimateBytes))
            Metric(title: "执行前物理占用", value: desktopBytes(target?.footprintBeforeBytes))
            Metric(title: "复测物理占用", value: desktopBytes(target?.isComplete == true ? target?.footprintAfterBytes : nil))
            Metric(title: "实测文件占用减少", value: desktopBytes(target?.isComplete == true ? result.footprintReducedBytes : nil))
            Metric(title: "卷可用空间变化", value: desktopBytes(delta))
            Divider()
            Label(integrity.passed ? "保护项校验通过 · \(integrity.checkedProtectedFileCount) 个文件" : "保护项校验未通过",
                  systemImage: integrity.passed ? "checkmark.shield" : "exclamationmark.shield")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("示例卷未测量系统可用空间。文件占用减少与整卷可用空间变化分别记录。")
                    let warnings = result.report.document.warnings + result.integrity.warnings
                    ForEach(warnings.indices, id: \.self) { index in Text(warnings[index]) }
                    if target?.isComplete != true { Text("目标文件的前后测量不完整。") }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            Spacer()
            measureButtons("再次复测")
        }
    }

    @ViewBuilder private func measureButtons(_ label: String) -> some View {
        if let message = model.message { Text(message).foregroundStyle(.secondary) }
        HStack {
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy)
                Spacer()
                Button("取消复测") { model.cancel() }.keyboardShortcut(.cancelAction)
            } else {
                Spacer()
                close("完成")
                Button(label) { model.measure() }.buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("measure")
            }
        }
    }
}
