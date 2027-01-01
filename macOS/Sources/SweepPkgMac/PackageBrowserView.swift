// Port of the SwiftSweep package browser. The table, graph, relationship lists
// and inspector bind to one installation ID. A filtered row never changes that ID.
import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

extension GraphNode {
    var missingDeclarationTitle: String {
        provider == "homebrew_cask" ? "Cask 不采集依赖清单" : "缺少此实例的依赖清单"
    }
    var environmentTitle: String { environmentLabel ?? environmentId ?? "默认环境" }
    var instanceLabel: String { "\(name) \(version) · \(providerName(provider)) · \(environmentTitle)" }
}

struct PackageBrowserView: View {
    @Bindable var model: WorkspaceModel
    let graph: PackageProjection

    private var queryPrompt: String {
        switch model.packageFilter.searchMode {
        case .allFields: "搜索名称、版本、来源或环境"
        case .nameContains: "仅搜索名称"
        case .exactName: "匹配完整名称（pip 自动规范化）"
        }
    }

    private var selection: Binding<String?> {
        Binding(get: { model.packageID }, set: { if let id = $0 { model.selectPackage(id) } })
    }

    var body: some View {
        let matches = model.filtered
        let selectedVisible = matches.contains { $0.id == model.packageID }
        return VStack(spacing: 0) {
            ContentHeading(title: "软件包安装实例",
                           value: matches.count == graph.report.document.nodes.count
                           ? String(matches.count) : "\(matches.count) / \(graph.report.document.nodes.count)",
                           mode: $model.packageMode)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(queryPrompt, text: $model.query)
                    .textFieldStyle(.plain).accessibilityIdentifier("package-search")
                if !model.query.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { model.query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
                PackageFilters(model: model, graph: graph)
            }.padding(.horizontal, 10).padding(.vertical, 7)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 24).padding(.bottom, 14)
            if let id = model.packageFilter.dependencyRoot, let root = graph.neighborhood(of: id)?.node {
                HStack {
                    Text("依赖子图 · " + root.name + " " + root.version).fontWeight(.medium)
                    Spacer()
                    Button("退出子图") { model.packageFilter.dependencyRoot = nil }.buttonStyle(.link)
                }.font(.callout).padding(.horizontal, 24).padding(.bottom, 10)
            }
            if !selectedVisible, model.packageID != nil {
                HStack {
                    Text("选中实例在搜索结果之外，检查器仍保留详情。").foregroundStyle(.secondary)
                    Spacer()
                    Button("显示全部") { model.resetPackageSearch() }.buttonStyle(.link)
                }.font(.callout).padding(.horizontal, 24).padding(.bottom, 10)
            }
            if matches.isEmpty {
                if model.filtering {
                    EmptyState(title: "没有匹配的安装实例", symbol: "magnifyingglass", detail: "试试其他名称、关系或环境。")
                    Button("清除所有筛选") { model.resetPackageSearch() }.padding(.bottom, 18)
                } else if graph.report.coverage == .complete {
                    EmptyState(title: "没有安装实例", symbol: "shippingbox", detail: "所选来源已读取，未发现软件包。")
                } else {
                    EmptyState(title: graph.report.coverage == .unavailable ? "来源不可用" : "仅读取到部分记录",
                               symbol: "exclamationmark.triangle", detail: "请查看读取提示，或更换软件包来源。")
                }
            } else {
                switch model.packageMode {
                case .list: table(matches)
                case .dependencies: dependencies(matches, selectedVisible: selectedVisible)
                case .galaxy: GalaxyView(model: model, graph: graph, nodes: matches)
                }
            }
            Divider()
            footer
        }
    }

    private func table(_ nodes: [GraphNode]) -> some View {
        let metric = model.packageFilter.sizeOrder
        let sorted = metric != nil ? nodes : nodes.sorted { lhs, rhs in
            let result = lhs.name.localizedStandardCompare(rhs.name)
            return result == .orderedSame ? lhs.id < rhs.id : result == .orderedAscending
        }
        return Table(sorted, selection: selection) {
            TableColumn("软件包") { node in
                HStack(spacing: 8) {
                    Image(systemName: "shippingbox").foregroundStyle(Color.accentColor)
                    Text(node.name).fontWeight(.medium).lineLimit(1)
                }.help(node.instanceLabel)
            }.width(min: 112, ideal: 168)
            TableColumn("版本") { node in Text(node.version).lineLimit(1).help(node.version) }
                .width(min: 54, ideal: 76)
            TableColumn("来源") { node in Text(providerName(node.provider)).lineLimit(1).help(node.provider) }
                .width(min: 66, ideal: 88)
            TableColumn("环境") { node in
                Text(node.environmentTitle).lineLimit(1).help(node.environmentId ?? node.environmentTitle)
            }.width(min: 63, ideal: 100)
            TableColumn((metric ?? .own).columnTitle) { node in
                Text(graph.bytes((metric ?? .own).value(node), for: node)).monospacedDigit().lineLimit(1)
            }.width(min: 65, ideal: 85)
        }
        .accessibilityIdentifier("package-table")
    }

    private func dependencies(_ matches: [GraphNode], selectedVisible: Bool) -> some View {
        HStack(spacing: 0) {
            List(selection: selection) {
                ForEach(matches, id: \.id) { node in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(node.name).lineLimit(1).truncationMode(.middle)
                        Text(node.version + " · " + node.environmentTitle).font(.caption)
                            .foregroundStyle(.secondary).lineLimit(1)
                    }.padding(.vertical, 5).tag(node.id).help(node.instanceLabel)
                }
            }.frame(minWidth: 168, idealWidth: 190, maxWidth: 204)
            Divider()
            if let selected = model.selection, selectedVisible {
                ScrollView {
                    VStack(alignment: .leading, spacing: 19) {
                        Text(selected.node.name).font(.title2.weight(.medium))
                        if graph.declarationMissing(selected.node) {
                            Label(selected.node.missingDeclarationTitle, systemImage: "questionmark.circle")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            related("直接依赖", "arrow.up.right", selected.dependencies)
                        }
                        if !selected.unresolved.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("未解析依赖 · \(selected.unresolved.count)", systemImage: "questionmark.diamond").font(.headline)
                                Text(selected.unresolved.joined(separator: "、")).textSelection(.enabled)
                                Text("当前环境的安装记录不能唯一确认这些关系。").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        related("被这些实例依赖", "arrow.down.left", selected.dependents)
                        DisclosureGroup("全部依赖与变更影响") {
                            VStack(alignment: .leading, spacing: 14) {
                                related("依赖闭包", "arrow.triangle.branch", graph.transitiveDependencies(of: selected.node.id))
                                related("可能受影响的实例", "arrow.down.left", graph.affected(by: selected.node.id))
                                if let preview = graph.observation?.removalPreview(of: selected.node.id) {
                                    Label("移除影响预览 · 仅供复核", systemImage: "lock")
                                        .font(.headline).accessibilityIdentifier("removal-impact")
                                    Metric(title: "依赖此项的实例", value: String(preview.dependentInstanceIDs.count))
                                    Metric(title: "使用此运行时的环境", value: String(preview.runtimeClusterIDs.count))
                                    Metric(title: "同环境中的其他同名实例", value: String(preview.sameEnvironmentPeers.count))
                                    if !preview.sameEnvironmentPeers.isEmpty {
                                        Text("同一环境装有多个版本。仅凭包名无法确认目标版本。").font(.callout)
                                    }
                                    if !preview.runtimeClusterIDs.isEmpty {
                                        Text("移除该运行时可能影响整个环境。").font(.callout)
                                    }
                                    if preview.limitedEvidence {
                                        Text("只读安装记录无法覆盖所有引用。").font(.callout)
                                    }
                                }
                                Text("仅依据已解析的关系预览。未发现被依赖关系不能证明可安全卸载。")
                                    .font(.callout).foregroundStyle(.secondary)
                            }.padding(.top, 8)
                        }
                        related("重复安装", "square.on.square", selected.duplicates)
                        ForEach(selected.duplicateGroups.indices, id: \.self) { index in
                            Text(selected.duplicateGroups[index].reason.title).foregroundStyle(.secondary)
                        }
                        if let runtime = selected.runtime {
                            related("当前环境的运行时", "cpu", [runtime])
                        }
                        if !selected.providedClusters.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("为以下环境提供运行时", systemImage: "cpu").font(.headline)
                                ForEach(selected.providedClusters, id: \.id) { cluster in
                                    Text(cluster.displayName + " · \(cluster.nodeCount) 个实例")
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
            } else {
                EmptyState(title: "选择一个安装实例", symbol: "point.3.connected.trianglepath.dotted", detail: "查看已识别的依赖、重复及运行时。")
            }
        }
    }

    private func related(_ title: String, _ symbol: String, _ nodes: [GraphNode]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            Label("\(title) · \(nodes.count)", systemImage: symbol).font(.headline)
            if nodes.isEmpty { Text("未识别到此类关系").font(.callout).foregroundStyle(.secondary) }
            ForEach(nodes, id: \.id) { node in
                Button {
                    model.focusPackage(node.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(node.name).fontWeight(.medium).lineLimit(1)
                            Text(node.version + " · " + node.environmentTitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.padding(9).background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).help(node.instanceLabel)
            }
        }
    }

    private var footer: some View {
        let doc = graph.report.document
        let dependencies = doc.edges.count { $0.kind == .dependsOn }
        let duplicates = doc.edges.count - dependencies
        return HStack(spacing: 16) {
            Text("依赖 \(dependencies)")
            Text("重复关联 \(duplicates)")
            Text("运行时 \(doc.clusterLinks.count)")
            Spacer()
            if let doctor = graph.doctor {
                Button("路径检查 · \(doctor.summary.issueCount)") { model.panel = .doctor }
                    .buttonStyle(.link).disabled(model.locked)
            }
            Text("全部关系 · " + graph.report.coverage.label)
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.vertical, 13)
    }
}

struct PackageInspector: View {
    let model: WorkspaceModel

    var body: some View {
        Text("安装实例").font(.caption).foregroundStyle(.secondary)
        if let selection = model.selection {
            let node = selection.node
            VStack(alignment: .leading, spacing: 10) {
                Label(node.name, systemImage: "shippingbox").font(.title3.weight(.semibold))
                    .lineLimit(3).truncationMode(.middle).help(node.name)
                Text(node.version).font(.title2.monospaced()).textSelection(.enabled)
            }
            InspectorField("来源与环境", providerName(node.provider) + " · " + node.environmentTitle)
            if let path = node.installPath { InspectorField("安装位置", model.data?.source.display(path) ?? path) }
            if let graph = model.graph {
                VStack(spacing: 8) {
                    Metric(title: "自身占用", value: graph.bytes(node.ownBytes, for: node))
                    Metric(title: "含依赖占用", value: graph.bytes(node.closureBytes, for: node))
                    if graph.sizesRequested {
                        Metric(title: "独占", value: graph.bytes(node.exclusiveBytes, for: node))
                        Metric(title: "共享", value: graph.bytes(node.sharedBytes, for: node))
                    }
                }
                if !graph.sizesRequested {
                    Button("选择来源与测量方式…") { model.panel = .providers }.buttonStyle(.link).disabled(model.locked)
                } else if node.ownBytes == nil {
                    Label("本次未测得占用。", systemImage: "questionmark.circle").font(.callout)
                }
                if !graph.issues(for: node.id).isEmpty {
                    Button("安装路径异常") { model.panel = .doctor }.buttonStyle(.link)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("已识别关系").font(.caption).foregroundStyle(.secondary)
                Metric(title: "直接依赖", value: String(selection.dependencies.count))
                Metric(title: "被依赖", value: String(selection.dependents.count))
                Metric(title: "重复关联", value: String(selection.duplicates.count))
                if !selection.unresolved.isEmpty {
                    Metric(title: "未解析依赖", value: String(selection.unresolved.count))
                } else if model.graph?.declarationMissing(node) == true {
                    Text(node.missingDeclarationTitle).font(.callout).foregroundStyle(.secondary)
                }
                if node.isLeaf {
                    Text(node.isOrphan ? "孤立依赖" : "无已知被依赖关系").font(.callout).foregroundStyle(.secondary)
                    if model.graph?.report.coverage != .complete {
                        Text("当前关系不完整。没有已知引用也不能确认可移除。")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let runtime = selection.runtime {
                    Button("运行时 · \(runtime.name) \(runtime.version)") { model.focusPackage(runtime.id) }
                        .buttonStyle(.link).help(runtime.instanceLabel)
                }
                ForEach(selection.providedClusters, id: \.id) { cluster in
                    Label("提供运行时 · " + cluster.displayName, systemImage: "cpu").font(.callout)
                }
                ForEach(selection.duplicates.prefix(3), id: \.id) { other in
                    Button("重复 · \(other.version) · \(other.environmentTitle)") { model.focusPackage(other.id) }
                        .buttonStyle(.link).help(other.instanceLabel)
                }
            }
            Button(model.packageMode == .dependencies ? "在星图中查看" : "查看依赖关系",
                   systemImage: "point.3.connected.trianglepath.dotted") {
                model.packageMode = model.packageMode == .dependencies ? .galaxy : .dependencies
            }
            if !selection.dependencies.isEmpty && model.packageFilter.dependencyRoot != node.id {
                Button("聚焦依赖子图", systemImage: "scope") { model.focusDependencies() }
                    .buttonStyle(.link).accessibilityIdentifier("focus-dependencies")
            }
            DisclosureGroup("实例标识") {
                Text(node.id).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.font(.callout)
        } else {
            Text("选择安装实例，查看占用与关联。").foregroundStyle(.secondary)
        }
    }
}
