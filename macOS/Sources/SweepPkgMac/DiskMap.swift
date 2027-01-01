// Recursive longer-axis split ported from the SwiftSweep desktop SpaceView draft.
// Sort once, make ties stable and keep zero-byte entries available in the list.
import SwiftUI
import SweepPkgCore
import SweepPkgPresentation

struct TreemapTile: Identifiable {
    let node: DiskTreeNode
    let rect: CGRect
    var id: String { node.id }

    static func arrange(_ nodes: [DiskTreeNode], in bounds: CGRect) -> [Self] {
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        let sorted = nodes.filter { $0.physicalBytes > 0 }.sorted {
            $0.physicalBytes == $1.physicalBytes ? $0.id < $1.id : $0.physicalBytes > $1.physicalBytes
        }
        var tiles: [Self] = []
        func split(_ entries: ArraySlice<DiskTreeNode>, _ rect: CGRect) {
            guard let first = entries.first else { return }
            guard entries.count > 1 else {
                tiles.append(Self(node: first, rect: rect))
                return
            }
            let total = entries.reduce(0.0) { $0 + Double($1.physicalBytes) }
            var sum = 0.0
            var end = entries.startIndex
            repeat {
                sum += Double(entries[end].physicalBytes)
                end += 1
            } while end < entries.endIndex - 1 && sum < total / 2
            let edge: CGRectEdge = rect.width >= rect.height ? .minXEdge : .minYEdge
            let amount = max(rect.width, rect.height) * sum / total
            let (head, tail) = rect.divided(atDistance: amount, from: edge)
            split(entries[..<end], head)
            split(entries[end...], tail)
        }
        split(sorted[...], bounds)
        return tiles
    }
}

struct DiskMap: View {
    let model: WorkspaceModel
    let items: [DiskTreeNode]

    var body: some View {
        GeometryReader { proxy in
            let tiles = TreemapTile.arrange(items, in: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    let size = CGSize(width: max(0, tile.rect.width - 4), height: max(0, tile.rect.height - 4))
                    if size.width > 0, size.height > 0 {
                        MapCell(node: tile.node, size: size, selected: model.diskID == tile.id,
                                select: { model.selectDisk(tile.id) }, browse: { model.browse(tile.id) })
                            .frame(width: size.width, height: size.height)
                            .position(x: tile.rect.midX, y: tile.rect.midY)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }
}

private struct MapCell: View {
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    let node: DiskTreeNode
    let size: CGSize
    let selected: Bool
    let select: () -> Void
    let browse: () -> Void

    private var canBrowse: Bool { node.isDirectory && node.children != nil && node.isCollapsedOther != true && !node.isSymlink }
    private var value: String { desktopBytes(node.physicalBytes) }
    private var description: String { "\(node.title) · \(value) · \(node.safety.label)" }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(9, min(size.width, size.height) / 5))
        let large = size.width > 136 && size.height > 113
        shape.fill(node.safety.color.opacity(scheme == .dark ? 0.36 : 0.22).gradient)
            .overlay(alignment: .topLeading) {
                if size.width > 45, size.height > 28 {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            if size.width > 110 { Image(systemName: node.symbol) }
                            Text(node.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        }
                        .font(size.width > 132 ? .body : .caption)
                        if size.width > 90, size.height > 94 {
                            Label(node.safety.label, systemImage: node.safety.symbol)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if size.height > 60 {
                            Text(value).font(large ? .title3 : .callout)
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }.padding(large ? 14 : (size.width < 72 ? 5 : 8))
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(hovered ? 0.4 : 0),
                                   lineWidth: selected ? 2.5 : 1)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if canBrowse { browse() } else { select() } }
            .onTapGesture { select() }
            .onHover { hovered = $0 }
            .help(description + (canBrowse ? " · 双击进入目录" : ""))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(description)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction { select() }
            .accessibilityActions {
                if canBrowse { Button("进入目录", action: browse) }
            }
    }
}
