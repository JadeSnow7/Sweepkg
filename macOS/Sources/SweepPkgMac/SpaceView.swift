// Adapted from SwiftSweep's SpaceView and ProjectSpaceView. Breadcrumbs,
// selection and project groups refer to the same immutable Core observation.
import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

private extension ProjectSpaceResource {
    var categoryLabel: String {
        switch category {
        case "source": "源代码"
        case "artifact": "构建产物"
        case "cache": "缓存"
        case "dependency": "依赖"
        case "unknown": "未分类"
        default: category
        }
    }
}

struct SpaceView: View {
    @Bindable var model: WorkspaceModel
    let space: SpaceData

    private var folder: DiskProjection.Item? { model.folder }
    private var items: [DiskTreeNode] {
        (folder?.children ?? []).filter { node in
            model.spaceFilter.matches(node, resourceID: node.id, selected: model.estimateIDs, preserved: model.protectedIDs)
        }
    }
    private var projectMode: Bool { model.spaceMode == .projects }

    var body: some View {
        VStack(spacing: 0) {
            ContentHeading(title: projectMode ? space.inventory.occupancy.label : (folder?.node.name ?? "开发空间"),
                           value: desktopBytes(projectMode ? space.inventory.occupancy.bytes : folder?.node.physicalBytes),
                           mode: $model.spaceMode)
            if projectMode {
                projectList
            } else {
                breadcrumbs
                switch model.spaceMode {
                case .map:
                    if items.contains(where: { $0.physicalBytes > 0 }) {
                        DiskMap(model: model, items: items).padding(.horizontal, 22).padding(.top, 8)
                    } else {
                        EmptyState(title: "没有可绘制的占用", symbol: "square.split.2x2",
                                   detail: "可以切换列表查看零占用条目，或返回上级。")
                    }
                case .list: folderList
                case .projects: EmptyView()
                }
                HStack {
                    RiskLegend()
                    Spacer()
                    Button(model.spaceMode == .map ? "查看列表 · \(items.count) 项" : "返回分块图") {
                        model.spaceMode = model.spaceMode == .map ? .list : .map
                    }.controlSize(.small)
                }.padding(.horizontal, 24).padding(.vertical, 12)
            }
            Divider()
            HStack(spacing: 12) {
                Text(footerHint)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !model.isExample { SpaceControls(model: model, projectMode: projectMode) }
                ReviewButton(model: model)
            }.padding(.horizontal, 24).padding(.vertical, 14)
        }
    }

    private var footerHint: String {
        if model.spaceFilter != .all { return "仅显示筛选结果，标题保留总占用。预览范围不变。" }
        return projectMode ? "同一路径可有多种归类，分组占用不可相加。" : "面积表示物理占用 · 双击目录进入 · 仅浏览"
    }

