#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
  cat <<'EOF'
Usage: scripts/testflight.sh <archive|export|upload> <build-number>

  archive  Build a signed Release archive for iOS.
  export   Archive and export an App Store IPA locally.
  upload   Archive and upload to App Store Connect for TestFlight.

Use an unused, increasing build number (1–9999) for each upload.
Artifacts and logs: .build/testflight/<build-number>/<timestamp>/
Optional API credentials are read from .env.testflight or the environment.
EOF
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi
if [[ $# != 2 ]]; then usage >&2; exit 1; fi
ACTION="$1"
BUILD_NUMBER="$2"
case "$ACTION" in archive|export|upload) ;; *) usage >&2; exit 1 ;; esac
if [[ ! "$BUILD_NUMBER" =~ ^[1-9][0-9]{0,3}$ ]]; then
  echo "Build number must be an integer from 1 to 9999." >&2
  exit 1
fi

if [[ -f .env.testflight ]]; then source .env.testflight; fi
AUTH=(-allowProvisioningUpdates)
if [[ -n "${ASC_KEY_PATH:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}" ]]; then
  if [[ -z "${ASC_KEY_PATH:-}" || -z "${ASC_KEY_ID:-}" || -z "${ASC_ISSUER_ID:-}" ]]; then
    echo "Set ASC_KEY_PATH, ASC_KEY_ID, and ASC_ISSUER_ID together." >&2
    exit 1
  fi
  if [[ ! -r "$ASC_KEY_PATH" ]]; then
    echo "ASC_KEY_PATH must point to a readable .p8 key." >&2
    exit 1
  fi
  AUTH+=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

command -v xcodegen >/dev/null || { echo "Install XcodeGen: brew install xcodegen" >&2; exit 1; }
xcodegen generate
OUTPUT="$ROOT/.build/testflight/$BUILD_NUMBER/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$OUTPUT"
ARCHIVE="$OUTPUT/Harta.xcarchive"

xcodebuild -project Harta.xcodeproj -scheme Harta -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  -derivedDataPath "$ROOT/.build/TestFlightDerivedData" \
  -onlyUsePackageVersionsFromResolvedFile \
  "${AUTH[@]}" "CURRENT_PROJECT_VERSION=$BUILD_NUMBER" archive \
  2>&1 | tee "$OUTPUT/archive.log"

# Verify the actual archived app so a missing local secret or CarPlay misconfiguration cannot reach testers.
python3 - "$ARCHIVE/Products/Applications/Harta.app" <<'PYVERIFY'
import pathlib
import plistlib
import subprocess
import sys

app_path = pathlib.Path(sys.argv[1])
with open(app_path / "Info.plist", "rb") as source:
    info = plistlib.load(source)
key = info.get("StadiaMapsAPIKey", "").strip()
if not key or key.startswith("$(") or key == "your-stadia-api-key":
    sys.exit("Archive rejected: configure the Stadia key in Configuration/Local.xcconfig and rebuild.")
tomtom = info.get("TomTomAPIKey", "").strip()
has_tomtom = bool(tomtom and not tomtom.startswith("$(") and tomtom != "your-tomtom-api-key")
proxy_url = info.get("HartaProxyBaseURL", "").strip()
has_proxy = bool(proxy_url and not proxy_url.startswith("$("))
if has_proxy and has_tomtom:
    print(
        "WARNING: Both HartaProxyBaseURL and TomTomAPIKey are set in this Release archive; "
        "omit TOMTOM_API_KEY so no TomTom key is embedded in the binary.",
        file=sys.stderr,
    )
if not info.get("CKSharingSupported"):
    sys.exit("Archive rejected: CloudKit sharing support is missing.")
manifest = info.get("UIApplicationSceneManifest", {})
scenes = manifest.get("UISceneConfigurations", {})
if "CPTemplateApplicationSceneSessionRoleApplication" not in scenes:
    sys.exit("Archive rejected: CarPlay navigation scene configuration is missing.")
if not manifest.get("CPSupportsDashboardNavigationScene") or "CPTemplateApplicationDashboardSceneSessionRoleApplication" not in scenes:
    sys.exit("Archive rejected: CarPlay Dashboard scene configuration is missing.")
raw_entitlements = subprocess.check_output(
    ["codesign", "-d", "--entitlements", "-", "--xml", str(app_path)],
    stderr=subprocess.DEVNULL,
)
entitlements = plistlib.loads(raw_entitlements)
if entitlements.get("com.apple.developer.carplay-maps") is not True:
    sys.exit("Archive rejected: com.apple.developer.carplay-maps entitlement is missing.")
other_carplay = [
    k for k in entitlements
    if k.startswith("com.apple.developer.carplay-") and k != "com.apple.developer.carplay-maps"
]
if other_carplay:
    sys.exit(f"Archive rejected: conflicting CarPlay entitlements present: {', '.join(other_carplay)}")
print(
    f"Archive verified: Stadia key present, "
    f"TomTom {'via proxy' if has_proxy else ('direct key present' if has_tomtom else 'not configured')}, "
    "CloudKit sharing enabled, CarPlay navigation and CarPlay Dashboard scenes present, and com.apple.developer.carplay-maps entitlement signed. Key values hidden."
)
PYVERIFY

if [[ "$ACTION" == archive ]]; then
  echo "Archive ready: $ARCHIVE"
  exit 0
fi

DESTINATION=export
if [[ "$ACTION" == upload ]]; then DESTINATION=upload; fi
cat > "$OUTPUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DESTINATION</string>
  <key>signingStyle</key><string>automatic</string>
  <key>iCloudContainerEnvironment</key><string>Production</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
  <key>testFlightInternalTestingOnly</key><false/>
</dict></plist>
EOF

xcodebuild -exportArchive -archivePath "$ARCHIVE" \
  -exportPath "$OUTPUT/export" -exportOptionsPlist "$OUTPUT/ExportOptions.plist" \
  "${AUTH[@]}" 2>&1 | tee "$OUTPUT/$ACTION.log"
echo "Completed $ACTION for build $BUILD_NUMBER. Artifacts: $OUTPUT"
