// Adapted from SwiftSweep's DesktopRootView, SpaceView and PackageBrowserView.
// Desktop colors are presentation only. Grades and measurements come from Core.
import SwiftUI
import SweepPkgCore

func desktopBytes(_ value: Int64?) -> String {
    guard let value else { return "未知" }
    if value == 0 { return "0 B" }
    return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

func providerName(_ id: String) -> String {
    switch id {
    case "homebrew_formula": "Homebrew"
    case "homebrew_cask": "Cask"
    case "pip": "Python · pip"
    case "gem": "Ruby · gem"
    case "cargo": "Rust · Cargo"
    case "uv_tool": "uv Tools"
    default: id
    }
}

extension ResourceCoverage {
    var label: String {
        switch self {
        case .complete: "完整"
        case .partial: "部分数据"
        case .unavailable: "无法读取"
        }
    }
}

extension SafetyGrade {
    var label: String {
        switch self {
        case .safe: "低风险"
        case .caution: "需检查"
        case .protected: "已保护"
        }
    }

    var symbol: String {
        switch self {
        case .safe: "checkmark.shield"
        case .caution: "exclamationmark.circle"
        case .protected: "lock"
        }
    }

    var color: Color {
        switch self {
        case .safe: Color(red: 0.04, green: 0.68, blue: 0.69)
        case .caution: .indigo
        case .protected: .gray
        }
    }
}

extension DiskCategory {
    var title: String {
        switch self {
        case .general: "一般文件和目录"
        case .package: "已安装软件包"
        case .packageCache: "软件包缓存"
        case .aiCache: "AI 缓存"
        case .aiData: "AI 数据"
        case .buildArtifact: "构建产物"
        case .gitWorktree: "Git 工作树"
        case .gitObject: "Git 对象"
        }
    }
}

extension DiskTreeNode {
    var title: String {
        if let count = collapsedCount { return "其他 · \(count) 项" }
        return name
    }

    var kindLabel: String {
        if isCollapsedOther == true { return "折叠汇总" }
        if isSymlink { return "符号链接" }
        if category == .general { return isDirectory ? "目录" : "文件" }
        return category.title
    }

    var symbol: String {
        if isCollapsedOther == true { return "square.grid.3x3" }
        if isSymlink { return "link" }
        if !isDirectory { return "doc" }
        switch category {
        case .general: return "folder"
        case .buildArtifact: return "hammer"
        case .gitObject, .gitWorktree: return "point.3.connected.trianglepath.dotted"
        default: return "shippingbox"
        }
    }
}

struct RiskLabel: View {
    let grade: SafetyGrade
    var body: some View {
        Label(grade.label, systemImage: grade.symbol)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(grade.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            .fixedSize()
    }
}

struct RiskLegend: View {
    var body: some View {
        HStack(spacing: 16) {
            ForEach([SafetyGrade.safe, .caution, .protected], id: \.self) { grade in
                HStack(spacing: 5) {
                    Circle().fill(grade.color).frame(width: 8, height: 8)
                    Text(grade.label)
                }
            }
        }.font(.caption)
    }
}

struct InspectorField: View {
    let title: String
    let value: String
    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Metric: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium).monospacedDigit().textSelection(.enabled)
        }.font(.callout)
    }
}

struct ContentHeading<M: CaseIterable & Hashable & RawRepresentable>: View
where M.RawValue == String, M.AllCases: RandomAccessCollection {
    let title: String
    let value: String
    @Binding var mode: M

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(value).font(.system(size: 32, weight: .medium, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            Spacer()
            Picker("显示方式", selection: $mode) {
                ForEach(M.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 212)
        }.padding(.horizontal, 24).padding(.vertical, 18)
    }
}

struct EmptyState: View {
    let title: String
    let symbol: String
    let detail: String
    var body: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(detail))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ReviewButton: View {
    let model: WorkspaceModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.isExample {
                Text("仅预览，不查询进程或修改文件。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("清理预览", systemImage: "checklist") { model.preview() }
                .disabled(model.space == nil || model.locked)
                .help("读取整个所选目录的计划与排除原因。预览不会删除文件。")
                .accessibilityIdentifier("preview")
        }
    }
}
