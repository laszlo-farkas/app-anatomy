import Foundation

/// What an application appears to be built on, and what it carries more than once.
///
/// Both answers are the same kind of claim: a pattern in the bundle's own structure, reported
/// with the files that produced it. Neither is a judgement. An app that ships Electron is not
/// worse than one that does not — it is bigger, it updates differently and it has a Chromium
/// inside it, and a reader inspecting an application deserves to know that without being told
/// what to think about it.

// MARK: - Runtimes

/// A runtime the bundle appears to ship, with the evidence that says so.
///
/// Evidence-first by design. "Electron" is not read off a version key — plenty of apps ship
/// Electron without one — it is concluded from the framework that can only be Electron's, and
/// the file that concluded it is carried along so the reader can check.
struct BundleRuntime: Sendable, Identifiable {
    enum Kind: String, Sendable, CaseIterable {
        case electron = "Electron"
        case chromium = "Chromium"
        case node = "Node.js"
        case python = "Python"
        case java = "Java"
        case dotNet = ".NET"
        case mono = "Mono"
        case qt = "Qt"
        case flutter = "Flutter"
        case swiftUI = "SwiftUI"
        case catalyst = "Mac Catalyst"
        case tauri = "Tauri"
        case wine = "Wine"
        case go = "Go"
        case rust = "Rust"

        var symbol: String {
            switch self {
            case .electron, .chromium, .tauri: "globe.desk"
            case .node: "server.rack"
            case .python, .java, .dotNet, .mono, .go, .rust: "chevron.left.forwardslash.chevron.right"
            case .qt, .flutter, .swiftUI, .catalyst: "square.on.square"
            case .wine: "shippingbox"
            }
        }

        /// What shipping this runtime means for the bundle, stated without recommendation.
        var explanation: String {
            switch self {
            case .electron:
                "A Chromium browser and a Node.js runtime are shipped inside the application. Most of the bundle's size is usually the runtime rather than the app's own code."
            case .chromium: "A Chromium browser engine is shipped inside the application."
            case .node: "A Node.js runtime is shipped inside the application."
            case .python: "A Python interpreter and standard library are shipped inside the application."
            case .java: "A Java runtime is shipped inside the application."
            case .dotNet: "A .NET runtime is shipped inside the application."
            case .mono: "A Mono runtime is shipped inside the application."
            case .qt: "The application is built on the Qt toolkit, which draws its own controls rather than using AppKit's."
            case .flutter: "The application is built with Flutter, which draws its own controls rather than using AppKit's."
            case .swiftUI: "The application links SwiftUI."
            case .catalyst: "The application is an iPad app brought to the Mac with Mac Catalyst."
            case .tauri: "The application is built with Tauri, which uses the system WebView rather than shipping a browser."
            case .wine: "A Wine compatibility layer is shipped, which runs Windows executables."
            case .go: "The main binary appears to be built with the Go toolchain."
            case .rust: "The main binary appears to be built with the Rust toolchain."
            }
        }
    }

    let kind: Kind
    let evidence: [String]
    var id: String { kind.rawValue }
}

