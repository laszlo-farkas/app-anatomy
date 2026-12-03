.PHONY: project open test verify build cli icon

project:
	xcodegen generate

open: project
	open AppAnatomy.xcodeproj

test:
	swift test

verify:
	./scripts/verify.sh

build:
	./scripts/build.sh

# The command-line tool, built from the same engine sources as the application.
cli:
	./scripts/cli.sh

# Regenerates the icon set from artwork/AppIcon.png. The result is versioned, so this
# only needs running when the artwork changes.
icon:
	xcrun swiftc -swift-version 6 scripts/generate-icon.swift -o .build/generate-icon
	.build/generate-icon artwork/AppIcon.png AppAnatomy/Assets.xcassets/AppIcon.appiconset
