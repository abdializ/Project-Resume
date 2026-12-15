#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HOST_PROJECT_DIR="$ROOT_DIR/Project Resume Host"
HOST_PROJECT_PATH="$HOST_PROJECT_DIR/Project Resume Host.xcodeproj"
HOST_SCHEME="${PROJECT_RESUME_SCHEME:-Project Resume}"
HOST_APP_NAME="Project Resume"
APP_NAME="Project Resume Beta"
DIST_DIR="$ROOT_DIR/dist"
INSTALL_DIR="${PROJECT_RESUME_INSTALL_DIR:-$HOME/Applications}"
APP_BUNDLE="$INSTALL_DIR/$APP_NAME.app"
ZIP_PATH="$DIST_DIR/Project-Resume-Beta.zip"
APPCAST_PATH="$DIST_DIR/appcast.xml"
APP_VERSION="${PROJECT_RESUME_VERSION:-100001}"
APP_BUILD="${PROJECT_RESUME_BUILD:-100001}"
LOCAL_SIGNING="${PROJECT_RESUME_LOCAL_SIGNING:-0}"
TEMP_DIR="$(mktemp -d /tmp/projectresume-beta-build.XXXXXX)"
DERIVED_DATA_PATH="$TEMP_DIR/DerivedData"
SIGNATURE_INFO_PATH="$TEMP_DIR/sparkle-signature.json"
SPARKLE_KEYS_DIR="$ROOT_DIR/.sparkle"
TEMP_OUTPUT_DIR="$(mktemp -d /tmp/projectresume-beta-bundle.XXXXXX)"
TEMP_APP_BUNDLE="$TEMP_OUTPUT_DIR/$APP_NAME.app"
BUILT_APP_PATH="$DERIVED_DATA_PATH/Build/Products/Release/$HOST_APP_NAME.app"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if [[ -z "${HOME:-}" ]]; then
  echo "HOME must be set to build the beta app." >&2
  exit 1
fi

mkdir -p "$DIST_DIR" "$INSTALL_DIR"
xattr -cr "$HOST_PROJECT_DIR" 2>/dev/null || true
rm -rf "$APP_BUNDLE" "$ZIP_PATH" "$APPCAST_PATH"
trap 'rm -rf "$TEMP_DIR" "$TEMP_OUTPUT_DIR"' EXIT

xcodebuild \
  -project "$HOST_PROJECT_PATH" \
  -scheme "$HOST_SCHEME" \
  -configuration Release \
  -destination "platform=macOS" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  -allowProvisioningUpdates \
  MARKETING_VERSION="$APP_VERSION" \
  CURRENT_PROJECT_VERSION="$APP_BUILD" \
  build

if [[ ! -d "$BUILT_APP_PATH" ]]; then
  echo "Release app bundle not found at $BUILT_APP_PATH" >&2
  exit 1
fi

ditto "$BUILT_APP_PATH" "$TEMP_APP_BUNDLE"

SIGNING_DETAILS="$(codesign -dvv "$BUILT_APP_PATH" 2>&1)"
SIGNING_IDENTITY="$(printf '%s
' "$SIGNING_DETAILS" | sed -n 's/^Authority=//p' | head -n 1)"
if [[ -z "$SIGNING_IDENTITY" ]]; then
  echo "Could not determine signing identity from $BUILT_APP_PATH" >&2
  printf '%s
' "$SIGNING_DETAILS" >&2
  exit 1
fi

SPARKLE_PUBLIC_KEY="$(swift "$ROOT_DIR/scripts/sparkle_sign.swift" public-key "$SPARKLE_KEYS_DIR")"
INFO_PLIST="$TEMP_APP_BUNDLE/Contents/Info.plist"

