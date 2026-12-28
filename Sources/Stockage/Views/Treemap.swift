import StockageCore
import SwiftUI

/// Squarified treemap layout (Bruls, Huizing & van Wijk): rectangles stay
/// close to squares, which keeps big items easy to spot and click.
enum Squarify {
    /// `values` must be sorted from largest to smallest.
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return result }
        let scale = rect.width * rect.height / total
        let areas = values.map { $0 * scale }

        var remaining = rect
        var start = 0
        while start < areas.count {
            let side = min(remaining.width, remaining.height)
            var end = start + 1
            var rowSum = areas[start]
            var worst = worstRatio(sum: rowSum, largest: areas[start], smallest: areas[start], side: side)
            while end < areas.count {
                let candidateSum = rowSum + areas[end]
                let candidate = worstRatio(sum: candidateSum, largest: areas[start], smallest: areas[end], side: side)
                if candidate > worst { break }
                rowSum = candidateSum
                worst = candidate
                end += 1
            }

            if remaining.width >= remaining.height {
                let width = rowSum / remaining.height
                var y = remaining.minY
                for index in start..<end {
                    let height = areas[index] / width
                    result[index] = CGRect(x: remaining.minX, y: y, width: width, height: height)
                    y += height
                }
                remaining = CGRect(x: remaining.minX + width, y: remaining.minY,
                                   width: max(0, remaining.width - width), height: remaining.height)
            } else {
                let height = rowSum / remaining.width
                var x = remaining.minX
                for index in start..<end {
                    let width = areas[index] / height
                    result[index] = CGRect(x: x, y: remaining.minY, width: width, height: height)
                    x += width
                }
                remaining = CGRect(x: remaining.minX, y: remaining.minY + height,
                                   width: remaining.width, height: max(0, remaining.height - height))
            }
            start = end
        }
        return result
    }

    private static func worstRatio(sum: Double, largest: Double, smallest: Double, side: Double) -> Double {
        guard sum > 0, smallest > 0 else { return .infinity }
        let side2 = side * side
        let sum2 = sum * sum
        return max(side2 * largest / sum2, sum2 / (side2 * smallest))
    }
}

enum TreemapPalette {
    static let colors: [Color] = [
        Color(red: 0.26, green: 0.55, blue: 0.95), // blue
        Color(red: 0.40, green: 0.77, blue: 0.47), // green
        Color(red: 0.95, green: 0.65, blue: 0.33), // orange
        Color(red: 0.47, green: 0.78, blue: 0.94), // sky
        Color(red: 0.43, green: 0.42, blue: 0.84), // indigo
        Color(red: 0.90, green: 0.37, blue: 0.46), // raspberry
        Color(red: 0.96, green: 0.80, blue: 0.33), // yellow
        Color(red: 0.71, green: 0.45, blue: 0.85), // purple
        Color(red: 0.45, green: 0.79, blue: 0.77), // teal
        Color(red: 0.91, green: 0.38, blue: 0.33), // red
        Color(red: 0.67, green: 0.58, blue: 0.47), // brown
        Color(red: 0.56, green: 0.56, blue: 0.60), // gray
    ]

    static func color(at index: Int) -> Color { colors[index % colors.count] }
}

struct TreemapEntry: Identifiable {
    let id: URL
    let name: String
    let size: Int64
    let color: Color
}

/// One level of a folder, each item in its own color, like the list beside it.
struct TreemapView: View {
    let entries: [TreemapEntry]
    let selection: Set<URL>
    @Binding var hovered: URL?
    let onSelect: (URL) -> Void
    let onOpen: (URL) -> Void

    var body: some View {
        GeometryReader { geometry in
            let shown = Array(entries.prefix(250))
            let rects = Squarify.layout(shown.map { Double($0.size) }, in: CGRect(origin: .zero, size: geometry.size))
            let tiles = Array(zip(shown, rects))
            Canvas { context, _ in
                for (entry, rect) in tiles {
                    draw(entry, in: rect, context: &context)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = hit(tiles, point)
                case .ended: hovered = nil
                }
            }
            .gesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in if let id = hit(tiles, value.location) { onOpen(id) } }
                    .exclusively(before: SpatialTapGesture()
                        .onEnded { value in if let id = hit(tiles, value.location) { onSelect(id) } })
            )
            .contextMenu {
                if let hovered {
                    ItemActions(urls: selection.contains(hovered) ? Array(selection) : [hovered])
                }
            }
        }
    }

    private func hit(_ tiles: [(TreemapEntry, CGRect)], _ point: CGPoint) -> URL? {
        tiles.first { $0.1.contains(point) }?.0.id
    }

    private func draw(_ entry: TreemapEntry, in frame: CGRect, context: inout GraphicsContext) {
        let rect = frame.insetBy(dx: 2, dy: 2)
        guard rect.width > 1, rect.height > 1 else { return }
        let radius = min(10, rect.width / 4, rect.height / 4)
        let shape = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        let top = entry.color.mix(with: .white, by: 0.14)
        context.fill(shape, with: .linearGradient(Gradient(colors: [top, entry.color]),
                                                  startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                                  endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        if hovered == entry.id {
            context.fill(shape, with: .color(.white.opacity(0.12)))
        }
        if selection.contains(entry.id) {
            let inner = Path(roundedRect: rect.insetBy(dx: 2, dy: 2), cornerRadius: max(0, radius - 2), style: .continuous)
            context.stroke(inner, with: .color(.white), lineWidth: 3)
        }

        guard rect.width > 56, rect.height > 30 else { return }
        let padding: CGFloat = rect.width > 120 ? 14 : 9
        let available = rect.width - padding * 2
        var layer = context
        layer.addFilter(.shadow(color: .black.opacity(0.22), radius: 1, y: 0.5))
        let name = fitted(entry.name, width: available, font: .system(size: 13, weight: .semibold), context: layer)
        layer.draw(Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white),
                   at: CGPoint(x: rect.minX + padding, y: rect.minY + padding - 2), anchor: .topLeading)
        if rect.height > 52 {
            layer.draw(Text(entry.size.bytes).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.82)),
                       at: CGPoint(x: rect.minX + padding, y: rect.minY + padding + 15), anchor: .topLeading)
        }
    }

    /// Truncates with "…" so the name fits on one line.
    private func fitted(_ name: String, width: CGFloat, font: Font, context: GraphicsContext) -> String {
        func measure(_ text: String) -> CGFloat {
            context.resolve(Text(text).font(font)).measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 40)).width
        }
        if measure(name) <= width { return name }
        var low = 0, high = name.count
        while low < high {
            let mid = (low + high + 1) / 2
            if measure(String(name.prefix(mid)) + "…") <= width { low = mid } else { high = mid - 1 }
        }
        return low == 0 ? "" : String(name.prefix(low)) + "…"
    }
}
