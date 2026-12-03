import SwiftUI

struct SupportTipsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Support App Anatomy").font(.title2.bold())
            Text("App Anatomy is free and open source. If it’s useful to you, you can leave an optional tip on PayPal.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                tip("Buy me a coffee ($5)", "cup.and.saucer.fill", "5USD")
                tip("Buy me a beer ($8)", "mug.fill", "8USD")
            }
        }
        .padding(24)
        .frame(width: 490, alignment: .leading)
    }

    private func tip(_ title: String, _ symbol: String, _ amount: String) -> some View {
        Link(destination: URL(string: "https://paypal.me/laszlofarkas78/\(amount)")!) {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Opens PayPal in your browser")
    }
}
