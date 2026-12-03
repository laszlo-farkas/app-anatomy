import SwiftUI

/// Where the bundle's size went, drawn to scale.
///
/// A list of sizes is read one row at a time; a treemap is read at a glance, and the thing a
/// reader wants from a 573 MB application is the glance — which single box is most of it. The
/// list stays beside it, because a picture cannot be copied into a bug report and a rectangle
/// two pixels wide cannot be labelled.
///
/// The geometry is `BundleTreemapLayout`'s; this view only fills the rectangles it is given.
struct BundleSizeTreemap: View {
    typealias Item = BundleTreemapLayout.Item

    let items: [Item]
    /// Highlighted when the reader hovers the matching row in the list beside the map.
    var highlighted: String?
    var select: (Item) -> Void = { _ in }

    @State private var hovered: String?

    var body: some View {
        GeometryReader { geometry in
            let laid = BundleTreemapLayout.layout(
                items: items.sorted { $0.bytes > $1.bytes },
                in: CGRect(origin: .zero, size: geometry.size))
            ZStack(alignment: .topLeading) {
                // Offsets do not contribute to a stack's measured size, so without something
                // holding the full area the stack shrinks to its largest single tile, gets
                // centred by the frame below, and every tile to the right of it slides off the
                // edge. That is exactly what happened: nine slices, two of them visible.
                Color.clear
                ForEach(laid, id: \.item.id) { placed in
                    tile(placed)
                        .frame(width: max(0, placed.rect.width - 2), height: max(0, placed.rect.height - 2))
                        .offset(x: placed.rect.minX + 1, y: placed.rect.minY + 1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bundle size treemap")
    }

    private func tile(_ placed: BundleTreemapLayout.Placed) -> some View {
        let isActive = hovered == placed.item.id || highlighted == placed.item.id
        // Area already carries the size, so colour is used only for emphasis, never as a
        // second encoding of the same number.
        return RoundedRectangle(cornerRadius: 4)
            .fill(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
            .overlay {
                // A label in a box too small to hold it is worse than no label at all.
                if placed.rect.width > 64, placed.rect.height > 30 {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            if let symbol = placed.item.symbol, placed.rect.width > 96 {
                                Image(systemName: symbol).font(.caption2)
                            }
                            Text(placed.item.title).font(.caption).lineLimit(1)
                        }
                        if placed.rect.height > 44 {
                            Text(FileSize.string(placed.item.bytes))
                                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                }
            }
            .onHover { hovered = $0 ? placed.item.id : nil }
            .onTapGesture { select(placed.item) }
            .help("\(placed.item.title) — \(FileSize.string(placed.item.bytes))")
            .accessibilityElement()
            .accessibilityLabel("\(placed.item.title), \(FileSize.string(placed.item.bytes))")
            .accessibilityAddTraits(.isButton)
            // `onTapGesture` gives assistive technology nothing to invoke: the tile advertised
            // itself as a button and then offered no press action. Claiming a trait the element
            // cannot honour is worse than claiming none.
            .accessibilityAction { select(placed.item) }
    }
}
