import SwiftUI

/// A small trend line over recent samples.
///
/// The series is drawn against its own observed range, so it shows change over the samples
/// taken rather than implying an absolute scale. Fewer than two samples draw nothing at all
/// instead of a flat line that would look like a measured zero. Purely decorative: the
/// value beside it carries the meaning, and the shape is hidden from assistive technology.
struct Sparkline: View {
    let values: [Double]
    var tint: Color = .accentColor

    var body: some View {
        Canvas { context, size in
            guard values.count >= 2 else { return }
            let lowest = values.min() ?? 0
            let highest = values.max() ?? 0
            let span = highest - lowest
            let step = size.width / Double(values.count - 1)

            var path = Path()
            for (index, value) in values.enumerated() {
                // A flat series sits on the midline rather than on the floor.
                let fraction = span > 0 ? (value - lowest) / span : 0.5
                let point = CGPoint(x: Double(index) * step,
                                    y: size.height - fraction * size.height)
                index == 0 ? path.move(to: point) : path.addLine(to: point)
            }
            context.stroke(path, with: .color(tint),
                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
        .drawingGroup()
    }
}
