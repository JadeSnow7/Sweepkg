// The segmented occupancy bar and shortcuts follow SwiftSweep OverviewView.
// Use Core's disjoint physical byte counts rather than adding resource-group totals.
import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

struct OverviewView: View {
    let model: WorkspaceModel
    let data: WorkspaceData

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("概览").font(.system(size: 28, weight: .semibold))
                    Text(model.isExample ? "浏览示例项目 Orchid 与两套 npm 环境，或从上方选择本机来源。" : "当前来源只读，可查看占用、依赖和清理建议。")
                        .foregroundStyle(.secondary)
                }
                if let space = data.space {
                    occupancy(space)
                    largest(space)
                } else {
                    if let failure = data.folderFailure {
                        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                    Button("选择开发目录…", systemImage: "folder") { model.pickFolder() }
                }
                Divider()
                packages
                if !model.isExample, let observation = data.packages?.observation {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(data.source.options.metadataOnly ? "标准安装记录" : "当前环境工具").font(.headline)
                            Spacer()
                            Button("选择来源…") { model.panel = .providers }.buttonStyle(.link).disabled(model.locked)
                        }
                        ForEach(observation.results, id: \.providerID) { result in
                            HStack {
                                Label(providerName(result.providerID), systemImage: "shippingbox")
                                Spacer()
                                Text(result.readStatus).foregroundStyle(.secondary)
                                Text(result.status == .ok || !result.packages.isEmpty ? "\(result.packages.count) 个实例" : "—")
                                    .monospacedDigit().frame(width: 82, alignment: .trailing)
                            }
                        }
                        if let measured = observation.sizes {
                            Divider()
                            Metric(title: "已测安装占用", value: desktopBytes(observation.measuredBytes()))
                            Text("测得 \(measured.summary.measuredPackages) 个实例 · 未测得 \(measured.summary.unknownPackages) 个")
                                .font(.callout).foregroundStyle(.secondary)
                            ForEach(measured.byProvider, id: \.provider) { source in
                                Metric(title: providerName(source.provider), value: desktopBytes(observation.measuredBytes(for: source.provider)))
                            }
                        } else {
                            Text("尚未测量安装目录占用，可在「选择来源」中开启。").font(.callout).foregroundStyle(.secondary)
                        }
                    }.padding(.bottom, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(26)
        }
    }

    private func occupancy(_ space: SpaceData) -> some View {
        let stats = space.disk.report.document.summary
        let segments: [(grade: SafetyGrade, bytes: Int64)] = [
            (.safe, stats.reclaimableBytes), (.caution, stats.cautionBytes),
            (.protected, max(0, stats.totalPhysicalBytes - stats.reclaimableBytes - stats.cautionBytes)),
        ]
        let nonzero = segments.filter { $0.bytes > 0 }
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(desktopBytes(stats.totalPhysicalBytes))
                    .font(.system(size: 40, weight: .medium, design: .rounded)).monospacedDigit()
                Text("物理占用").foregroundStyle(.secondary)
                Spacer()
                Button("开发空间", systemImage: "arrow.right") { model.page = .space }
            }
            if !nonzero.isEmpty {
                GeometryReader { proxy in
                    let width = max(0, proxy.size.width - CGFloat(nonzero.count - 1) * 3)
                    HStack(spacing: 3) {
                        ForEach(nonzero, id: \.grade) { item in
                            RoundedRectangle(cornerRadius: 5).fill(item.grade.color.gradient)
                                .frame(width: width * CGFloat(item.bytes) / CGFloat(max(stats.totalPhysicalBytes, 1)))
                                .accessibilityLabel(item.grade.label + " " + desktopBytes(item.bytes))
                                .help(item.grade.label + " · " + desktopBytes(item.bytes))
                        }
                    }
                }.frame(height: 34)
                HStack(spacing: 10) {
                    ForEach(segments, id: \.grade) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Circle().fill(item.grade.color).frame(width: 8, height: 8)
                                Text(item.grade.label).font(.callout)
                            }
                            Text(desktopBytes(item.bytes)).monospacedDigit().font(.headline)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                Text(space.isComplete ? "本次读取未发现占用。" : "读取不完整，请查看提示。")
            }
        }
        .padding(20).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 14))
    }

    private func largest(_ space: SpaceData) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("占用较大的项目内容").font(.headline)
            ForEach(Array((space.root.children ?? []).filter { $0.isCollapsedOther != true }.prefix(4))) { item in
                Button {
                    model.reveal(item.id)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.symbol).frame(width: 23).foregroundStyle(.secondary)
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        RiskLabel(grade: item.safety)
                        Text(desktopBytes(item.physicalBytes)).monospacedDigit().frame(width: 86, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }.padding(.vertical, 2).contentShape(Rectangle())
                }.buttonStyle(.plain).help("在分块图中显示 \(item.name)")
            }
        }
    }

    private var packages: some View {
        HStack {
            VStack(alignment: .leading, spacing: 7) {
                Text("软件包").font(.headline)
                if let graph = data.packages?.report.document {
                    Text("\(graph.nodes.count) 个安装实例 · \(graph.clusters.count) 个环境 · \(graph.summary.duplicateGroupCount) 组重复")
                        .foregroundStyle(.secondary)
                } else { Text(data.packageFailure ?? "尚未选择软件包来源。").foregroundStyle(.secondary) }
            }
            Spacer()
            if data.packages != nil {
                Button("查看软件包", systemImage: "arrow.right") { model.page = .packages }
            } else {
                Button("读取本机软件包…") { model.panel = .providers }.disabled(model.locked)
            }
        }
    }
}

