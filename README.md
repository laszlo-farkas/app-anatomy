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
<a href="https://paypal.me/laszlofarkas78/8USD">
  <img src="https://img.shields.io/badge/Buy%20me%20a%20beer-$8-D48E27?style=for-the-badge&logo=beer&logoColor=white" alt="Buy me a beer ($8)">
</a>

<br>

<p><a href="#watch-the-demo">Demo</a> · <a href="#inside-real-macos-apps">Screenshots</a> · <a href="#install-and-update">Install</a> · <a href="#explore-an-app">Features</a> · <a href="#build-and-run">Build</a> · <a href="#support">Support</a> · <a href="https://github.com/laszlo-farkas/app-anatomy/releases/latest">Releases</a></p>

</div>

Inspect a download before installing it, or pick an installed app and look inside. App Anatomy maps the executables, frameworks, and extensions it ships and shows the evidence behind their relationships. For running apps, you can inspect the processes, open files, and network connections that macOS makes visible.

[Download for Mac](https://laszlo-farkas.com/apps/app-anatomy/) · [GitHub Releases](https://github.com/laszlo-farkas/app-anatomy/releases)

![App Anatomy’s dark-mode Overview inspecting Safari](docs/screenshots/overview-dark.webp)

## Watch the demo

<a href="https://youtu.be/KCJfXYOnFkE">
  <img src="https://i.ytimg.com/vi/KCJfXYOnFkE/maxresdefault.jpg" width="640" alt="Play the 34-second App Anatomy trailer on YouTube" />
</a>

[Watch the 34-second trailer](https://youtu.be/KCJfXYOnFkE) · [Watch the full walkthrough](https://youtu.be/qac42ak1TIY)

[Watch pre-install inspection & Finder Quick Look (3:40)](https://youtu.be/ej7iRDqDHa8) · [Watch on the website](https://laszlo-farkas.com/apps/app-anatomy/#pre-install)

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

### Finder Quick Look

Select a ZIP, flat PKG or DMG in Finder and press **Space**. App Anatomy provides a native, read-only Quick Look preview with file size, modified date, recognized container marker, recorded source host and quarantine hints. For files up to 8 MiB, the preview can display the exact SHA-256 fingerprint. Larger files deliberately omit hashing in Finder; open App Anatomy for full inspection. The preview never mounts, extracts, executes or makes network requests. macOS manages Quick Look extensions in System Settings.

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
<a href="https://paypal.me/laszlofarkas78/8USD">
  <img src="https://img.shields.io/badge/Buy%20me%20a%20beer-$8-D48E27?style=for-the-badge&logo=beer&logoColor=white" alt="Buy me a beer ($8)">
</a>

## License

App Anatomy is distributed under the [BSD 3-Clause License](LICENSE).
