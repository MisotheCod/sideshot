#!/usr/bin/env bash
#
# Build Sideshot, sign the archive with Sparkle's EdDSA key, and stage a
# GitHub release that includes the appcast.xml the app actually polls.
#
#   ./release.sh "Release notes here"
#
# Requirements:
#   - gh authenticated for MisotheCod/sideshot
#   - the Sparkle EdDSA private key in your login keychain
#     (regenerate once with: sparkle/bin/generate_keys)
#   - the Sparkle release tools; this script downloads them if missing
#   - python3 for archive and appcast validation
#
set -euo pipefail

REPO="MisotheCod/sideshot"
SPARKLE_VER="2.10.1"
SPARKLE_DIR="${SPARKLE_DIR:-/tmp/sparkle}"

cd "$(dirname "$0")"

# Regenerate FIRST: Info.plist is produced by xcodegen from project.yml, so
# reading the version before this would pick up the previous release's value.
echo "==> Generating project"
xcodegen generate >/dev/null

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Sideshot/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Sideshot/Info.plist)
TAG="v${VERSION}"
NOTES="${1:-Sideshot ${TAG}}"

echo "==> Releasing Sideshot ${VERSION} (build ${BUILD})"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "!! Working tree is dirty. Commit first." >&2
  exit 1
fi

fail() { printf '!! %s\n' "$*" >&2; exit 1; }
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "${BUILD}" =~ ^[0-9]+$ ]] || fail "Expected a numeric three-part version and integer build number."

git show-ref --verify --quiet "refs/tags/${TAG}" && fail "Tag ${TAG} already exists locally. Bump the version; this script will not replace it."
REMOTE_TAG=$(git ls-remote --refs origin "refs/tags/${TAG}") || fail "Could not check origin for ${TAG}; stopping."
[[ -z "${REMOTE_TAG}" ]] || fail "Tag ${TAG} already exists on origin. Bump the version; this script will not replace it."
RELEASE_COMMIT=$(git rev-parse HEAD)

WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT
STAGE="${WORK}/assets"
DERIVED_DATA="${WORK}/DerivedData"
mkdir -p "${STAGE}"

if [[ ! -x "${SPARKLE_DIR}/bin/generate_appcast" ]]; then
  echo "==> Fetching Sparkle ${SPARKLE_VER} tools"
  mkdir -p "${SPARKLE_DIR}"
  curl -fsSL -o "${SPARKLE_DIR}/sparkle.tar.xz" \
    "https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VER}/Sparkle-${SPARKLE_VER}.tar.xz"
  tar -xf "${SPARKLE_DIR}/sparkle.tar.xz" -C "${SPARKLE_DIR}"
fi

echo "==> Building (universal, Release)"
# Sign manually after the build. Ad-hoc signing changes the cdhash every time, and
# macOS then treats each build as a new app, wiping Screen Recording permission on
# every update. A real identity yields a stable designated requirement instead.
xcodebuild -project Sideshot.xcodeproj -scheme Sideshot -configuration Release \
  -derivedDataPath "${DERIVED_DATA}" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build >/dev/null

APP="${DERIVED_DATA}/Build/Products/Release/Sideshot.app"
[[ -x "${APP}/Contents/MacOS/Sideshot" && -s "${APP}/Contents/Info.plist" ]] || fail "Build did not produce the expected app bundle."
BUNDLE_VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")
BUNDLE_BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP}/Contents/Info.plist")
[[ "${BUNDLE_VERSION}" == "${VERSION}" && "${BUNDLE_BUILD}" == "${BUILD}" ]] || fail "Built app version/build does not match ${VERSION} (${BUILD})."

SIGN_ID="${SIDESHOT_SIGN_ID:-Apple Development: Cameron Robinson (UZ77KFPK83)}"
echo "==> Signing with ${SIGN_ID}"
codesign --force --deep --options runtime --timestamp=none \
  --sign "${SIGN_ID}" \
  --entitlements Sideshot/Sideshot.entitlements \
  "${APP}"
codesign --verify --deep --strict "${APP}"
codesign -d -r- "${APP}" 2>&1 | grep -i "designated" || true

ZIP_NAME="Sideshot-${TAG}.zip"
echo "==> Archiving ${ZIP_NAME}"
ditto -c -k --sequesterRsrc --keepParent "${APP}" "${STAGE}/${ZIP_NAME}"
printf '## Sideshot %s\n\n%s\n' "${TAG}" "${NOTES}" > "${STAGE}/Sideshot-${TAG}.md"

echo "==> Signing archive and writing appcast.xml"
"${SPARKLE_DIR}/bin/generate_appcast" "${STAGE}" \
  --download-url-prefix "https://github.com/${REPO}/releases/download/${TAG}/"