/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $APP_BUILD" "$INFO_PLIST"
if /usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$INFO_PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :SUFeedURL http://127.0.0.1:8757/appcast.xml" "$INFO_PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string http://127.0.0.1:8757/appcast.xml" "$INFO_PLIST"
fi
if /usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$INFO_PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $SPARKLE_PUBLIC_KEY" "$INFO_PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $SPARKLE_PUBLIC_KEY" "$INFO_PLIST"
fi
if /usr/libexec/PlistBuddy -c "Print :PRIsBetaBuild" "$INFO_PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :PRIsBetaBuild true" "$INFO_PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :PRIsBetaBuild bool true" "$INFO_PLIST"
fi

xattr -cr "$TEMP_APP_BUNDLE"
if [[ "$LOCAL_SIGNING" == "1" ]]; then
  # A free-team provisioning profile expires after seven days. For a local
  # installation, remove those profiles and re-sign every nested component
  # with the same longer-lived certificate. Provisioning-bound app-group
  # entitlements are intentionally omitted; Contacts, Apple Events, Messages,
  # hardened runtime, and Sparkle updates remain available.
  find "$TEMP_APP_BUNDLE" -name embedded.provisionprofile -type f -delete
  codesign \
    --force \
    --deep \
    --sign "$SIGNING_IDENTITY" \
    --options runtime \
    "$TEMP_APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
  codesign \
    --force \
    --sign "$SIGNING_IDENTITY" \
    --options runtime \
    --entitlements "$ROOT_DIR/scripts/local-adhoc-extension.entitlements" \
    "$TEMP_APP_BUNDLE/Contents/PlugIns/ProjectResumeWidgetsExtension.appex"
  codesign \
    --force \
    --sign "$SIGNING_IDENTITY" \
    --options runtime \
    --entitlements "$ROOT_DIR/scripts/local-adhoc.entitlements" \
    "$TEMP_APP_BUNDLE"
else
  codesign --force --deep --sign "$SIGNING_IDENTITY" --options runtime --preserve-metadata=entitlements,requirements,flags "$TEMP_APP_BUNDLE"
fi

rm -rf "$APP_BUNDLE"
ditto "$TEMP_APP_BUNDLE" "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE"
if [[ "$LOCAL_SIGNING" == "1" ]]; then
  codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
else
  codesign --force --deep --sign "$SIGNING_IDENTITY" --options runtime --preserve-metadata=entitlements,requirements,flags "$APP_BUNDLE"
fi

ditto -c -k --sequesterRsrc --keepParent "$TEMP_APP_BUNDLE" "$ZIP_PATH"
swift "$ROOT_DIR/scripts/sparkle_sign.swift" sign "$ZIP_PATH" "$SPARKLE_KEYS_DIR" > "$SIGNATURE_INFO_PATH"
SPARKLE_SIGNATURE="$(plutil -extract signature raw -expect string -o - "$SIGNATURE_INFO_PATH")"
SPARKLE_ZIP_SIZE="$(plutil -extract fileSize raw -expect integer -o - "$SIGNATURE_INFO_PATH")"
APPCAST_DATE="$(LC_ALL=en_US.UTF-8 date -u +"%a, %d %b %Y %H:%M:%S +0000")"

cat > "$APPCAST_PATH" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>${APP_NAME}</title>
    <link>http://127.0.0.1:8757/appcast.xml</link>
    <description>Project Resume Beta updates</description>
    <language>en</language>
    <item>
      <title>Version ${APP_VERSION} (${APP_BUILD})</title>
      <pubDate>${APPCAST_DATE}</pubDate>
      <enclosure
        url="Project-Resume-Beta.zip"
        sparkle:version="${APP_BUILD}"
        sparkle:shortVersionString="${APP_VERSION}"
        sparkle:edSignature="${SPARKLE_SIGNATURE}"
        length="${SPARKLE_ZIP_SIZE}"
        type="application/octet-stream" />
      <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
    </item>
  </channel>
</rss>
EOF


echo "Beta app created:"
echo "  $APP_BUNDLE"
echo "Zip archive created:"
echo "  $ZIP_PATH"
echo "Sparkle appcast created:"
echo "  $APPCAST_PATH"
echo "Built from host project:"
echo "  $HOST_PROJECT_PATH"
