#!/usr/bin/env python3
"""Verify the initial navigation-only App Shortcuts metadata in a built app."""
import json
import pathlib
import sys

app = pathlib.Path(sys.argv[1])
metadata = app / "Contents/Resources/Metadata.appintents/extract.actionsdata"
data = json.loads(metadata.read_text())
expected = {
    "InspectInstalledApplicationIntent", "InspectDownloadIntent",
    "ReviewPrivacyIntent", "ReviewUpdateMonitorIntent",
}
assert set(data["actions"]) == expected
assert {row["actionIdentifier"] for row in data["autoShortcuts"]} == expected
for name, action in data["actions"].items():
    assert action["openAppWhenRun"] is True, name
    assert action["isAuthPolExplicit"] is True, name
    assert action["authenticationPolicy"] == 1, name
    assert action["isDiscoverable"] is True, name
    print(name, "foreground, authenticated, discoverable")
