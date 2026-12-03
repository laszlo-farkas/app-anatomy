import AppKit
import SwiftUI

struct TermsOfUseView: View {
    var onAccept: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Terms of Use").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("App Anatomy · Version \(TermsAcceptance.revision)")
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("Use at your own risk",
                            "App Anatomy is provided as is and as available, without warranties to the extent permitted by law. Inspection results may be incomplete or incorrect. Verify anything important before acting on it.")
                    section("Review before moving files",
                            "Inspection is read-only. Safe Uninstall is different: it can move an app and selected files to the Trash. Moving the wrong files can stop apps or macOS from working properly, remove settings, or cause data loss. Back up important data, review every selected item, and leave anything you are unsure about unchecked.")
                    section("Limits of responsibility",
                            "To the extent permitted by applicable law, Laszlo Farkas is not liable for damage to your Mac, apps, settings or files, loss of data, or interruption resulting from use of the app or reliance on its results. Nothing in these terms limits liability where it cannot lawfully be limited or takes away rights you cannot waive.")
                    section("Open-source license",
                            "These terms cover use of this app. They do not change the rights granted by the BSD 3-Clause License for its source code.")
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .frame(idealHeight: 340, maxHeight: 395)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

            if let onAccept {
                Divider()
                HStack {
                    Text("You must agree to continue.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Decline and Quit") { NSApplication.shared.terminate(nil) }
                        .keyboardShortcut(.cancelAction)
                    Button("Agree & Continue", action: onAccept)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 620, idealWidth: 660, maxWidth: 720, minHeight: 485, idealHeight: 520)
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(body).fixedSize(horizontal: false, vertical: true)
        }
    }
}
