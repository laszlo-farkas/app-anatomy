import SwiftUI

/// Aligns native labeled values without relying on a Form's enclosing layout.
///
/// Layout only, and deliberately nothing else. This used to end with
/// `.accessibilityElement(children: .combine)`, which looked like a tidying-up and was in fact
/// the thing that silenced every field it styled: combining the children of a custom style's
/// body replaces what `LabeledContent` already exposes — a label and a value — with one
/// container that has neither, and VoiceOver reaches an element with no role, no name and no
/// value. Measured in the release build before the line came out: 33 such elements in the Code
/// Signature pane and 55 in Entitlements, against 0 in Bundle Details, which renders the same
/// kind of field without this style.
///
/// So the style arranges two columns and leaves the semantics alone. A `LabeledContent` already
/// means "this name has this value", and that is exactly what a reader needs to hear.
struct InspectionFieldStyle: LabeledContentStyle {
    var labelWidth: CGFloat = 155
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            configuration.label.foregroundStyle(.secondary)
                .frame(width: labelWidth, alignment: .leading)
            configuration.content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
