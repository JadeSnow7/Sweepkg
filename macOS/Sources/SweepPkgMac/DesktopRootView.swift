// SwiftSweep DesktopRootView's navigation and source controls, adapted for a
// permanent inspector and opt-in Core reads. Original files remain untouched.
import SwiftUI
import SweepPkgCore

struct DesktopRootView: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
        NavigationSplitView {
            List(DesktopPage.allCases, selection: Binding<DesktopPage?>(
                get: { model.page }, set: { if let page = $0 { model.page = page } }
            )) { item in
                Label(item.rawValue, systemImage: item.symbol)
                    .padding(.vertical, 6).tag(item)
                    .accessibilityIdentifier("page-" + item.id.rawValue)
            }
            .navigationTitle("SweepPkg")
            .navigationSplitViewColumnWidth(min: 158, ideal: 180, max: 212)
            .safeAreaInset(edge: .bottom) { sourceLabel }
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let message = model.message { notice(message) }
                    content
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
                Divider()
                inspector
            }
            .navigationTitle(model.page.rawValue)
            .toolbar { toolbar }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(item: $model.panel, onDismiss: { model.closeReview() }) { panel in
            switch panel {
            case .coverage: CoveragePanel(model: model)
            case .providers: ProviderPanel(model: model)
            case .comparison: ComparisonPanel(model: model)
            case .estimate: if let estimate = model.estimateResult { EstimatePanel(model: model, result: estimate) }
            case .spaceSettings: SpaceSettingsPanel(model: model)
            case .doctor:
                if let document = model.graph?.doctor { PackageDiagnostics(model: model, document: document) }
            case .review: ReviewPanel(model: model).interactiveDismissDisabled()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let data = model.data {
            switch model.page {
            case .overview: OverviewView(model: model, data: data)
            case .space:
                if let space = data.space { SpaceView(model: model, space: space) }
                else { chooseSpace }
            case .packages:
                if let graph = data.packages { PackageBrowserView(model: model, graph: graph) }
                else { choosePackages }
            }
        } else if let busy = model.busy {
            ProgressView(busy).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { chooseSpace }
    }

    private var chooseSpace: some View {
        ContentUnavailableView {
            Label(model.data?.folderFailure == nil ? "选择开发目录" : "开发目录不可用", systemImage: "folder")
        } description: {
            Text(model.data?.folderFailure ?? "查看所选项目的占用、风险和清理预览。")
        } actions: {
            Button("选择文件夹…") { model.pickFolder() }.disabled(model.locked)
        }
    }

    private var choosePackages: some View {
        ContentUnavailableView {
            Label("选择软件包来源", systemImage: "shippingbox")
        } description: {
            Text(model.data?.packageFailure ?? "软件包按安装实例和环境显示。")
        } actions: {
            Button("选择来源…") { model.panel = .providers }.disabled(model.locked)
        }
    }

    private var sourceLabel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(model.isExample ? "示例数据" : "本机 · 只读",
                  systemImage: model.isExample ? "sparkles" : "desktopcomputer").font(.headline)
            if let folder = model.data?.source.folder {
                Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            Text("SweepPkg \(SweepPkgVersion.current)").font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch model.page {
                case .overview: OverviewInspector(model: model)
                case .space: DiskInspector(model: model)
                case .packages: PackageInspector(model: model)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(22)
            .id(model.page)
        }
        .frame(width: 264)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("检查器")
    }

    private func notice(_ text: String) -> some View {
        HStack {
            Label(text, systemImage: "info.circle").lineLimit(3)
            Spacer()
            Button("关闭提示", systemImage: "xmark") { model.message = nil }
                .labelStyle(.iconOnly).buttonStyle(.plain)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .status) {
            if let busy = model.busy {
                HStack { ProgressView().controlSize(.small); Text(busy) }
            } else {
                Label(model.isExample ? "示例模式" : "只读模式", systemImage: model.isExample ? "sparkles" : "lock")
                    .labelStyle(.titleAndIcon).font(.callout).foregroundStyle(.secondary).fixedSize()
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if let count = model.data?.gapCount, count > 0 {
                Button("读取提示 · \(count)", systemImage: "exclamationmark.triangle") { model.panel = .coverage }
                    .help("查看未能完整读取的范围与原因").disabled(model.locked)
            }
            Menu("数据来源", systemImage: "folder.badge.gearshape") {
                Button("选择文件夹…", systemImage: "folder") { model.pickFolder() }
                if !model.isExample, model.data?.source.folder != nil {
                    Button("断开开发目录", systemImage: "folder.badge.minus") { model.choose(folder: nil) }
                }
                Button("读取本机软件包…", systemImage: "shippingbox") { model.panel = .providers }
                Divider()
                Button("将当前软件包记录设为基线", systemImage: "pin") { model.pinBaseline() }
                    .disabled(model.graph == nil || model.graph?.report.coverage == .unavailable)
                Button("快照与复测…", systemImage: "doc.on.doc") { model.panel = .comparison }
                Divider()
                Button("载入新示例", systemImage: "sparkles") { model.load() }
            }.disabled(model.locked).help("选择文件夹、软件包来源或重置示例")
            if model.busy != nil {
                Button("取消读取", systemImage: "xmark.circle") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("重新读取", systemImage: "arrow.clockwise") { model.reload() }
                    .keyboardShortcut("r").disabled(model.locked)
                    .help("重新读取当前范围").accessibilityIdentifier("reload-current")
            }
        }
    }
}

private struct CoveragePanel: View {
    let model: WorkspaceModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("读取提示").font(.title2.weight(.semibold))
            Text("保留已经取得的结果。未测量的值显示为未知。").foregroundStyle(.secondary)
            List {
                if let data = model.data {
                    if let failure = data.folderFailure { Section("开发目录不可用") { Text(failure) } }
                    if let failure = data.packageFailure { Section("软件包不可用") { Text(failure) } }
                    gaps("磁盘", data.space?.disk.report.gaps ?? [], source: data.source)
                    gaps("项目", data.space?.inventory.report.gaps ?? [], source: data.source)
                    gaps("软件包", data.packages?.report.gaps ?? [], source: data.source)
                }
            }
            HStack { Spacer(); Button("完成") { model.panel = nil }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 590, height: 400)
    }

    private func explanation(_ gap: ResourceReportGap, source: WorkspaceSource) -> String {
        switch gap.code {
        case "package_size_unavailable": "无法测量此实例的磁盘占用。"
        case "package_size_estimated": "占用为估算值，无法完整测量。"
        case "provider_unavailable": "未找到所选来源。请检查安装目录或切换读取方式。"
        case "dependency_metadata_unavailable": "该实例缺少可用的依赖声明。"
        case "mount_skipped": "已跳过目录内挂载的其他卷。"
        case "unresolved_dependency": "安装记录中有依赖未能在同一环境解析，可在依赖页查看详情。"
        default: source.display(gap.reason)
        }
    }

    @ViewBuilder private func gaps(_ title: String, _ items: [ResourceReportGap], source: WorkspaceSource) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items.indices, id: \.self) { index in
                    let gap = items[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(source.display(gap.subject)).fontWeight(.medium)
                        Text(explanation(gap, source: source))
                        Text(gap.code).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }.textSelection(.enabled).padding(.vertical, 5)
                }
            }
        }
    }
}

