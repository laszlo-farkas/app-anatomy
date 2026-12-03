# App Anatomy

**See what’s inside a Mac app, and what it does when it runs.**

App Anatomy is a native macOS 26+ inspector. Open an app to explore its bundle, follow the relationships between its components, and distinguish what it declares from what you can actually observe.

On first launch, the macOS app asks you to accept its Terms of Use. You can read them again in Settings.

## Install and update

Download the universal ZIP from [GitHub Releases](https://github.com/laszlo-farkas/app-anatomy/releases), unzip it, and move **App Anatomy.app** to Applications. The release runs on Apple Silicon and Intel Macs with macOS 26 or later.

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

## Screenshots

| Bundle contents and components | Code signature and notarization |
| --- | --- |
| ![Calculator's component inspector](docs/screenshots/components-light.png) | ![Calculator's Apple system signature in App Anatomy](docs/screenshots/signature-light.png) |
| **Relationships graph** | **Privacy inspector** |
| ![The relationships between Calculator's bundle components](docs/screenshots/relationships-plain.png) | ![Privacy declarations, capabilities, permissions and observed activity shown separately](docs/screenshots/privacy-light.png) |

## Build and run

Requires macOS 26+, Xcode 26+ with its first-launch components installed, and XcodeGen.
There are no third-party runtime dependencies.

```bash
brew install xcodegen
make build
open '.build/release/Build/Products/Release/App Anatomy.app'
```

The local Release build contains Apple Silicon and Intel slices and receives an ad-hoc
signature. It is not a Developer ID-signed or notarized distribution build.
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
never invokes shell tools.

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

App Anatomy is free. If you’d like to support development, you can [buy me a coffee ($5)](https://paypal.me/laszlofarkas78/5USD) or [a beer ($8)](https://paypal.me/laszlofarkas78/8USD).

## License

App Anatomy is distributed under the [BSD 3-Clause License](LICENSE).
