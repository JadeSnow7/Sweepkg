import AppKit
import SwiftUI
import SweepPkgCore
import SweepPkgPresentation
import UniformTypeIdentifiers

struct ComparisonPanel: View {
    let model: WorkspaceModel
    @State private var kind: ComparisonKind
    @State private var files = [URL]()
    @State private var role = ""
    @State private var result: OfflineComparison?
    @State private var problem: String?
    @State private var ticket: UUID?
    @State private var session = ObservationSession<OfflineComparison>()

    init(model: WorkspaceModel) {
        self.model = model
        _kind = State(initialValue: model.baseline == nil ? .packages : .baseline)
    }

    private var ready: Bool {
        switch kind {
        case .baseline: model.baseline != nil && model.graph?.observation != nil
        case .role: files.count >= 2 && !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .packages, .verify: files.count == 2
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("快照与复测").font(.title2.weight(.semibold))
            Picker("比较内容", selection: $kind) {
                ForEach(ComparisonKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: kind) { _, _ in files = []; reset() }
            if kind == .baseline {
                if let baseline = model.baseline {
                    Text("内存基线  \(baseline.generatedAt)  →  当前  \(model.graph?.report.document.generatedAt ?? "尚未读取")")
                        .font(.callout.monospacedDigit())
                } else {
                    Text("读取软件包后将当前记录设为基线，关闭窗口后不保留。").foregroundStyle(.secondary)
                }
                HStack {
                    Button(model.baseline == nil ? "将当前记录设为基线" : "用当前记录更新基线") {
                        model.pinBaseline()
                        reset()
                    }.disabled(model.graph == nil || model.graph?.report.coverage == .unavailable)
                    if model.baseline != nil {
                        Button("清除基线") { model.clearBaseline(); reset() }
                    }
                    Spacer()
                    Button("返回并重新读取") { model.panel = nil; model.reload() }
                }
            } else {
                Text(kind == .verify ? "依次选择操作前后的两个 reclaim checkpoint 文件。仅读取文件，不会复扫记录中的路径。"
                     : kind == .role ? "请选择同一项目角色的 2 至 3 份快照。每份快照应有一个可识别的 pip 虚拟环境。"
                     : "依次选择较早与较新的软件包快照。比较使用已保存的元数据，不访问安装位置。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if kind == .role {
                    TextField("项目角色", text: $role).onChange(of: role) { _, _ in reset() }
                }
                HStack {
                    ForEach(files.indices, id: \.self) { index in
                        Button { pick(index) } label: {
                            Text("\(index + 1) · " + files[index].lastPathComponent).lineLimit(1).truncationMode(.middle)
                        }.help(model.data?.source.display(files[index].path) ?? files[index].lastPathComponent)
                    }
                    if files.count < (kind == .role ? 3 : 2) {
                        Button(files.count == 2 ? "添加第三份…" : "选择第 \(files.count + 1) 份…") { pick(files.count) }
                    }
                    if !files.isEmpty {
                        Button("清空选择") { files = []; reset() }.buttonStyle(.link)
                    }
                }
            }
            Divider()
            if let result {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        switch result {
                        case .packages(let comparison): packages(comparison)
                        case .verify(let verification): verificationView(verification)
                        case .role(let comparison): environments(comparison)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8).textSelection(.enabled)
                }
            } else if ticket != nil {
                ProgressView("正在核对记录").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(problem == nil ? "仅比较记录" : "无法比较", systemImage: "doc.on.doc",
                    description: Text(problem ?? "保留未完成或不可比较的范围。比较结果不会授权任何清理。"))
            }
            HStack {
                Spacer()
                Button("完成") { model.panel = nil }.keyboardShortcut(.cancelAction)
                if ticket != nil {
                    Button("取消读取") { reset() }
                } else {
                    Button("比较记录") { reset(); ticket = UUID() }.keyboardShortcut(.defaultAction).disabled(!ready)
                        .accessibilityIdentifier("compare-records")
                }
            }
        }.padding(24).frame(width: 670, height: 538)
            .task(id: ticket) { await evaluate() }
    }

    private func reset() {
        ticket = nil
        problem = nil
        result = nil
    }

