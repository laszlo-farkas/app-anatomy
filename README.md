<div align="center">

<img src="AppAnatomy/Assets.xcassets/AppIcon.appiconset/icon-128@2x.png" width="96" height="96" alt="App Anatomy app icon" />

# App Anatomy

**X-ray vision for your Mac apps**

[![License](https://img.shields.io/badge/license-BSD--3--Clause-blue)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/laszlo-farkas/app-anatomy/ci.yml?branch=main&label=CI)](https://github.com/laszlo-farkas/app-anatomy/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/actions/workflow/status/laszlo-farkas/app-anatomy/release.yml?label=Release)](https://github.com/laszlo-farkas/app-anatomy/actions/workflows/release.yml)
![macOS](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-6-FA7343?logo=swift&logoColor=white)
[![Version](https://img.shields.io/github/v/release/laszlo-farkas/app-anatomy?label=version)](https://github.com/laszlo-farkas/app-anatomy/releases/latest)
![Signed](https://img.shields.io/badge/signed-Developer%20ID%20%2B%20notarized-success)

<br>

<p><sub>Free and open source. Tips help me maintain releases, signing, and macOS compatibility.</sub></p>

<a href="https://paypal.me/laszlofarkas78/5USD">
  <img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-$5-FF8406?style=for-the-badge&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee ($5)">
</a>
&nbsp;
<a href="https://paypal.me/laszlofarkas78">
  <img src="https://img.shields.io/badge/Support%20this%20project-Any%20amount-168B75?style=for-the-badge&logo=paypal&logoColor=white" alt="Support this project (choose any amount)">
</a>

<br>

<p><a href="#watch-the-demo">Demo</a> · <a href="#inside-real-macos-apps">Screenshots</a> · <a href="#install-and-update">Install</a> · <a href="#explore-an-app">Features</a> · <a href="#build-and-run">Build</a> · <a href="#support">Support</a> · <a href="https://github.com/laszlo-farkas/app-anatomy/releases/latest">Releases</a></p>

</div>

Inspect a download before installing it, or pick an installed app and look inside. App Anatomy maps the executables, frameworks, and extensions it ships and shows the evidence behind their relationships. For running apps, you can inspect the processes, open files, and network connections that macOS makes visible.

[Download for Mac](https://laszlo-farkas.com/apps/app-anatomy/) · [GitHub Releases](https://github.com/laszlo-farkas/app-anatomy/releases)

![App Anatomy’s dark-mode Overview inspecting Safari](docs/screenshots/overview-dark.webp)

## Watch the demo

<table>
  <tr>
    <td align="center">
      <a href="https://youtu.be/yfw-uC-1org"><img src="https://i.ytimg.com/vi/yfw-uC-1org/maxresdefault.jpg" width="360" alt="Play App Anatomy 0.1.4 · Local AI, Siri, Update Monitor &amp; MCP on YouTube" /></a><br />
      <strong>0.1.4 · Local AI, Siri, Update Monitor &amp; MCP</strong><br />
      <a href="https://youtu.be/yfw-uC-1org">▶ Watch on YouTube (3:19)</a> · <a href="https://laszlo-farkas.com/apps/app-anatomy/#ai-walkthrough">Website</a>
    </td>
    <td align="center">
      <a href="https://youtu.be/ej7iRDqDHa8"><img src="https://i.ytimg.com/vi/ej7iRDqDHa8/maxresdefault.jpg" width="360" alt="Play App Anatomy Pre-install inspection &amp; Finder Quick Look on YouTube" /></a><br />
      <strong>Pre-install inspection &amp; Finder Quick Look</strong><br />
      <a href="https://youtu.be/ej7iRDqDHa8">▶ Watch on YouTube (3:40)</a> · <a href="https://laszlo-farkas.com/apps/app-anatomy/#pre-install">Website</a>
    </td>
  </tr>
  <tr>
    <td align="center">
      <a href="https://youtu.be/qac42ak1TIY"><img src="https://i.ytimg.com/vi/qac42ak1TIY/maxresdefault.jpg" width="360" alt="Play App Anatomy Full walkthrough on YouTube" /></a><br />
      <strong>Full walkthrough</strong><br />
      <a href="https://youtu.be/qac42ak1TIY">▶ Watch on YouTube (1:47)</a> · <a href="https://laszlo-farkas.com/apps/app-anatomy/#walkthrough">Website</a>
    </td>
    <td align="center">
      <a href="https://youtu.be/KCJfXYOnFkE"><img src="https://i.ytimg.com/vi/KCJfXYOnFkE/maxresdefault.jpg" width="360" alt="Play App Anatomy Trailer on YouTube" /></a><br />
      <strong>Trailer</strong><br />
      <a href="https://youtu.be/KCJfXYOnFkE">▶ Watch on YouTube (0:34)</a>
    </td>
  </tr>
</table>

## Install and update

Download the universal ZIP from [GitHub Releases](https://github.com/laszlo-farkas/app-anatomy/releases), unzip it, and move **App Anatomy.app** to Applications. The release runs on Apple Silicon and Intel Macs with macOS 26 or later. Review and accept the Terms of Use on first launch; you can open them again in Settings.

Use **App Anatomy → Check for Updates…** to check manually. You can turn off opening-time checks in **Settings → Updates**. An update installs only when you choose **Install Update**. The app verifies the ZIP checksum and Developer ID signature before replacing itself.

## Explore an app

| View | What it shows |
| --- | --- |
| Bundle & Components | Executables, helpers, frameworks, extensions, resources, binary architecture, and how the bundle uses its space. |
| Anatomy | A tree and interactive graph with the evidence behind each relationship. |
| Security & Privacy | Signatures, entitlements, notarization status, and declared privacy practices, with the original evidence. |
| Live, Network & Files | Observable processes, endpoints, and open files. The app marks what macOS doesn’t expose rather than guessing. |
| Uninstall | Review related files and their evidence before choosing what to move to the Trash. |

Inspection is read-only. App Anatomy does not run scripts it finds inside the inspected bundle. For automation, the companion CLI can export inspection reports as JSON or Markdown.

## Inside real macOS apps

| Components in Xcode | Relationships in Safari |
| --- | --- |
| ![Xcode’s executable, frameworks and helpers in the Components inspector](docs/screenshots/components-dark.webp) | ![Safari’s bundle relationships in the Anatomy inspector](docs/screenshots/relationships-dark.webp) |
| **Code signature** | **Privacy inspector** |
| ![How Xcode is signed, with the original identity and notarization evidence](docs/screenshots/signature-dark.webp) | ![Safari’s privacy declarations, capabilities, permissions and observed activity shown separately](docs/screenshots/privacy-dark.webp) |

## Inspect a download before installing

Choose **Downloads** in the sidebar and select a folder, or choose **Inspect Download…** (Shift-Command-O) or drop a single ZIP, flat PKG or DMG into the window. The initial report reads the download's size, local provenance, SHA-256 file digest and container information without installing anything.

Choose **Inspect Contained Apps** to inspect the actual application bundles inside a verified private copy. Use the same native **Overview, Relationships, Signature, Entitlements, Privacy, Contents, Components and Bundle Details** views as for installed apps. The report includes bundle structure, executable dependencies, local signing evidence, declared permissions and raw Info.plist values. It never uses the matching installed application's data or runs the downloaded app.

| ZIP: Soundpane | PKG: Zoom |
| --- | --- |
| ![Soundpane ZIP relationship map in Downloads](docs/screenshots/downloads-zip-dark.webp) | ![Zoom installer relationship map in Downloads](docs/screenshots/downloads-pkg-dark.webp) |

- **DMG:** temporarily mounts supported images read-only, without browsing or launching their apps, and detaches the image after inspection.
- **ZIP:** verifies supported ZIP32 entry paths, sizes, CRCs and contained links before private extraction. When Apple metadata can be faithfully restored and local code signing verifies, shows extracted signing evidence.
- **Flat PKG:** expands the package in restricted private storage, never runs installer scripts, shows contained apps, bounded script/metadata text previews, declared bill-of-materials paths and other payload files. The original installer signature can be checked separately with macOS after explicit confirmation; Apple trust services may be contacted.

Deep inspection has conservative resource and format limits, including a 256 MiB ZIP32 archive limit, 2 GiB expanded-data budget, support for flat XAR packages and unencrypted disk images without a license prompt. Unsupported or incomplete data is labelled, not treated as a security verdict. Runtime, actual granted permissions, and installed-app state are unavailable before installation. A VirusTotal report can be opened only after explicit confirmation using the SHA-256 file digest, never uploading the file.

For a selected regular file or executable in an installed app, open the component inspector and choose **Compute SHA-256**. The fingerprint is calculated from that exact file, not a component-tree or folder digest. A separate **Look up hash on VirusTotal…** confirmation displays that exact SHA-256 and revalidates the inspected path before opening the browser. Symbolic links, hard-link aliases, special files, partial reads and changed files are refused. No background lookup, file upload or VirusTotal verdict is produced by App Anatomy.

The following extended inspection, monitoring, on-device review and MCP features require App Anatomy **0.1.4 or newer**. See [GitHub Releases](https://github.com/laszlo-farkas/app-anatomy/releases) for the latest downloadable version.

### Launchd declarations

The Relationship Map distinguishes Launch Agents and Launch Daemons shipped in the inspected bundle from related plist files found outside an installed bundle. Inspect a node to see its declared label, executable and available launch settings. A bundle-relative executable links to a binary only when the same bundle inspection already identified it. Only the effective program field is treated as an executable reference; arbitrary arguments and environment strings do not establish attribution. A related external launchd declaration links only to an exact already-inspected helper path. These are static declarations, not proof of installation, registration, enablement or an active process; launchd runtime state is not checked. Unreadable declarations and bounded scans are reported as incomplete. App Anatomy does not load, unload, start or stop jobs.

### Download provenance and local observations

Open **Bundle Details** for an installed application to see the local download-source metadata and the recorded quarantine date, when available. The **Downloads** inspector and Finder preview use the same bounded metadata reader. Only normalized HTTP(S) host names and the recorded quarantine date are displayed; full URL paths, credentials, query strings, and quarantine identifiers are not retained in the report. Missing metadata is distinguished from unavailable metadata.

Use **Save Observation** in Bundle Details to retain a local snapshot for the selected, locally signature-verified installed application. Repeated identical observations update the last-observed time rather than making duplicates. History is scoped to the inspected location and signing identity, limited to 20 observations per scope and 200 overall, and can be removed with **Clear This History**. It is an owner-only local file, not browser download history; nothing is collected automatically or uploaded. These are unverified provenance hints, not proof of origin, installation date, or safety.

### Update Monitor

In **Bundle Details**, explicitly enable monitoring for an installed app with a locally verified signing identity. App Anatomy stores that reviewed path and signing scope locally and checks opted-in apps at most hourly, while an inspection window is open. Checks pause when the last window closes; enrollment survives reopening. Disable monitoring to stop future checks, or explicitly clear that app's history. Up to 32 enrolled paths and 12 distinct snapshots per history scope are supported within bounded local stores. No login agent, host-wide automatic enrollment or uploads.

Compare verified version/build, root signature fingerprint, embedded component inventory, declared privacy usage and bundled launchd declarations. A changed root signature fingerprint can reveal a different signed build even when the displayed version is unchanged; it is derived from local root code-directory values, not an exhaustive per-component or whole-file hash. The monitor also separately validates up to 32 eligible nested code candidates offline and compares their selected code-directory fingerprints at exact relative paths, including additions, removals and changed fingerprints. Unreadable, unsigned, aliased or over-budget candidate sets are not comparable; static libraries and the root executable are not part of this nested comparison. Incomplete evidence is not comparable. A changed or invalid signer requires a new review. The monitor also compares catalogued, active signing-capability keys returned for the selected root code architecture when available; it does not retain entitlement values or compare nested code capabilities. A declaration or signing capability is not a granted permission. Actual permissions and network endpoint changes are not monitored here. Local verification is not a notarization, revocation or malware verdict.

### On-device update review

After two distinct verified snapshots, choose **Explain Changes** in Update Monitor. On a Mac with Apple Intelligence available, the on-device system model chooses a review focus from bounded comparison counts and known privacy areas. App Anatomy renders only evidence-derived explanations and retains the other facts. No app identifiers, paths, raw declarations, or entitlement values are supplied to the model. There is no cloud fallback, automatic inference, model conversation storage or malware verdict. When Apple Intelligence is unavailable or cannot select a supported focus, the ordinary verified comparison remains available.

### Siri, Shortcuts and Spotlight

Four native App Shortcuts open the corresponding local App Anatomy view. Try “Inspect an application with App Anatomy”, “Inspect a download with App Anatomy”, “Review privacy with App Anatomy”, or “Review app changes with App Anatomy”. In Shortcuts, the application actions accept an optional exact application name; ambiguous names are left for selection in the app. Download inspection opens the native file chooser. Update Monitor opens the Bundle Details view; it does not turn monitoring on.

These initial authenticated App Intents require accepted App Anatomy terms and open the foreground app to review evidence. They do not read findings aloud, export sensitive details, start another application, grant permissions, or invoke a model. Siri availability and spoken language support depend on the Mac and system settings.

### Read-only MCP for AI clients

The App Anatomy bundle includes a small native stdio MCP server. Explicitly configure one physical, locally signature-verified installed application as the scope. For example, in a client with a standard MCP configuration:

```json
{
  "mcpServers": {
    "app-anatomy": {
      "command": "/Applications/App Anatomy.app/Contents/Helpers/AppAnatomyMCP",
      "args": ["--app", "/Applications/App Anatomy.app"]
    }
  }
}
```

The server captures one offline, immutable static snapshot at startup and exposes six versioned read-only tools: summary, components, declared privacy usage, bundled launchd declarations, root signed capability keys and verified nested signature fingerprints. Detail rows are paginated. The client cannot change the path or call a general-purpose file reader, shell, installer, network lookup or live monitor. No app is launched, no history is changed, and no data is uploaded by App Anatomy. No raw permission database, absolute filesystem path fields, raw usage strings, or entitlement values are exported. Relative names are untrusted evidence. Restart the server to obtain a new snapshot.

The server supports the [MCP 2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25) and earlier compatible handshake over stdio. Configure only clients you trust with the selected app's static evidence; the client may send tool responses to its chosen model or provider. This initial MCP integration is scoped to verified installed bundles, not archive analysis or saved Update Monitor history. To build just the server from source, generate the Xcode project and build the `AppAnatomyMCP` target.

### Finder Quick Look

Select a ZIP, flat PKG or DMG in Finder and press **Space**. App Anatomy provides a native, read-only Quick Look preview with file size, modified date, recognized container marker, recorded source hosts and quarantine date/status. For files up to 8 MiB, the preview can display the exact SHA-256 fingerprint. Larger files deliberately omit hashing in Finder; open App Anatomy for full inspection. The preview never mounts, extracts, executes or makes network requests. macOS manages Quick Look extensions in System Settings.

![App Anatomy Quick Look preview of Cursor's disk image](docs/screenshots/quicklook-dark.webp)

See the [development roadmap](docs/ROADMAP.md) for subsequent inspection and automation features.

## Build and run

Requires macOS 26+, Xcode 26+ with its first-launch components installed, and XcodeGen.
There are no third-party runtime dependencies.

```bash
brew install xcodegen
make build
open '.build/local-development/Build/Products/Release/App Anatomy.app'
```

The local Release build contains Apple Silicon and Intel slices and receives an ad-hoc
signature under a separate development bundle identifier (including its Finder extension),
so it does not claim the distribution extension’s sandbox container. It is not a
Developer ID-signed or notarized distribution build.
Alternatively, run `make open` and build the AppAnatomy scheme in Xcode.
`project.yml` is authoritative; the generated Xcode project is not versioned.
The app icon is generated from `artwork/AppIcon.png` with `make icon`; the generated set
is versioned, so this only needs running when the artwork changes.

## Tests

```bash
swift test
make verify
xcodebuild -project AppAnatomy.xcodeproj -scheme AppAnatomy \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
```

Optional release-witness tests require explicitly supplied, independently verified App Anatomy 0.1.3 and 0.1.2 app bundles. Set `APP_ANATOMY_UPDATE_MONITOR_FIXTURE` and `APP_ANATOMY_UPDATE_MONITOR_PREVIOUS_FIXTURE` to their absolute extracted paths; the original bundles are not modified or launched. `AA_PUBLIC_SIGNED_PROVENANCE_FIXTURE` enables the optional provenance witness. Ordinary regression tests run without these artifacts.

`make verify` runs the same UI-independent engine tests and compiles all native sources.
The fixture suite covers plist parsing, discovery/import validation, traversal limits,
symlinks, cancellation, Mach-O headers/load commands, cache/filter behavior and a locally
signed app whose sealed resource is deliberately modified. Related-file confidence rules, evidence, footprint
arithmetic, deletion-safety judgements and the Safe Uninstall selection and removal rules
are tested against fixture directories, and the live inspectors against this machine's own
process table, so no test depends on which applications happen to be installed.
Compiler/signing tools are used only to build the signing fixture; the inspection engine
never executes inspected code. The pre-install inspector uses fixed macOS readers and restricted private extraction. The fixed expansion wrapper applies a per-file size limit; no archive-provided command or script is executed.

## Use

Select an app, then choose Overview, Contents, Components, Anatomy, Security, Privacy,
Entitlements, Live, Network, Files or Uninstall. Selecting a bundle component reveals its
native inspector, and a running process can be followed back to its component from the
Live pane, which also answers why App Anatomy believes that process belongs to the app. Use `⌘R` to inspect again, `⇧⌘R` to rescan the library and
`⌥⌘I` to toggle the inspector.
The star adds or removes an app from the Watchlist. Settings controls appearance, system
apps, recent history and snapshot cache clearing. Imported paths and collections are stored
locally in UserDefaults. Update checks query GitHub for public release metadata and do not send inspection reports or local file paths.

## Support

Optional PayPal tips help support development, signing, and macOS compatibility. App Anatomy remains free and open source.

<a href="https://paypal.me/laszlofarkas78/5USD">
  <img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-$5-FF8406?style=for-the-badge&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee ($5)">
</a>
&nbsp;
<a href="https://paypal.me/laszlofarkas78">
  <img src="https://img.shields.io/badge/Support%20this%20project-Any%20amount-168B75?style=for-the-badge&logo=paypal&logoColor=white" alt="Support this project (choose any amount)">
</a>

## License

App Anatomy is distributed under the [BSD 3-Clause License](LICENSE).
