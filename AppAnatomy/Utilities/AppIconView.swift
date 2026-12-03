import AppKit
import SwiftUI

struct AppIconView: View {
    let applicationURL: URL
    var size: CGFloat = 42

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: applicationURL.path))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}
