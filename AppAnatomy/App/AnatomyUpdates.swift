import AppKit
import CryptoKit
import Foundation

@MainActor
@Observable
final class AnatomyUpdates {
    var status = ""
    var offer: AppAnatomyRelease?
    var busy = false
    private var attempted = false

    func checkIfDue() async {
        guard !attempted else { return }
        attempted = true
        if let date = UserDefaults.standard.object(forKey: "lastSuccessfulUpdateCheck") as? Date,
           Date().timeIntervalSince(date) < 86400 { return }
        await check(manual: false)
    }

    func check(manual: Bool = true) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        offer = nil
        status = manual ? "Checking for updates…" : ""
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: UpdateRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: AppAnatomyRelease.endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AppAnatomy", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  response.url == AppAnatomyRelease.endpoint else { throw AppAnatomyRelease.FeedError.invalid }
            if http.statusCode == 404 {
                if manual { status = "No public release is available yet." }
                return
            }
            guard http.statusCode == 200,
                  let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
                throw AppAnatomyRelease.FeedError.invalid
            }
            let found = try AppAnatomyRelease.offer(from: data, current: current)
            UserDefaults.standard.set(Date(), forKey: "lastSuccessfulUpdateCheck")
            if let found {
                offer = found
                status = "App Anatomy \(found.version) is available."
                if !manual, UserDefaults.standard.string(forKey: "skippedUpdateVersion") != found.version {
                    let alert = NSAlert()
                    alert.messageText = status
                    alert.informativeText = found.notes.isEmpty ? "Download and install the verified update?" : found.notes
                    alert.addButton(withTitle: "Install Update")
                    alert.addButton(withTitle: "Later")
                    alert.addButton(withTitle: "Skip This Version")
                    let response = alert.runModal()
                    busy = false
                    if response == .alertFirstButtonReturn { await install() }
                    if response == .alertThirdButtonReturn {
                        UserDefaults.standard.set(found.version, forKey: "skippedUpdateVersion")
                    }
                }
            } else if manual { status = "You’re up to date." }
        } catch {
            if manual { status = "Couldn’t check for updates. Try again in a moment." }
        }
    }

    func install() async {
        guard !busy, let offer else { return }
        busy = true
        status = "Downloading and verifying the update…"
        do {
            try await AnatomyUpdateInstaller.install(offer)
            status = "Installing and reopening App Anatomy…"
            NSApplication.shared.terminate(nil)
        } catch {
            status = error.localizedDescription
            busy = false
        }
    }
}

final class UpdateRedirect: NSObject, URLSessionTaskDelegate {
    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host() else { return false }
        return ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.allowed(request.url) ? request : nil)
    }
}

struct AnatomyUpdatesView: View {
    let updates: AnatomyUpdates
    @AppStorage("checkForUpdatesAutomatically") private var automatic = true

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Software Updates").font(.title2.bold())
            Toggle("Automatically check for updates", isOn: $automatic)
            Text("App Anatomy checks GitHub when you open the app. Updates are installed only when you choose Install Update.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !updates.status.isEmpty { Text(updates.status).textSelection(.enabled) }
            HStack {
                Button("Check for Updates…") { Task { await updates.check() } }
                if let release = updates.offer {
                    Button("Install Update") { Task { await updates.install() } }.buttonStyle(.borderedProminent)
                    Link("Release Notes", destination: release.page)
                }
                if updates.busy { ProgressView().controlSize(.small) }
            }
            .disabled(updates.busy)
        }
        .padding(24)
        .frame(width: 520, alignment: .leading)
    }
}

import SwiftUI
