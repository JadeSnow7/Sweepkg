// GalaxyView is a native, static-by-default adaptation of SwiftSweep's package
// galaxy. Pan and zoom affect drawing only. Core cluster links end at labels.
import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

private func ecosystemColor(_ id: String) -> Color {
    switch id {
    case "homebrew_formula": .orange
    case "homebrew_cask": .purple
    case "npm": Color(red: 0.04, green: 0.68, blue: 0.48)
    case "pip": .blue
    case "gem": .red
    default: .secondary
    }
}

private extension GalaxyLayout.Link.Kind {
    var color: Color {
        switch self {
        case .dependency: .blue
        case .duplicate: .indigo
        case .runtime: .orange
        }
    }
    var dash: [CGFloat] {
        switch self {
        case .dependency: []
        case .duplicate: [6, 4]
        case .runtime: [2, 4]
        }
    }
}

struct GalaxyView: View {
    let model: WorkspaceModel
    let graph: PackageProjection
    let nodes: [GraphNode]
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @GestureState private var drag = CGSize.zero

    var body: some View {
        VStack(spacing: 8) {
            controls
            GeometryReader { proxy in
                let layout = GalaxyLayout(graph: graph.report.document, matches: nodes,
                                          selection: model.packageID, size: proxy.size)
                let selected = model.packageID
                let clusterID = model.selection?.node.clusterId
                ZStack(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        Canvas { context, _ in
                            for group in layout.groups {
                                let rect = CGRect(x: group.center.x - group.radius, y: group.center.y - group.radius,
                                                  width: group.radius * 2, height: group.radius * 2)
                                let color = ecosystemColor(group.cluster.provider)
                                context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.065)))
                                context.stroke(Path(ellipseIn: rect), with: .color(color.opacity(0.19)), lineWidth: 1)
                            }
                            for edge in layout.links {
                                draw(edge, selected: selected, cluster: clusterID, in: &context)
                            }
                        }.accessibilityHidden(true)
                        ForEach(layout.groups) { group in
                            HStack(spacing: 5) {
                                Circle().fill(ecosystemColor(group.cluster.provider)).frame(width: 7, height: 7)
                                Text(group.cluster.displayName).lineLimit(1).truncationMode(.middle)
                            }
                            .font(.caption.weight(.semibold)).padding(.horizontal, 9).padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                            .frame(maxWidth: max(90, proxy.size.width / 3 - 16))
                            .help(group.cluster.displayName)
                            .position(group.heading)
                        }
                        ForEach(layout.stars) { star in
                            StarButton(star: star, measured: graph.sizesRequested, selected: star.id == model.packageID,
                                       showLabel: star.prominent || layout.stars.count <= 8 || zoom >= 1.7) {
                                model.selectPackage(star.id)
                            }
                            .position(star.center)
                            .zIndex(star.id == model.packageID ? 2 : 1)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .scaleEffect(zoom)
                    .offset(x: pan.width + drag.width, y: pan.height + drag.height)
                    if layout.limited {
                        Text("节选 · \(layout.stars.count) 个实例，\(layout.links.count) 条关系")
                            .font(.caption).padding(7).background(.regularMaterial, in: Capsule())
                            .padding(6).allowsHitTesting(false)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .background(.quaternary.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 5)
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        let w = proxy.size.width * zoom * 0.6
                        let h = proxy.size.height * zoom * 0.6
                        pan = CGSize(width: max(-w, min(w, pan.width + value.translation.width)),
                                     height: max(-h, min(h, pan.height + value.translation.height)))
                    })
            }
            Text(graph.sizesRequested ? "点选实例查看关系 · 拖动画布平移 · 点线指向运行时所服务的环境" : "未测量占用 · 点选查看关系 · 拖动画布平移 · 点线指向运行时所服务的环境")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.bottom, 10)
        .onChange(of: model.query) { _, _ in reset() }
        .onChange(of: model.packageFilter) { _, _ in reset() }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            legend("依赖 →", .dependency)
            legend("重复", .duplicate)
            legend("运行时 →", .runtime)
            Spacer()
            ControlGroup {
                Button("缩小", systemImage: "minus") { zoom = max(0.75, zoom - 0.25) }
                    .disabled(zoom <= 0.75)
                Button("放大", systemImage: "plus") { zoom = min(2.5, zoom + 0.25) }
                    .disabled(zoom >= 2.5)
                Button("复位", systemImage: "arrow.counterclockwise") { reset() }
            }.controlGroupStyle(.automatic).labelStyle(.iconOnly)
            Text(zoom.formatted(.percent)).font(.caption).monospacedDigit().frame(width: 37)
        }
    }

    private func reset() { zoom = 1; pan = .zero }

    private func legend(_ name: String, _ kind: GalaxyLayout.Link.Kind) -> some View {
        HStack(spacing: 5) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 3))
                path.addLine(to: CGPoint(x: 22, y: 3))
            }.stroke(kind.color, style: StrokeStyle(lineWidth: 2, dash: kind.dash)).frame(width: 22, height: 6)
            Text(name).font(.caption)
        }
    }

    private func draw(_ link: GalaxyLayout.Link, selected: String?, cluster: String?, in context: inout GraphicsContext) {
        let active = link.from.id == selected || link.targetID == selected ||
            (link.kind == .runtime && link.targetID == cluster)
        let x = link.end.x - link.from.center.x
        let y = link.end.y - link.from.center.y
        let length = hypot(x, y)
        guard length > link.from.radius + link.inset else { return }
        var dx = x / length, dy = y / length
        let origin = link.from.center
        var path = Path()
        let end: CGPoint
        if link.kind == .runtime {
            // Aim at the rim of the environment label. A direct line can hide
            // the arrowhead under the label or pass through a dependency star.
            let vertical: CGFloat = y < 0 ? -1 : 1
            let offset = abs(x) < 32 ? min(62, length * 0.46) : x * 0.37
            let first = CGPoint(x: origin.x + offset, y: origin.y + y * 0.24)
            let magnitude = hypot(offset, y * 0.24)
            path.move(to: CGPoint(x: origin.x + offset * link.from.radius / magnitude,
                                  y: origin.y + y * 0.24 * link.from.radius / magnitude))
            end = CGPoint(x: link.end.x, y: link.end.y - vertical * (link.inset + 2))
            let bend = abs(x) < 32 ? offset * 0.46 : 0
            let rise = vertical * min(42, length * 0.35)
            let last = CGPoint(x: end.x + bend, y: end.y - rise)
            dx = -bend / hypot(bend, rise)
            dy = rise / hypot(bend, rise)
            path.addCurve(to: end, control1: first, control2: last)
        } else {
            path.move(to: CGPoint(x: origin.x + dx * link.from.radius, y: origin.y + dy * link.from.radius))
            end = CGPoint(x: link.end.x - dx * link.inset, y: link.end.y - dy * link.inset)
            path.addLine(to: end)
        }
        let color = link.kind.color.opacity(active ? 0.95 : 0.42)
        context.stroke(path, with: .color(color),
                       style: StrokeStyle(lineWidth: active ? 2.2 : 1.4, lineCap: .round, dash: link.kind.dash))
        if link.kind != .duplicate {
            var head = Path()
            head.move(to: end)
            head.addLine(to: CGPoint(x: end.x - dx * 7 + dy * 3.5, y: end.y - dy * 7 - dx * 3.5))
            head.addLine(to: CGPoint(x: end.x - dx * 7 - dy * 3.5, y: end.y - dy * 7 + dx * 3.5))
            head.closeSubpath()
            context.fill(head, with: .color(color))
        }
    }
}

private struct StarButton: View {
    let star: GalaxyLayout.Star
    let measured: Bool
    let selected: Bool
    let showLabel: Bool
    let select: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: select) {
            Circle().fill(ecosystemColor(star.node.provider).gradient)
                .frame(width: star.radius * 2, height: star.radius * 2)
                .overlay {
                    if measured && star.node.ownBytes == nil { Text("?").font(.caption.bold()).foregroundStyle(.white) }
                }
                .padding(3)
                .overlay {
                    Circle().stroke(selected ? Color.accentColor : Color.primary.opacity(hovered ? 0.6 : 0),
                                    lineWidth: selected ? 2.5 : 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if selected || showLabel || hovered {
                Text(star.node.name).font(.caption.weight(selected ? .semibold : .regular))
                    .lineLimit(1).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize().offset(y: 20).allowsHitTesting(false)
            }
        }
        .onHover { hovered = $0 }
        .help(star.node.instanceLabel + " · " + (measured ? desktopBytes(star.node.ownBytes) : "未测量"))
        .accessibilityLabel(star.node.instanceLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("star-" + star.id)
    }
}