struct OverviewInspector: View {
    let model: WorkspaceModel
    var body: some View {
        if let data = model.data {
            Text("本次读取").font(.caption).foregroundStyle(.secondary)
            Label(model.isExample ? "合成示例" : "本机只读", systemImage: model.isExample ? "sparkles" : "lock")
                .font(.title3.weight(.semibold))
            if let space = data.space {
                InspectorField("开发目录", data.source.display(space.root.path))
                VStack(spacing: 9) {
                    Metric(title: "磁盘", value: space.disk.report.coverage.label)
                    Metric(title: "项目", value: space.inventory.report.coverage.label)
                    Metric(title: "文件", value: String(space.root.fileCount))
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("预计即时可回收").font(.caption).foregroundStyle(.secondary)
                    Text(desktopBytes(space.disk.report.document.spaceAccounting.estimatedImmediateReclaimBytes))
                        .font(.system(size: 26, weight: .medium, design: .rounded)).monospacedDigit()
                    Text("按低风险范围估算，实际变化需复测。").font(.caption).foregroundStyle(.secondary)
                }
                ReviewButton(model: model)
                if !model.isExample { ObservationDetails(space: space, source: data.source) }
            }
            if let graph = data.packages?.report {
                Divider()
                Metric(title: "软件包", value: graph.coverage.label)
                if !model.isExample, let time = try? Date(graph.document.generatedAt, strategy: .iso8601) {
                    Metric(title: "记录时间", value: time.formatted(date: .omitted, time: .standard))
                }
                Button("快照与复测…", systemImage: "doc.on.doc") { model.panel = .comparison }
                    .buttonStyle(.link).disabled(model.locked)
                if graph.coverage != .complete {
                    Button("查看读取提示", systemImage: "exclamationmark.triangle") { model.panel = .coverage }
                        .buttonStyle(.link).disabled(model.locked)
                }
            }
            if model.isExample {
                Text("仅演示项目内的一次性测试文件可在确认后移除。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Every value here comes from the current folder observation. Expanding
/// a section never makes an additional filesystem or process query.
private struct ObservationDetails: View {
    let space: SpaceData
    let source: WorkspaceSource

    var body: some View {
        let disk = space.disk.report.document
        let inventory = space.inventory.report.document
        let footprint = inventory.spaceAccounting
        DisclosureGroup("磁盘分类与卷读数") {
            VStack(alignment: .leading, spacing: 9) {
                Metric(title: "逻辑大小", value: desktopBytes(disk.summary.totalLogicalBytes))
                ForEach(disk.byCategory, id: \.category) { row in
                    Metric(title: row.category.title, value: desktopBytes(row.physicalBytes))
                }
                if disk.volumeDiagnostics.isEmpty {
                    Text("未取得卷容量。").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(disk.volumeDiagnostics, id: \.mountPoint) { volume in
                    Divider()
                    InspectorField("所在卷", source.display(volume.mountPoint))
                    Metric(title: "文件系统", value: volume.fileSystemType ?? "未知")
                    Metric(title: "总容量", value: desktopBytes(volume.totalBytes))
                    Metric(title: "当时可用", value: desktopBytes(volume.availableBytes))
                }
                Text("容量是读取时的卷统计，不能用来确认清理效果。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.top, 6)
        }
        DisclosureGroup("项目占用与共享") {
            VStack(alignment: .leading, spacing: 9) {
                Metric(title: "项目数", value: String(inventory.summary.projectCount))
                Metric(title: "按路径累计", value: desktopBytes(footprint.pathBytes))
                Metric(title: "去重后占用", value: desktopBytes(footprint.stableFootprintBytes))
                Metric(title: "私有分配", value: desktopBytes(footprint.privateBytes))
                Metric(title: "可回收共享分配", value: desktopBytes(footprint.reclaimableSharedBytes))
                Metric(title: "仍被引用", value: desktopBytes(footprint.retainedSharedBytes))
                Metric(title: "未解析分配", value: desktopBytes(footprint.unresolvedBytes))
                Text("覆盖整个开发目录。多个分组可能引用同一文件，不能直接合计。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.top, 6)
        }
    }
}

private extension PackageScanResult {
    var readStatus: String {
        switch status {
        case .ok: isComplete ? (packages.isEmpty ? "未发现安装实例" : "读取完成") : "部分数据"
        case .failed: "读取失败"
        case .notInstalled: "来源不可用"
        }
    }
}
