import AppKit
import SwiftUI

/// A scroll view that zooms the way every other canvas on the system does.
///
/// The gestures come from AppKit, because they are not things to reimplement. A hand-rolled
/// pinch scales about the content's centre, so whatever sat under the reader's fingers slides
/// away as they pinch; there is no two-finger double tap; and there is no Command-scroll.
/// `NSResponder` delivers all three, and this puts them where they belong.
///
/// The scaling itself is left to SwiftUI rather than to `NSScrollView.allowsMagnification`.
/// Magnification is a transform on the clip view, and SwiftUI is never told that more of its
/// content came into view when that transform shrinks it: below a magnification of one it goes
/// on drawing into the rect it last believed was visible, and every line leaving that rect is
/// cut off mid-stroke. Scaling in SwiftUI keeps the geometry honest — the content really is the
/// size it says — and draws sharp at every zoom instead of magnifying a bitmap.
///
/// Zooming stays anchored regardless: the content point under the gesture is remembered, and the
/// scroll origin is moved to put it back under the gesture once the content has resized.
struct MagnifyingScrollView<Content: View>: NSViewRepresentable {
    @Binding var zoom: CGFloat
    let range: ClosedRange<CGFloat>
    /// The unscaled size of the content. What is hosted is this multiplied by `zoom`.
    let contentSize: CGSize
    /// The zoom that shows the whole thing. Two-finger double tap toggles between it and 1:1,
    /// which is what smart zoom does everywhere else.
    let fitZoom: CGFloat
    /// Called when the reader zoomed themselves, so a fit taken later does not overrule them.
    let zoomedByHand: () -> Void
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = GraphScrollView()
        scrollView.contentView = CentringClipView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.zoomed = { [weak coordinator = context.coordinator] view, factor, point in
            coordinator?.zoom(by: factor, at: point, in: view)
        }
        scrollView.smartZoomed = { [weak coordinator = context.coordinator] view, point in
            coordinator?.smartZoom(at: point, in: view)
        }
        // Sized from the frame rather than through Auto Layout, so that the size is known at the
        // moment the scroll origin is worked out. Left to settle by itself it arrives a layout
        // pass later, and every offset computed against it is clamped to the size the content
        // used to be — which lands the reader in a corner of the graph they just zoomed.
        let document = NSHostingView(rootView: scaled)
        document.autoresizingMask = []
        scrollView.documentView = document
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let document = scrollView.documentView as? NSHostingView<Scaled<Content>> else { return }
        document.rootView = scaled
        let size = CGSize(width: max(contentSize.width * zoom, 1),
                          height: max(contentSize.height * zoom, 1))
        if document.frame.size != size { document.frame = CGRect(origin: .zero, size: size) }
        context.coordinator.settle(scrollView, contentSize: contentSize, zoom: zoom)
    }

    private var scaled: Scaled<Content> { Scaled(content: content, size: contentSize, zoom: zoom) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject {
        var parent: MagnifyingScrollView
        /// The content point that must stay under the gesture, and where under the gesture it
        /// was. Held until the content has resized, because that is when it can be put back.
        private var anchor: (content: CGPoint, offset: CGPoint)?
        /// What the content measured when the view last settled, so a graph that changed shape
        /// is re-centred and one that merely zoomed is not.
        private var lastContentSize: CGSize?
        /// The zoom the view last settled at, so a zoom that arrived without a gesture — the
        /// slider, Command-plus — can be held on the middle of what is being read.
        private var lastZoom: CGFloat?

        init(_ parent: MagnifyingScrollView) { self.parent = parent }

        func zoom(by factor: CGFloat, at point: CGPoint, in scrollView: NSScrollView) {
            apply(parent.zoom * factor, at: point, in: scrollView)
        }

        /// Smart zoom: out of a fitted graph into it at 1:1, and back out again.
        func smartZoom(at point: CGPoint, in scrollView: NSScrollView) {
            apply(abs(parent.zoom - parent.fitZoom) < 0.01 ? 1 : parent.fitZoom, at: point, in: scrollView)
        }

        private func apply(_ wanted: CGFloat, at point: CGPoint, in scrollView: NSScrollView) {
            let new = min(max(wanted, parent.range.lowerBound), parent.range.upperBound)
            guard abs(new - parent.zoom) > 0.0001 else { return }
            let origin = scrollView.contentView.bounds.origin
            anchor = (CGPoint(x: point.x / parent.zoom, y: point.y / parent.zoom),
                      CGPoint(x: point.x - origin.x, y: point.y - origin.y))
            parent.zoom = new
            parent.zoomedByHand()
        }

        /// Puts the scroll origin where the new size calls for: back under the gesture if one is
        /// waiting, on the middle of the graph if the graph itself changed shape.
        func settle(_ scrollView: NSScrollView, contentSize: CGSize, zoom: CGFloat) {
            let changed = lastContentSize != contentSize
            let previous = lastZoom
            lastContentSize = contentSize
            lastZoom = zoom
            if let anchor {
                self.anchor = nil
                scrollView.contentView.scroll(constrained: CGPoint(x: anchor.content.x * zoom - anchor.offset.x,
                                                                   y: anchor.content.y * zoom - anchor.offset.y))
            } else if !changed, let previous, abs(previous - zoom) > 0.0001, previous > 0 {
                // A zoom with no gesture behind it: the slider, Command-plus, Fit. There is no
                // point under a finger to hold, so the middle of what is being read is held
                // instead — growing out of the top-left corner is nobody's idea of zooming.
                let bounds = scrollView.contentView.bounds
                let ratio = zoom / previous
                scrollView.contentView.scroll(constrained: CGPoint(
                    x: (bounds.origin.x + bounds.width / 2) * ratio - bounds.width / 2,
                    y: (bounds.origin.y + bounds.height / 2) * ratio - bounds.height / 2))
            } else if changed {
                // Asked for rather than done here: the middle cannot be worked out until the clip
                // view knows how big it is, and a graph arriving with the pane is laid out before
                // that. The clip view takes it when it can.
                (scrollView.contentView as? CentringClipView)?.needsCentring = true
                scrollView.contentView.needsLayout = true
            }
        }
    }
}