/// Finds the runtimes a bundle ships, from names that only that runtime produces.
///
/// The rules are deliberately narrow. A file called `python` proves nothing — every third
/// application ships a script called that — while `Python.framework` or a `lib/python3.12`
/// directory is a Python installation. Matching loosely would fill the section with guesses,
/// and a guess presented beside real evidence devalues the real evidence.
enum BundleRuntimeDetector {
    /// - Parameters:
    ///   - components: the identified components, for framework and library names.
    ///   - paths: every bundle-relative path in the scan, for directory and resource evidence.
    ///   - linkedLibraries: install names the main executable links, when they have been read.
    static func detect(components: [BundleComponent], paths: [String],
                       linkedLibraries: [String] = []) -> [BundleRuntime] {
        var found: [BundleRuntime.Kind: [String]] = [:]

        func note(_ kind: BundleRuntime.Kind, _ evidence: String) {
            guard found[kind]?.contains(evidence) != true else { return }
            found[kind, default: []].append(evidence)
        }

        for component in components {
            let name = component.name
            let lower = name.lowercased()
            switch true {
            case name == "Electron Framework.framework": note(.electron, name)
            case lower.hasPrefix("chromium embedded framework"), name == "Chromium Framework.framework":
                note(.chromium, name)
            case name == "Squirrel.framework": note(.electron, "\(name) (Electron's updater)")
            case lower.hasPrefix("python") && lower.hasSuffix(".framework"): note(.python, name)
            case lower.hasPrefix("libpython"): note(.python, name)
            case lower.hasPrefix("qt") && lower.hasSuffix(".framework"): note(.qt, name)
            case lower.hasPrefix("libqt"): note(.qt, name)
            case name == "FlutterMacOS.framework": note(.flutter, name)
            case lower.hasPrefix("libnode"), name == "node": note(.node, name)
            case lower.hasPrefix("libmono"), name == "Mono.framework": note(.mono, name)
            case lower.hasPrefix("libcoreclr"), lower.hasPrefix("libhostfxr"), lower.hasPrefix("libhostpolicy"):
                note(.dotNet, name)
            case name == "JavaVirtualMachines", lower.hasPrefix("libjvm"), lower.hasSuffix(".jar"):
                note(.java, name)
            case lower.hasPrefix("libwine"): note(.wine, name)
            case name == "WebKit.framework" where component.parentID == nil: break
            default: break
            }
        }

        for path in paths {
            let name = (path as NSString).lastPathComponent
            let lower = path.lowercased()
            switch true {
            // Electron's application archive and its unpacked form.
            case name == "app.asar", name == "app.asar.unpacked": note(.electron, path)
            case name == "electron.asar": note(.electron, path)
            case name == "package.json" && lower.contains("/resources/app"): note(.node, path)
            case name == "node_modules": note(.node, path)
            case lower.contains("/lib/python3"), lower.contains("/lib/python2"): note(.python, path)
            case name == "pyvenv.cfg": note(.python, path)
            case name.hasSuffix(".jar"), name == "jre", name == "jdk": note(.java, path)
            case name.hasSuffix(".dll"), name == "runtimeconfig.json": note(.dotNet, path)
            case name == "flutter_assets", name == "App.framework": note(.flutter, path)
            case name == "tauri.conf.json": note(.tauri, path)
            case name == "icudtl.dat": note(.chromium, "\(path) (Chromium's ICU data)")
            case name == "snapshot_blob.bin", name == "v8_context_snapshot.bin":
                note(.chromium, "\(path) (a V8 snapshot)")
            default: break
            }
        }

        for library in linkedLibraries {
            switch true {
            case library.hasSuffix("/SwiftUI.framework/Versions/A/SwiftUI"), library.hasSuffix("/SwiftUI"):
                note(.swiftUI, library)
            case library.contains("/System/iOSSupport/"): note(.catalyst, library)
            case library.contains("libswiftCore"): break
            default: break
            }
        }

        // Electron implies Chromium and Node; saying all three separately is noise, so the
        // narrower findings are folded into the one that explains them.
        if found[.electron] != nil {
            for implied in [BundleRuntime.Kind.chromium, .node] {
                if let evidence = found.removeValue(forKey: implied) {
                    for piece in evidence { note(.electron, piece) }
                }
            }
        }

        return BundleRuntime.Kind.allCases.compactMap { kind in
            found[kind].map { BundleRuntime(kind: kind, evidence: $0.sorted()) }
        }
    }
}

// MARK: - Duplicates

/// The same thing shipped more than once inside one bundle.
///
/// Counted by bundle rather than by file: Sparkle.framework holds an updater application and
/// two XPC services, and two copies of Sparkle is two shipped things, not eight. The redundant
/// size is what could be saved if the copies were shared — a fact about the bundle, not advice
/// about what to do, since two copies at different versions cannot simply be merged.
struct BundleDuplicate: Sendable, Identifiable {
    enum Kind: String, Sendable {
        case framework = "Framework"
        case library = "Dynamic Library"
        case bundle = "Bundle"
        case resource = "Resource"
    }

    let name: String
    let kind: Kind
    let paths: [String]
    let sizes: [Int64]
    /// The versions each copy declares, where they declare one.
    let versions: [String?]

    var id: String { "\(kind.rawValue)\u{1}\(name)" }
    var copies: Int { paths.count }
    var totalBytes: Int64 { sizes.reduce(0, +) }
    /// What could be saved if the copies were shared rather than shipped separately.
    var redundantBytes: Int64 { totalBytes - (sizes.max() ?? 0) }

