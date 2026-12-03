import Foundation
import CoreGraphics

/// Squarified treemap layout: rectangles whose areas are proportional to their values.
///
/// Lives in the engine rather than in the view because it is arithmetic, not drawing, and
/// arithmetic that decides what a reader sees should be covered by tests. The view takes these
/// rectangles and fills them; it makes no layout decisions of its own.
///
/// Written out rather than pulled in: it is forty lines, and a dependency for forty lines is
/// forty lines plus a dependency.
enum BundleTreemapLayout {
    struct Item: Identifiable, Sendable, Equatable {
        let id: String
        let title: String
        let bytes: Int64
        let symbol: String?

        init(id: String, title: String, bytes: Int64, symbol: String? = nil) {
            self.id = id
            self.title = title
            self.bytes = bytes
            self.symbol = symbol
        }
    }

    struct Placed: Sendable, Equatable {
        let item: Item
        let rect: CGRect
    }

    /// - Parameters:
    ///   - items: must arrive sorted largest first; the algorithm depends on it.
    ///   - bounds: the rectangle to fill. The placed areas sum to it exactly.
    static func layout(items: [Item], in bounds: CGRect) -> [Placed] {
        guard !items.isEmpty, bounds.width > 0, bounds.height > 0 else { return [] }
        let usable = items.filter { $0.bytes > 0 }
        let total = usable.reduce(0.0) { $0 + Double($1.bytes) }
        guard !usable.isEmpty, total > 0 else { return [] }

        var placed: [Placed] = []
        var remaining = usable
        var area = bounds
        // Areas in the rectangle's own units, so a row's thickness follows from its sum.
        let scale = Double(bounds.width * bounds.height) / total
        var areas = usable.map { Double($0.bytes) * scale }

        /// The worst aspect ratio in a row of the given areas laid along `side`.
        func worst(_ row: [Double], _ side: Double) -> Double {
            guard let smallest = row.min(), let largest = row.max(), !row.isEmpty else { return .infinity }
            let sum = row.reduce(0, +)
            guard sum > 0, side > 0, smallest > 0 else { return .infinity }
            let side2 = side * side, sum2 = sum * sum
            return Swift.max(side2 * largest / sum2, sum2 / (side2 * smallest))
        }

        while !remaining.isEmpty {
            let side = Double(Swift.min(area.width, area.height))
            guard side > 0 else { break }
            var row: [Double] = []
            var count = 0
            // Grow the row while the worst rectangle in it keeps getting closer to square.
            // Plain slice-and-dice would draw the small items as unreadable slivers.
            while count < areas.count {
                let candidate = row + [areas[count]]
                if !row.isEmpty, worst(candidate, side) > worst(row, side) { break }
                row = candidate
                count += 1
            }
            guard count > 0 else { break }

            let rowSum = row.reduce(0, +)
            let isVertical = area.width >= area.height
            let thickness = rowSum / side
            var offset = 0.0
            for index in 0..<count {
                let length = row[index] / thickness
                let rect = isVertical
                    ? CGRect(x: area.minX, y: area.minY + offset, width: thickness, height: length)
                    : CGRect(x: area.minX + offset, y: area.minY, width: length, height: thickness)
                placed.append(Placed(item: remaining[index], rect: rect))
                offset += length
            }
            if isVertical {
                area = CGRect(x: area.minX + thickness, y: area.minY,
                              width: area.width - thickness, height: area.height)
            } else {
                area = CGRect(x: area.minX, y: area.minY + thickness,
                              width: area.width, height: area.height - thickness)
            }
            remaining.removeFirst(count)
            areas.removeFirst(count)
        }
        return placed
    }
}