/// The content at the zoom it is being read at. Scaled here rather than by the scroll view so
/// that its size stays the truth, which is what keeps SwiftUI drawing all of it.
private struct Scaled<Content: View>: View {
    let content: Content
    let size: CGSize
    let zoom: CGFloat

    var body: some View {
        content
            .frame(width: max(size.width, 1), height: max(size.height, 1))
            .scaleEffect(zoom, anchor: .topLeading)
            // Aligned, not centred. `scaleEffect` leaves the layout size alone, so the outer
            // frame still places a box of the unscaled size — and centring that box then starts
            // the drawing half the difference up and to the left of where it is measured from.
            .frame(width: max(size.width * zoom, 1), height: max(size.height * zoom, 1),
                   alignment: .topLeading)
    }
}

/// Where the Mac's zoom gestures are picked up.
private final class GraphScrollView: NSScrollView {
    var zoomed: (@MainActor (NSScrollView, CGFloat, CGPoint) -> Void)?
    var smartZoomed: (@MainActor (NSScrollView, CGPoint) -> Void)?

    /// Pinch. `magnification` is the change since the last event, so it reads as a factor.
    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: event.locationInWindow)
    }

    /// Two-finger double tap.
    override func smartMagnify(with event: NSEvent) {
        smartZoomed?(self, contentView.convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command) else {
            super.scrollWheel(with: event)
            return
        }
        // A trackpad reports precise deltas many times a second and a mouse reports coarse ones
        // rarely, so they are scaled differently to arrive at about the same speed.
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 120 : event.scrollingDeltaY / 20
        zoom(by: 1 + delta, at: event.locationInWindow)
    }

    private func zoom(by factor: CGFloat, at locationInWindow: CGPoint) {
        zoomed?(self, factor, contentView.convert(locationInWindow, from: nil))
    }
}

/// Keeps content smaller than the window in the middle of it.
///
/// An `NSScrollView` pins a document smaller than its clip view to a corner. For a wheel with the
/// application at its centre that reads as a mistake, and it moves every time a cluster opens.
private final class CentringClipView: NSClipView {
    /// Set when the content changed shape, cleared once the middle has been found. A graph is
    /// read from its middle outwards — the application is at the centre of the wheel — so one
    /// larger than the window opens on its centre rather than on a corner of empty space.
    var needsCentring = false

    override func layout() {
        super.layout()
        guard needsCentring, bounds.width > 0, bounds.height > 0, let document = documentView else { return }
        needsCentring = false
        scroll(constrained: CGPoint(x: (document.frame.width - bounds.width) / 2,
                                    y: (document.frame.height - bounds.height) / 2))
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width {
            rect.origin.x = (document.frame.width - rect.width) / 2
        }
        if rect.height > document.frame.height {
            rect.origin.y = (document.frame.height - rect.height) / 2
        }
        return rect
    }
}

private extension NSClipView {
    /// Scrolls to a point as the scroll view itself would.
    ///
    /// `scroll(to:)` moves the bounds without asking `constrainBoundsRect` anything, so a point
    /// worked out by hand lands wherever it was worked out — past the end of the content, or
    /// off the middle of content smaller than the window. Putting it through the constraint is
    /// what makes a computed scroll behave like a dragged one.
    func scroll(constrained point: CGPoint) {
        scroll(to: constrainBoundsRect(NSRect(origin: point, size: bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(self)
    }
}