private struct ProviderPanel: View {
    let model: WorkspaceModel
    @State private var ids: Set<String> = []
    @State private var providers: [String] = []
    @State private var metadataOnly = true
    @State private var includeSizes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("读取本机软件包").font(.title2.weight(.semibold))
            Picker("读取方式", selection: $metadataOnly) {
                Text("标准安装记录").tag(true)
                Text("当前环境工具").tag(false)
            }.pickerStyle(.segmented)
                .onChange(of: metadataOnly) { _, enabled in
                    if enabled { ids.formIntersection(LocalPackageInventory.providers) }
                }
            Text(metadataOnly ? "读取标准安装前缀中的收据与包清单。不启动包管理器，不查询运行进程。"
                              : "仅在选择后运行所选来源的本机查询命令。仅读取当前环境，不载入登记簿。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(metadataOnly ? LocalPackageInventory.providers : providers, id: \.self) { id in
                Toggle(providerName(id), isOn: Binding(get: { ids.contains(id) }, set: { enabled in
                    if enabled { ids.insert(id) } else { ids.remove(id) }
                })).accessibilityIdentifier("source-" + id)
            }
            Divider()
            Toggle("测量安装目录占用", isOn: $includeSizes)
            Text("按需递归统计安装目录。软件包较多时会增加读取时间。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { model.panel = nil }.keyboardShortcut(.cancelAction)
                Button(ids.isEmpty ? "停用软件包来源" : "读取所选来源") { model.choose(providers: ids.sorted(), metadataOnly: metadataOnly, includeSizes: includeSizes) }
                    .disabled(ids.isEmpty && model.data?.source.providers.isEmpty != false)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(26).frame(width: 428)
        .task {
            let current = model.data?.source
            metadataOnly = current?.options.metadataOnly ?? true
            includeSizes = current?.options.includeSizes ?? false
            ids = Set(model.isExample ? LocalPackageInventory.providers : current?.providers ?? [])
            providers = await PackageScanner.shared.availableProviderIDs()
        }
    }
}