    /// Whether every copy declares the same version. Different versions mean the copies are
    /// not interchangeable, which is the difference between waste and a requirement.
    var isSameVersion: Bool {
        let declared = versions.compactMap { $0 }
        return declared.count == versions.count && Set(declared).count == 1
    }

    var versionSummary: String {
        let declared = Set(versions.compactMap { $0 }).sorted()
        if declared.isEmpty { return "No version declared" }
        return declared.count == 1 ? "Version \(declared[0])" : declared.joined(separator: " and ")
    }
}

enum BundleDuplicateDetector {
    /// Whether two files really hold the same bytes.
    ///
    /// Deliberately not run over the whole bundle. Hashing every file of a 573 MB application
    /// to answer a question nobody asked is the kind of cost that makes an inspector unusable,
    /// so the detector matches on name and size and this is here for when a reader wants the
    /// stronger answer about one specific finding.
    ///
    /// Reads in chunks so a large pair does not have to be held in memory at once.
    static func areIdentical(_ left: URL, _ right: URL, chunkSize: Int = 1 << 20) -> Bool? {
        guard let a = try? FileHandle(forReadingFrom: left),
              let b = try? FileHandle(forReadingFrom: right) else { return nil }
        defer { try? a.close(); try? b.close() }
        while true {
            let first = (try? a.read(upToCount: chunkSize)) ?? Data()
            let second = (try? b.read(upToCount: chunkSize)) ?? Data()
            if first != second { return false }
            if first.isEmpty { return true }
        }
    }

    /// Components shipped more than once under the same name, and large resources shipped twice.
    ///
    /// - Parameter resourceFloor: how big a repeated resource has to be before it is worth
    ///   reporting. Bundles repeat small files constantly — one `Info.plist` per component,
    ///   one icon per helper — and listing those would bury the case that matters.
    static func detect(components: [BundleComponent], resources: [(path: String, bytes: Int64)] = [],
                       resourceFloor: Int64 = 1 << 20) -> [BundleDuplicate] {
        var result: [BundleDuplicate] = []

        let duplicableTypes: Set<BundleComponentType> = [.framework, .dynamicLibrary, .bundle, .plugin]
        let grouped = Dictionary(grouping: components.filter { duplicableTypes.contains($0.type) }) { $0.name }
        for (name, copies) in grouped where copies.count > 1 {
            // A component and something nested inside it are not two copies of one thing.
            let outermost = copies.filter { copy in
                !copies.contains { other in other.id != copy.id && copy.id.hasPrefix(other.id + "/") }
            }
            guard outermost.count > 1 else { continue }
            let kind: BundleDuplicate.Kind = switch outermost[0].type {
            case .framework: .framework
            case .dynamicLibrary: .library
            default: .bundle
            }
            let sorted = outermost.sorted { $0.id < $1.id }
            result.append(BundleDuplicate(name: name, kind: kind, paths: sorted.map(\.id),
                                          sizes: sorted.map(\.bytes), versions: sorted.map(\.version)))
        }

        // Anything inside a component already reported as duplicated is a consequence of that
        // duplication, not a separate fact. Four copies of a framework is one finding, not one
        // finding plus every file the framework contains.
        let duplicatedRoots = result.flatMap(\.paths)
        let candidates = resources.filter { resource in
            resource.bytes >= resourceFloor
                && !duplicatedRoots.contains { resource.path.hasPrefix($0 + "/") }
        }
        // Name *and* size. Name alone is wrong in a way that matters: Electron ships one
        // `locale.pak` per language, all called the same thing and none of them the same file,
        // and reporting fifteen of those as duplicates buries the framework that really is
        // shipped four times. Equal size is still not proof of equal content — that needs a
        // hash, which is too expensive to run over every bundle — so the claim is phrased as
        // what it is and `verifyIdentical` exists for anyone who wants certainty.
        let groupedResources = Dictionary(grouping: candidates) {
            "\(($0.path as NSString).lastPathComponent)\u{1}\($0.bytes)"
        }
        for (_, copies) in groupedResources where copies.count > 1 {
            let sorted = copies.sorted { $0.path < $1.path }
            result.append(BundleDuplicate(
                name: (sorted[0].path as NSString).lastPathComponent, kind: .resource,
                paths: sorted.map(\.path), sizes: sorted.map(\.bytes),
                versions: sorted.map { _ in nil }))
        }

        return result.sorted { $0.redundantBytes > $1.redundantBytes }
    }
}

