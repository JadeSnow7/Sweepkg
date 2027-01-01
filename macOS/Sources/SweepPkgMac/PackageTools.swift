import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

extension PackageProjection {
    func bytes(_ value: Int64?, for node: GraphNode) -> String {
        guard sizesRequested else { return "未测量" }
        return (estimated(node.id) && value != nil ? "约 " : "") + desktopBytes(value)
    }

    func declarationMissing(_ node: GraphNode) -> Bool {
        guard let observation else { return true }
        return observation.metadata.byInstanceId[node.id] == nil
    }
}

private extension PackageFilter.Category {
    var title: String {
        switch self {
        case .all: "全部实例"
        case .duplicates: "重复安装"
        case .leaves: "无已知被依赖关系"
        case .orphans: "孤立依赖"
        case .unresolved: "含未解析依赖"
        case .unknownSize: "无占用数据"
        case .broken: "安装路径异常"
        }
    }
}

extension PathIssue.Kind {
    var title: String {
        switch self {
        case .brokenSymlink: "失效的符号链接"
        case .missingInstallPath: "找不到安装目录"
        case .missingExecutable: "找不到工具"
        case .missingRootPath: "找不到环境目录"
        case .unsupportedTarget: "不支持检查此目标"
        }
    }
}

extension DuplicateGroup.Reason {
    var title: String {
        switch self {
        case .multiVersion: "同一来源的多个版本"
        case .crossEnvironment: "多个环境中的安装实例"
        case .crossEcosystem: "不同生态中的同名包，需自行核对用途"
        }
    }
}

extension SizeSortMetric {
    var columnTitle: String {
        switch self {
        case .own: "自身占用"
        case .exclusive: "独占空间"
        case .closure: "含依赖占用"
        }
    }

    func value(_ node: GraphNode) -> Int64? {
        switch self {
        case .own: node.ownBytes
        case .exclusive: node.exclusiveBytes
        case .closure: node.closureBytes
        }
    }
}

struct PackageFilters: View {
    @State private var editingLimit = false
    @State private var limit = ""
    @Bindable var model: WorkspaceModel
    let graph: PackageProjection

    var body: some View {
        Menu {
            Picker("搜索方式", selection: $model.packageFilter.searchMode) {
                Text("名称、版本、来源或环境").tag(PackageFilter.SearchMode.allFields)
                Text("名称包含 · search").tag(PackageFilter.SearchMode.nameContains)
                Text("名称匹配 · size / deps").tag(PackageFilter.SearchMode.exactName)
            }
            if graph.sizesRequested {
                Picker("列表排序", selection: $model.packageFilter.sizeOrder) {
                    Text("名称").tag(SizeSortMetric?.none)
                    ForEach(SizeSortMetric.allCases, id: \.self) { metric in
                        Text(metric.columnTitle + "从大到小").tag(Optional(metric))
                    }
                }
                if model.packageFilter.sizeOrder != nil {
                    Button(model.packageFilter.sizeLimit.map { "显示前 \($0) 项…" } ?? "限制显示数量…") {
                        limit = String(model.packageFilter.sizeLimit ?? 10)
                        editingLimit = true
                    }
                    if model.packageFilter.sizeLimit != nil {
                        Button("取消数量限制") { model.packageFilter.sizeLimit = nil }
                    }
                }
            }
            Picker("关系与状态", selection: $model.packageFilter.category) {
                ForEach(PackageFilter.Category.allCases, id: \.self) { category in
                    Text(category.title).tag(category).disabled(category == .broken && graph.doctor == nil)
                }
            }.pickerStyle(.inline)
            Picker("软件包来源", selection: $model.packageFilter.provider) {
                Text("全部来源").tag(String?.none)
                ForEach(graph.observation?.results ?? [], id: \.providerID) { source in
                    Text(providerName(source.providerID)).tag(Optional(source.providerID))
                }
            }
            Picker("环境", selection: $model.packageFilter.cluster) {
                Text("全部环境").tag(String?.none)
                ForEach(graph.report.document.clusters, id: \.id) { group in
                    Text(group.displayName).tag(Optional(group.id))
                }
            }
            Divider()
            Button("清除所有筛选") { model.resetPackageSearch() }.disabled(!model.filtering)
        } label: {
            Label(model.packageFilter == PackageFilter() ? "筛选" : "已筛选",
                  systemImage: model.packageFilter == PackageFilter()
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }.fixedSize().help("按来源、环境、依赖关系或占用筛选。保留选中实例。")
        .alert("按占用显示前几项", isPresented: $editingLimit) {
            TextField("正整数", text: $limit)
            Button("取消", role: .cancel) {}
            Button("应用") { model.packageFilter.sizeLimit = Int(limit) }.disabled((Int(limit) ?? 0) < 1)
        } message: {
            Text("先筛选并排序，再限制列表、依赖与星图中的实例数。汇总仍覆盖全部安装记录。")
        }
    }
}

struct PackageDiagnostics: View {
    let model: WorkspaceModel
    let document: DoctorDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("安装路径检查").font(.title2.weight(.semibold))
            Text("\(document.summary.checkedEnvironments) 个环境 · \(document.summary.checkedPackages) 个安装实例 · \(document.summary.issueCount) 个异常")
            if document.issues.isEmpty {
                ContentUnavailableView("未发现路径异常", systemImage: "checkmark.circle",
                    description: Text("仅检查本次读取到的安装位置、工具和环境目录。"))
            } else {
                List(document.issues.indices, id: \.self) { index in
                    let item = document.issues[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(providerName(item.provider) + " · " + item.issue.title).font(.headline)
                        Text(model.data?.source.display(item.path) ?? item.path).textSelection(.enabled)
                        if let id = item.instanceId {
                            Button("查看安装实例") {
                                model.panel = nil
                                model.resetPackageSearch()
                                model.page = .packages
                                model.selectPackage(id)
                            }.buttonStyle(.link)
                        }
                    }.padding(.vertical, 5)
                }
            }
            HStack { Spacer(); Button("完成") { model.panel = nil }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 588, height: 410)
    }
}