    private func pick(_ index: Int) {
        guard let window = NSApp.keyWindow else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        picker.canCreateDirectories = false
        picker.resolvesAliases = false
        picker.directoryURL = model.scope.workspace
        picker.message = "选择 ~/workspace 内的单个 JSON 文件，最大 16 MiB。"
        picker.beginSheetModal(for: window) { response in
            guard response == .OK, let file = picker.url, index <= files.count else { return }
            reset()
            if files.indices.contains(index) { files[index] = file }
            else { files.append(file) }
        }
    }

    private func evaluate() async {
        guard let id = ticket else { return }
        let mode = kind
        let inputs = files
        let scope = model.scope
        let projectRole = role
        let before = model.baseline
        let observation = model.graph?.observation
        do {
            let value = try await session.load {
                if mode == .baseline, let before, let observation {
                    return try await OfflineComparison.current(before: before, after: observation.snapshot)
                }
                return try await OfflineComparison.files(inputs, kind: mode, role: projectRole, scope: scope)
            }
            guard ticket == id, !Task.isCancelled else { return }
            result = value
        } catch {
            guard ticket == id, !Task.isCancelled else { return }
            problem = model.data?.source.display(error.localizedDescription) ?? error.localizedDescription
        }
        ticket = nil
    }

    @ViewBuilder private func packages(_ value: PackageComparison) -> some View {
        let diff = value.diff
        let total = diff.summary
        Text("新增 \(total.added)   移除 \(total.removed)   版本变化 \(total.changed)   不可比较 \(total.incomparable)")
            .font(.headline.monospacedDigit()).accessibilityIdentifier("comparison-summary")
        Text(diff.before.generatedAt + "  →  " + diff.after.generatedAt).font(.caption).foregroundStyle(.secondary)
        ForEach(diff.incomparable.indices, id: \.self) { index in
            let item = diff.incomparable[index]
            Label(providerName(item.provider) + " · " + item.reason.title, systemImage: "exclamationmark.triangle")
            Text([item.environment, item.detail].compactMap { $0 }.map(display).joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(diff.changes.indices, id: \.self) { index in
            let item = diff.changes[index]
            change(providerName(item.provider) + " · " + item.name, item.before, item.after)
            if let environment = item.environment { Text(environment).font(.caption).foregroundStyle(.secondary) }
        }
        if let deps = diff.dependencyChanges {
            ForEach(deps.indices, id: \.self) { index in
                let item = deps[index]
                Text(item.name + " · 依赖声明变化").font(.headline)
                if !item.removed.isEmpty { Text("移除 " + item.removed.joined(separator: "、")) }
                if !item.added.isEmpty { Text("新增 " + item.added.joined(separator: "、")) }
            }
        }
        if let graph = value.graph {
            let added = graph.edges.count { value.confirmedState(of: $0) == .added }
            let removed = graph.edges.count { value.confirmedState(of: $0) == .removed }
            let unknown = graph.edges.count { value.confirmedState(of: $0) == nil }
            Text("依赖连线 · 确认新增 \(added)   确认移除 \(removed)   不可比较 \(unknown)").font(.callout)
            if !graph.warnings.isEmpty {
                Text("部分记录缺少可比较的依赖证据，连线变化需结合原始声明核对。").foregroundStyle(.secondary)
            }
        } else {
            Text("目标快照仅比较清单，不生成本机关系图。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func environments(_ value: EnvironmentComparisonDocument) -> some View {
        ForEach(value.pairs.indices, id: \.self) { index in
            let pair = value.pairs[index]
            Text(pair.beforeFile + "  →  " + pair.afterFile).font(.headline)
            ForEach(pair.incomparable.indices, id: \.self) { n in
                Label("不可比较 · " + display(pair.incomparable[n]), systemImage: "exclamationmark.triangle")
            }
            if pair.incomparable.isEmpty && pair.differences.isEmpty { Text("未发现差异") }
            ForEach(pair.differences.indices, id: \.self) { n in
                let item = pair.differences[n]
                change(item.category + " · " + item.name, item.before, item.after)
            }
        }
    }

    @ViewBuilder private func verificationView(_ value: VerificationProjection) -> some View {
        let doc = value.report.document
        Text(doc.beforeAt + "  →  " + doc.afterAt).font(.callout.monospacedDigit())
        Text(value.report.coverage.label + " · 回收判断可信度" + doc.reclaimConfidence.title).font(.headline)
        if !value.affectedProjects.isEmpty {
            Label("受影响或待复核的项目 · \(value.affectedProjects.count)", systemImage: "exclamationmark.triangle")
                .font(.headline).foregroundStyle(.orange)
            ForEach(value.affectedProjects.indices, id: \.self) { index in
                let project = value.affectedProjects[index]
                Text(display(project.projectPath)).fontWeight(.medium)
                Text("断开的链接 \(project.brokenSymlinkCount) 个" + (project.isComplete ? "" : " · 检查不完整"))
                ForEach(project.reasons, id: \.self) { reason in Text(display(reason)).font(.callout) }
                if !project.sampleBrokenLinks.isEmpty {
                    DisclosureGroup("查看断链样例") {
                        ForEach(project.sampleBrokenLinks, id: \.self) { sample in
                            Text(display(sample.linkPath) + " → " + display(sample.targetPath))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        protection(value)
        Divider()
        Metric(title: "此前估算", value: desktopBytes(value.priorEstimateBytes))
        Metric(title: "文件占用减少", value: desktopBytes(doc.isComplete ? value.footprintReducedBytes : nil))
        ForEach(doc.volumeDeltas.indices, id: \.self) { n in
            let volume = doc.volumeDeltas[n]
            Metric(title: display(volume.mountPoint) + " · 卷可用空间变化", value: desktopBytes(volume.availableDeltaBytes))
        }
        Text("卷变化包含其他活动的影响，不能等同于清理释放量。").foregroundStyle(.secondary)
        ForEach(doc.targetDeltas) { target in
            Metric(title: display(target.path), value: target.isComplete
                ? desktopBytes(target.footprintBeforeBytes) + " → " + desktopBytes(target.footprintAfterBytes) : "未知")
        }
        ForEach(doc.recommendations.indices, id: \.self) { index in
            Label(display(value.recommendations[index]), systemImage: "info.circle").font(.callout)
        }
        let warnings = doc.warnings + value.integrity.warnings
        ForEach(warnings.indices, id: \.self) { index in Text(display(warnings[index])).font(.callout) }
    }

    @ViewBuilder private func protection(_ value: VerificationProjection) -> some View {
        let report = value.integrity
        if value.checkedProtection || !report.passed {
            Text(report.passed ? "受保护文件和分支检查通过" : "受保护文件或分支检查未通过").font(.headline)
            Text("保护路径 \(report.checkedProtectedRootCount) 个 · 文件 \(report.checkedProtectedFileCount) 个 · 仓库 \(report.checkedRepositoryCount) 个 · 分支 \(report.checkedBranchCount) 个")
                .font(.callout).foregroundStyle(.secondary)
            detail("缺失路径", report.missingProtectedPaths)
            detail("已修改路径", report.modifiedProtectedPaths)
            detail("新增路径", report.addedProtectedPaths)
            detail("缺失分支", report.missingBranches.map { $0.repositoryPath + " · " + $0.name })
            detail("已变化分支", report.changedBranches.map { $0.repositoryPath + " · " + $0.name })
        } else {
            Text("未指定受保护的路径或仓库。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func detail(_ name: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            DisclosureGroup(name + " · \(items.count)") {
                LazyVStack(alignment: .leading) {
                    ForEach(items.indices, id: \.self) { n in Text(display(items[n])) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func change(_ name: String, _ before: [String], _ after: [String]) -> some View {
        let old = before.isEmpty ? "—" : display(before.joined(separator: "、"))
        let new = after.isEmpty ? "—" : display(after.joined(separator: "、"))
        return Text(name + "     " + old + "  →  " + new)
    }

    private func display(_ string: String) -> String { model.data?.source.display(string) ?? string }
}

extension ReclaimConfidence {
    var title: String {
        switch self {
        case .high: "高"
        case .medium: "中等"
        case .low: "低"
        case .unknown: "未知"
        }
    }
}

private extension IncomparableProvider.Reason {
    var title: String {
        switch self {
        case .notInScope: "扫描范围不同"
        case .scanFailed: "读取失败"
        case .targetIdentity: "无法确认目标一致"
        case .incomplete: "记录不完整"
        case .availabilityChanged: "来源可用性变化"
        case .executableChanged: "环境工具变化"
        }
    }
}