// MARK: - Scripts

/// A script the bundle ships, and what would run it.
///
/// The interpreter comes from the `#!` line, read from the file — not guessed from the
/// extension, because the extension is often absent on exactly the files that matter. Nothing
/// here runs, sources or evaluates the script; the first line is read as bytes and that is all.
struct BundleScript: Sendable, Identifiable {
    enum Language: String, Sendable {
        case shell = "Shell"
        case python = "Python"
        case ruby = "Ruby"
        case perl = "Perl"
        case javaScript = "JavaScript"
        case appleScript = "AppleScript"
        case php = "PHP"
        case other = "Script"

        static func from(interpreter: String?, extension ext: String) -> Language {
            let hint = ((interpreter ?? "") as NSString).lastPathComponent.lowercased()
            switch true {
            case hint.contains("python"), ext == "py": return .python
            case hint.contains("ruby"), ext == "rb": return .ruby
            case hint.contains("perl"), ext == "pl": return .perl
            case hint.contains("node"), ext == "js", ext == "mjs": return .javaScript
            case hint.contains("osascript"), ext == "applescript", ext == "scpt": return .appleScript
            case hint.contains("php"), ext == "php": return .php
            case hint.contains("sh"), hint.contains("bash"), hint.contains("zsh"),
                 ["sh", "bash", "zsh", "command"].contains(ext):
                return .shell
            default: return .other
            }
        }
    }

    let path: String
    let url: URL
    let language: Language
    /// The `#!` line as written, or `nil` where there is none.
    let interpreter: String?
    /// Whether the file carries the executable bit. A script without it is data until
    /// something passes it to an interpreter by hand.
    let isExecutable: Bool
    let bytes: Int64

    var id: String { path }
}

enum BundleScriptScanner {
    /// Extensions worth reading a shebang from, plus any executable file with no extension.
    private static let scriptExtensions: Set<String> = [
        "sh", "bash", "zsh", "command", "py", "rb", "pl", "php", "applescript", "scpt", "osascript",
    ]

    /// Reads the shebang of the files that could be scripts.
    ///
    /// `.js` is deliberately excluded unless it is executable and carries a `#!`: an Electron
    /// app ships tens of thousands of JavaScript files and none of them is a shell script.
    ///
    /// - Parameter limit: a ceiling on files opened, so a bundle full of shell fragments cannot
    ///   turn this into thousands of reads.
    static func scan(files: [(path: String, url: URL, bytes: Int64, isExecutable: Bool)],
                     limit: Int = 200) -> [BundleScript] {
        var result: [BundleScript] = []
        for file in files {
            guard result.count < limit else { break }
            let ext = file.url.pathExtension.lowercased()
            let couldBeScript = scriptExtensions.contains(ext)
                || (file.isExecutable && (ext.isEmpty || ext == "js" || ext == "mjs"))
            guard couldBeScript else { continue }
            let interpreter = shebang(at: file.url)
            // An executable file with no extension and no shebang is a compiled binary, and
            // the Mach-O pass has already accounted for it.
            if ext.isEmpty, interpreter == nil { continue }
            if (ext == "js" || ext == "mjs"), interpreter == nil { continue }
            result.append(BundleScript(
                path: file.path, url: file.url,
                language: .from(interpreter: interpreter, extension: ext),
                interpreter: interpreter, isExecutable: file.isExecutable, bytes: file.bytes))
        }
        return result.sorted { $0.path < $1.path }
    }

    /// The `#!` line, read as bytes and never evaluated.
    ///
    /// Only the first 256 bytes are read: a shebang longer than that is not one the kernel
    /// would honour either, and reading further would mean opening whole files to learn nothing.
    static func shebang(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 256), head.count > 2,
              head[head.startIndex] == 0x23, head[head.startIndex + 1] == 0x21 else { return nil }
        let line = head.prefix { $0 != 0x0a && $0 != 0x0d }.dropFirst(2)
        let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}
