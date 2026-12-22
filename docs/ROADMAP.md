# App Anatomy development roadmap

Approved priorities, December 2026. Preserve local-first inspection, evidence provenance, explicit network consent and read-only defaults. Ship independently reviewed, tested increments.

| Priority | Feature | Delivery / acceptance criteria |
| --- | --- | --- |
| P0 | Pre-install ZIP, PKG, DMG inspection | Phase 1: bounded read-only container inventory and metadata (ZIP entry names, flat PKG XAR entries, DMG image metadata). Phase 2: bounded deep static inspection of nested apps, local signature evidence, native Downloads collection, installer script/BOM inventory, read-only image mounts and isolated extraction with traversal, symlink, resource and cleanup protections. Expand format/size compatibility incrementally; never run installer scripts. |
| P0 | Finder Quick Look | Native sandboxed preview extension: bounded marker, local source host/quarantine hints and small-file fingerprint for supported file types; no network, extraction or execution during previews. |
| P1 | Download provenance | Phase 1: local download source hints and quarantine metadata on regular downloads. Extend to bundles, explain missing or untrusted metadata. |
| P1 | VirusTotal | Phase 1: explicit hash-only external report lookup for downloads; no upload or background requests, no fabricated verdicts. Extend exact executable/file SHA-256 lookup; offer API integration only with opt-in and explicit network disclosure. |
| P1 | Launch agents and daemons | Identify bundled and installed declarations, link to owning app using evidence, distinguish declared vs observed launch state. |
| P1 | Update monitor | Opt-in local baseline for watched apps, reliable change detection; report new entitlements, signatures and components. Never silently present network observations as evidence of new permissions or malware. |
| P1 | Local AI explanation | Apple Foundation Models on-device SystemLanguageModel only; structured evidence inputs and cited explanations. Disable AI when unavailable; no cloud fallback, invented verdicts or remote disclosure. |
| P1 | MCP server | Read-only inspection tools, structured versioned responses, stdio transport, explicit path scope and no unsolicited uploads or actions. |
| P2 | PDF report | Shareable, printable report preserving evidence, dates, source labels and unknown results; review/redact local paths. |
| P2 | Older macOS versions | Audit availability, UI fallbacks and test matrix before changing the minimum deployment target. |

## Product direction: on-device update monitoring

Opt-in monitoring extends inspection with a local, identity-bound timeline of updates.
Compare version, signature, embedded components and declared privacy purposes.
A declaration is not permission granted; network endpoints must be actual observations
with comparable time windows and explicit unavailable states. Provide deterministic,
evidence-backed reports before optional local AI explanation or MCP access.

## Release checklist

- Swift unit tests, Xcode build, manual Mac smoke tests with valid and damaged ZIP/PKG/DMG examples.
- Review parsing, bounded resources, private data handling and explicit user choices.
- Update README, in-app text and product website when a feature actually ships.
- Sign, notarize and publish a new release only after verification.