    private var breadcrumbs: some View {
        let trail = space.disk.breadcrumbs(to: model.folderID ?? space.root.id)
        return HStack(spacing: 10) {
            Button("返回上级", systemImage: "chevron.left") {
                if let parent = folder?.parentID { model.returnTo(parent) }
            }
            .labelStyle(.iconOnly).disabled(folder?.parentID == nil)
            .keyboardShortcut("[", modifiers: .command)
            GeometryReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(trail) { item in
                            if item.parentID != nil { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                            if item.id == model.folderID { Text(item.node.name).fontWeight(.medium) }
                            else { Button(item.node.name) { model.returnTo(item.id) }.buttonStyle(.link) }
                        }
                    }
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .leading)
                }
                .defaultScrollAnchor(.trailing)
                .id(model.folderID)
            }.frame(height: 24)
            if !space.isComplete {
                Button("部分数据", systemImage: "exclamationmark.triangle") { model.panel = .coverage }
                    .buttonStyle(.link)
            }
        }.font(.callout).padding(.horizontal, 24).padding(.bottom, 6)
    }

    private var folderList: some View {
        List(selection: Binding(get: { model.diskID }, set: { if let id = $0 { model.selectDisk(id) } })) {
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.symbol).frame(width: 22)
                    Text(item.title).lineLimit(1).truncationMode(.middle).help(item.title)
                    Spacer()
                    RiskLabel(grade: item.safety)
                    Text(desktopBytes(item.physicalBytes)).monospacedDigit().frame(width: 85, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption)
                        .opacity(space.disk[item.id]?.mayBrowse == true && item.children != nil ? 1 : 0)
                }
                .padding(.vertical, 5).contentShape(Rectangle()).tag(item.id)
                .simultaneousGesture(TapGesture(count: 2).onEnded { model.browse(item.id) })
            }
        }
        .overlay {
            if items.isEmpty { EmptyState(title: "目录中没有可见条目", symbol: "folder", detail: "可返回上级查看其他内容。") }
        }
    }

    private var projectList: some View {
        let rows = space.inventory.rows.filter { row in
            model.spaceFilter.matches(space.disk[row.resourceID]?.node, resourceID: row.resourceID, row: row,
                                      selected: model.estimateIDs, preserved: model.protectedIDs)
        }
        let grouped = Dictionary(grouping: rows) { $0.projectRoot ?? "" }
        return List(selection: Binding(get: { model.groupID }, set: { if let id = $0 { model.selectGroup(id) } })) {
            ForEach(grouped.keys.sorted(), id: \.self) { root in
                Section(root.isEmpty ? "未归入项目" : (model.data?.source.display(root) ?? root)) {
                    ForEach(grouped[root] ?? []) { row in
                        HStack(spacing: 12) {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text((row.source as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(row.categoryLabel).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let node = space.disk[row.resourceID]?.node { RiskLabel(grade: node.safety) }
                            else { Text("风险未知").font(.caption) }
                            Text(desktopBytes(row.footprintBytes)).monospacedDigit().frame(width: 85, alignment: .trailing)
                        }.padding(.vertical, 5).tag(row.id)
                    }
                }
            }
        }
        .overlay {
            if grouped.isEmpty {
                if model.spaceFilter != .all {
                    EmptyState(title: "没有匹配的资源组", symbol: "line.3.horizontal.decrease.circle", detail: "请调整筛选条件。")
                } else if space.inventory.report.coverage == .complete {
                    EmptyState(title: "未识别出项目资源", symbol: "folder", detail: "可以切换分块图查看目录。")
                } else {
                    EmptyState(title: "项目资源读取不完整", symbol: "exclamationmark.triangle", detail: "请查看读取提示。")
                }
            }
        }
    }
}

struct DiskInspector: View {
    let model: WorkspaceModel

    var body: some View {
        Text(model.spaceMode == .projects ? "所选资源组" : "所选项目").font(.caption).foregroundStyle(.secondary)
        if let item = model.diskItem {
            let node = item.node
            let grouped = model.spaceMode == .projects ? model.group : nil
            Label(node.title, systemImage: node.symbol).font(.title3.weight(.semibold))
                .lineLimit(3).truncationMode(.middle).help(node.title)
            Text(desktopBytes(grouped?.footprintBytes ?? node.physicalBytes))
                .font(.system(size: 30, weight: .medium, design: .rounded)).monospacedDigit()
            RiskLabel(grade: node.safety)
            if let path = item.path {
                InspectorField("位置", model.data?.source.display(path) ?? path)
                if let grouped {
                    InspectorField("资源分类", grouped.categoryLabel)
                    projectEvidence(grouped)
                    Metric(title: "分组路径大小", value: desktopBytes(grouped.pathBytes))
                    if node.isDirectory {
                        Metric(title: "整个目录占用", value: desktopBytes(node.physicalBytes))
                        Text("风险、估算和保护均按整个目录计算。同一路径下的分组共享选择。")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Button("显示对应位置", systemImage: "square.split.2x2") { model.reveal(node.id) }
                } else {
                    VStack(spacing: 9) {
                        Metric(title: "类别", value: node.kindLabel)
                        Metric(title: "逻辑大小", value: desktopBytes(node.logicalBytes))
                        Metric(title: "文件数量", value: String(node.fileCount))
                        Metric(title: "低风险占用", value: desktopBytes(node.reclaimableBytes))
                    }
                    if model.folderID == item.id {
                        Text("当前目录").font(.caption).foregroundStyle(.secondary)
                    } else if item.mayBrowse, node.children != nil {
                        Button("查看内容", systemImage: "folder") { model.browse(node.id) }
                    } else if item.mayBrowse {
                        Text("已达到本次读取深度。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !model.isExample, item.selectable {
                    HStack {
                        Button(model.estimateIDs.contains(item.id) ? "移出估算" : (grouped != nil && node.isDirectory ? "估算整目录" : "加入估算")) { model.toggleEstimate(item.id) }
                            .accessibilityIdentifier("toggle-estimate")
                        Button(model.protectedIDs.contains(item.id) ? "取消保护" : (grouped != nil && node.isDirectory ? "保护整目录" : "设为保护")) { model.toggleProtection(item.id) }
                            .accessibilityIdentifier("toggle-protect")
                    }.disabled(model.locked)
                    if !model.estimateIDs.isEmpty {
                        Button("联合估算 · \(model.estimateIDs.count) 项", systemImage: "sum") { model.estimate() }
                            .disabled(model.locked).accessibilityIdentifier("joint-estimate")
                    }
                    if !model.protectedIDs.isEmpty {
                        Label("预览时保护 \(model.protectedIDs.count) 项", systemImage: "lock").font(.callout)
                    }
                }
                Divider()
                InspectorField("复核依据", explanation(node))
                Text("预览覆盖整个所选开发目录。分块图不会修改文件或磁盘分区。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                InspectorField("折叠汇总", "这些条目合并展示，没有独立路径，无法下钻或作为清理目标。")
            }
        } else if model.spaceMode == .projects, let group = model.group {
            InspectorField("位置", model.data?.source.display(group.source) ?? group.source)
            InspectorField("资源分类", group.categoryLabel)
            projectEvidence(group)
            InspectorField("分组物理占用", desktopBytes(group.footprintBytes))
            InspectorField("风险未知", "此资源不在展开的磁盘节点内。")
        } else {
            Text("选择一项以查看路径、风险和处理依据。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func projectEvidence(_ group: ProjectSpaceResource) -> some View {
        if let data = model.data,
           let project = data.space?.inventory.report.document.projects?.first(where: { $0.root == group.projectRoot }) {
            InspectorField("项目", data.source.display(project.root))
            if !project.ecosystems.isEmpty { InspectorField("开发环境", project.ecosystems.joined(separator: " · ")) }
            if let root = project.workspaceRoot { InspectorField("所属工作区", data.source.display(root)) }
            if let root = project.worktreeRoot { InspectorField("工作树", data.source.display(root)) }
            if let root = project.repositoryRoot { InspectorField("代码仓库", data.source.display(root)) }
            if !project.evidenceRefs.isEmpty, let inventory = data.space?.inventory {
                DisclosureGroup("项目识别依据") {
                    let refs = Set(project.evidenceRefs)
                    ForEach((inventory.report.document.evidence ?? []).filter { refs.contains($0.id) }, id: \.id) { entry in
                        InspectorField(entry.basis == "declared" ? "项目声明" : "已观察", data.source.display(entry.source))
                    }
                }
            }
        }
    }

    private func explanation(_ node: DiskTreeNode) -> String {
        switch node.safety {
        case .safe: "此\(node.kindLabel)被归为低风险。清理预览会独立核对活动、保护范围和估算。"
        case .caution: "此\(node.kindLabel)需要检查。请核对使用状态及恢复条件。"
        case .protected: "此\(node.kindLabel)受保护，保留原内容。子目录按各自的风险单独评估。"
        }
    }
}
