#!/bin/sh
# A zipped Nano for other Macs, signed with this Mac's Apple Development
# certificate. Without a Developer ID it is not notarized, so each Mac lets it
# through Gatekeeper once: System Settings > Privacy & Security > Open Anyway,
# or `xattr -dr com.apple.quarantine /Applications/Nano.app`. The certificate
# stays the same from release to release, so Accessibility and the other
# permissions survive an update. It never touches /Applications.
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

# A release is a commit someone can find again.
if [ -n "$(git -C "$project_root" status --porcelain)" ]; then
    echo 'Commit or stash your changes first; a release is built from a commit.' >&2
    exit 1
fi

# Apple silicon only: FluidAudio's Float16 does not exist on Intel Macs.
"$project_root/tools/build-local-signed.sh"

app="$project_root/DerivedData/SessionPasteSigned/Build/Products/Release/Nano.app"
archs=$(lipo -archs "$app/Contents/MacOS/Nano")

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
out="$project_root/DerivedData/Nano-$version.zip"
rm -f "$out"
# ditto keeps the signature and the bundle's symlinks; plain zip breaks both.
ditto -c -k --sequesterRsrc --keepParent "$app" "$out"
echo "Built $out ($archs, commit $(git -C "$project_root" rev-parse --short HEAD))"
shasum -a 256 "$out"