# The app polls releases/latest/download/appcast.xml, so every release MUST
# carry appcast.xml as an asset or every installed copy gets a 404.
echo "==> Validating the release assets"
python3 - "${STAGE}" "${ZIP_NAME}" "${TAG}" "${VERSION}" "${BUILD}" "${REPO}" > "${WORK}/signature.txt" <<'PY'
from base64 import b64decode
from pathlib import Path
import plistlib
import sys
import xml.etree.ElementTree as ET
from zipfile import ZipFile

stage, zip_name, tag, version, build, repo = sys.argv[1:]
root = Path(stage)
archive = root / zip_name
appcast = root / "appcast.xml"
notes = root / f"Sideshot-{tag}.md"

def require(condition, message):
    if not condition:
        raise SystemExit(f"!! {message}")

for asset in (archive, appcast, notes):
    require(asset.is_file() and asset.stat().st_size > 0, f"Missing or empty asset: {asset.name}")
with ZipFile(archive) as bundle:
    require(bundle.testzip() is None, "Release ZIP failed integrity check.")
    plist = plistlib.loads(bundle.read("Sideshot.app/Contents/Info.plist"))
    require(plist.get("CFBundleIdentifier") == "com.cam.sideshot", "Unexpected bundle identifier.")
    require(plist.get("CFBundleShortVersionString") == version and plist.get("CFBundleVersion") == build,
            "Archived app version/build does not match the release.")
    require(bundle.getinfo("Sideshot.app/Contents/MacOS/Sideshot").file_size > 0,
            "Archived app executable is missing or empty.")

ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
feed = ET.parse(appcast).getroot()
items = feed.findall("./channel/item")
require(len(items) == 1, "Expected exactly one appcast item for the new release.")
item = items[0]
enclosures = item.findall("enclosure")
require(len(enclosures) == 1, "Expected exactly one appcast download.")
enclosure = enclosures[0]
require((item.findtext(ns + "version") or enclosure.get(ns + "version")) == build,
        "Appcast build does not match the archive.")
require((item.findtext(ns + "shortVersionString") or enclosure.get(ns + "shortVersionString")) == version,
        "Appcast version does not match the archive.")
require(enclosure.get("url") == f"https://github.com/{repo}/releases/download/{tag}/{zip_name}",
        "Appcast points to the wrong download.")
require(enclosure.get("length") == str(archive.stat().st_size), "Appcast download length does not match the ZIP.")
signature = enclosure.get(ns + "edSignature", "")
public_key = plist.get("SUPublicEDKey", "")
require(len(b64decode(signature, validate=True)) == 64, "Appcast enclosure has no valid-format EdDSA signature.")
require(len(b64decode(public_key, validate=True)) == 32, "Archived app has no valid-format Sparkle public key.")
print(public_key)
print(signature)
PY

cat > "${WORK}/verify-sparkle.swift" <<'SWIFT'
import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 4,
      let publicKey = Data(base64Encoded: args[2]),
      let signature = Data(base64Encoded: args[3]) else {
    fatalError("Invalid Ed25519 verification inputs.")
}
do {
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
    let archive = try Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe)
    guard key.isValidSignature(signature, for: archive) else {
        fputs("!! Sparkle signature does not verify against the archived app's SUPublicEDKey.\n", stderr)
        exit(1)
    }
} catch {
    fputs("!! Could not verify the Sparkle signature: \(error)\n", stderr)
    exit(1)
}
SWIFT
{
  IFS= read -r PUBLIC_KEY
  IFS= read -r SIGNATURE
} < "${WORK}/signature.txt"
xcrun swift "${WORK}/verify-sparkle.swift" "${STAGE}/${ZIP_NAME}" "${PUBLIC_KEY}" "${SIGNATURE}"

[[ "$(git rev-parse HEAD)" == "${RELEASE_COMMIT}" && -z "$(git status --porcelain)" ]] \
  || fail "Source changed during the build; refusing to publish."

echo "==> Staging draft release ${TAG}"
git tag "${TAG}" "${RELEASE_COMMIT}"
git push -q origin "refs/tags/${TAG}:refs/tags/${TAG}"
gh release create "${TAG}" -R "${REPO}" --verify-tag --draft \
  "${STAGE}/${ZIP_NAME}" "${STAGE}/appcast.xml" "${STAGE}/Sideshot-${TAG}.md" \
  --title "Sideshot ${TAG}" --notes "${NOTES}"

echo "==> Draft assets uploaded. Verify all three GitHub assets before publishing."
echo "    After verification: gh release edit ${TAG} -R ${REPO} --draft=false"
echo "    Public feed after publication: https://github.com/${REPO}/releases/latest/download/appcast.xml"
