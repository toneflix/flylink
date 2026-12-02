#!/bin/sh
# Makes FlyyLink.xcodeproj from project.yml, pinned to the same package versions as the Mac app.
set -eu
cd "$(dirname "$0")/.."

xcodegen generate --quiet

resolved=FlyyLink.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$resolved"
cp ../macos/Package.resolved "$resolved/Package.resolved"
