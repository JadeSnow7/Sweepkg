import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

struct SpaceSettingsPanel: View {
    let model: WorkspaceModel
    @State private var depth = ""
    @State private var children = ""
    @State private var percent = ""
    @State private var goal = ""
    @State private var days = ""

    private var settings: ReadOptions? {
        guard var options = model.data?.source.options, let depth = Int(depth), let children = Int(children),
              let percent = Double(percent), let goal = Int64(goal), days.isEmpty || Int(days) != nil else { return nil }
        options.depth = depth
        options.children = children
        options.minimumPercent = percent
        options.goalBytes = goal
        options.preserveDays = Int(days)
        return options.valid ? options : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("开发空间选项").font(.title2.weight(.semibold))
            Text("下列设置影响显示与计划预览。统计仍覆盖所选目录，不跨入其他卷。").foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                input("展开深度", $depth, "层，0 表示只显示根目录")
                input("每层保留", $children, "项，至少 1 项")
                input("合并小项", $percent, "% 以下，范围 0–100")
                Divider()
                input("回收目标", $goal, "字节，必须大于 0")
                input("保留近期活动", $days, "天，留空不限定")
            }
            if let settings {
                Text("目标 \(desktopBytes(settings.goalBytes)) · 已选 \(model.protectedIDs.count) 项保护范围").font(.callout)
            } else {
                Label("请核对范围。除百分比外均填写非负整数。", systemImage: "exclamationmark.triangle")
            }
            HStack {
                Spacer()
                Button("取消") { model.panel = nil }.keyboardShortcut(.cancelAction)
                Button("应用并重新读取") { if let settings { model.configureSpace(settings) } }
                    .disabled(settings == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 510)
            .onAppear {
                guard let options = model.data?.source.options else { return }
                depth = String(options.depth)
                children = String(options.children)
                percent = String(options.minimumPercent)
                goal = String(options.goalBytes)
                days = options.preserveDays.map(String.init) ?? ""
            }
    }

    private func input(_ title: String, _ value: Binding<String>, _ hint: String) -> some View {
        GridRow {
            Text(title)
            TextField(title, text: value).labelsHidden().frame(width: 126)
            Text(hint).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct EstimatePanel: View {
    let model: WorkspaceModel
    let result: EstimateProjection

    var body: some View {
        let document = result.report.document
        let accounting = document.spaceAccounting
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("联合估算").font(.title2.weight(.semibold))
                Spacer()
                Text("占用读取" + result.report.coverage.label + " · 回收判断可信度" + accounting.reclaimConfidence.title)
                    .foregroundStyle(.secondary)
            }
            Text("按选中路径联合去重。估算假定选中内容全部移除，不代表它们符合清理条件。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 32) {
                InspectorField("已观察物理占用", desktopBytes(result.report.coverage == .unavailable ? nil : result.footprintBytes))
                InspectorField("预计即时可回收", desktopBytes(result.estimatedBytes))
                InspectorField("已选目标", String(result.targets.count))
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 11) {
                    Metric(title: "私有分配", value: desktopBytes(accounting.privateBytes))
                    Metric(title: "可回收共享分配", value: desktopBytes(accounting.reclaimableSharedBytes))
                    Metric(title: "仍被引用", value: desktopBytes(accounting.retainedSharedBytes))
                    Metric(title: "未解析分配", value: desktopBytes(accounting.unresolvedBytes))
                    if result.estimatedBytes == nil {
                        Label("当前证据不足，无法确认即时释放量。", systemImage: "questionmark.circle")
                        if !document.volumeDiagnostics.isEmpty {
                            Text("只读估算仅查看卷容量，不探查本地快照或进程仍占用的已删除文件。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if (accounting.unresolvedBytes ?? 0) > 0 {
                            Text("部分分配无法从文件属性判断是否仍被共享或快照引用。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    let notes = Set(accounting.confidenceReasons + document.warnings).sorted()
                    if !notes.isEmpty {
                        DisclosureGroup("查看原始诊断 · \(notes.count)") {
                            ForEach(notes, id: \.self) { note in
                                Text(model.data?.source.display(note) ?? note).font(.callout).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    Divider()
                    ForEach(result.targets) { target in
                        Metric(title: model.data?.source.display(target.path) ?? target.path,
                               value: desktopBytes(target.isComplete ? target.footprintBytes : nil))
                        if model.protectedIDs.contains(target.id) { Label("已选保护范围", systemImage: "lock").font(.caption) }
                    }
                    Text("同一文件可出现在多个目标中，逐项目标的占用不可直接相加。").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8).textSelection(.enabled)
            }
            HStack {
                Text("本机只读 · 没有执行清理").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { model.panel = nil }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 610, height: 496)
    }
}

struct SpaceControls: View {
    @Bindable var model: WorkspaceModel
    let projectMode: Bool

    var body: some View {
        Menu {
            Picker(projectMode ? "筛选资源组" : "筛选当前层", selection: $model.spaceFilter) {
                ForEach(SpaceFilter.allCases, id: \.self) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }.pickerStyle(.inline)
            Divider()
            Button("开发空间选项…") { model.panel = .spaceSettings }
            Button("联合估算 · \(model.estimateIDs.count)") { model.estimate() }
                .disabled(model.estimateIDs.isEmpty)
            Button("清空估算选择") { model.clearEstimates() }.disabled(model.estimateIDs.isEmpty)
            Button("清空保护选择 · \(model.protectedIDs.count)") { model.clearProtection() }.disabled(model.protectedIDs.isEmpty)
        } label: {
            Label(model.spaceFilter == .all ? "筛选与选项" : model.spaceFilter.rawValue,
                  systemImage: "slider.horizontal.3")
        }.fixedSize().disabled(model.locked)
    }
}
