#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Signs the app with the Apple Distribution certificate and uploads it to TestFlight (CONTRIBUTING.md, "TestFlight"):
#
# 1. The p12 goes into a keychain of its own, made for this run and deleted at the end.
# 2. ci/asc-profile.py makes an App Store provisioning profile with the App Store Connect API key.
# 3. The archive is signed by hand with that identity and profile: Xcode's automatic signing would look for an Apple
#    Development identity, which CI does not have (and making one with the key needs the Admin role).
# 4. The export signs the app for App Store Connect and uploads it with the same key.
#
#   testflight.sh <build number> <version>
#
# The version is the one of the Gasho.GPUI the app has, and the build number goes up from one upload to the next
# (ci/release-plan.mjs).
#
# Environment: APPLE_TEAM_ID, APPLE_ASC_KEY, APPLE_ASC_KEY_ID, APPLE_ASC_ISSUER_ID, APPLE_DISTRIBUTION_P12 (base64),
# APPLE_DISTRIBUTION_PASSWORD. Run from the repository's root, after XcodeGen wrote app/GashoCanary.xcodeproj.
set -euo pipefail
build_number="$1"
version="$2"
bundle=org.Artofl.gasho.canary
work="${RUNNER_TEMP:-$(mktemp -d)}/testflight"
mkdir -p "$work"
keychain="$work/signing.keychain-db"
keychain_password="$(uuidgen)"

cleanup() {
  security delete-keychain "$keychain" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# 1. The certificate and its key, in a keychain codesign may use without asking.
echo "$APPLE_DISTRIBUTION_P12" | base64 --decode > "$work/distribution.p12"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$work/distribution.p12" -k "$keychain" -P "$APPLE_DISTRIBUTION_PASSWORD" -f pkcs12 \
  -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" > /dev/null
# shellcheck disable=SC2046 # the keychains are one a line, each quoted
security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')
security find-identity -v -p codesigning "$keychain"
serial=$(security find-certificate -c "Apple Distribution" -p "$keychain" | openssl x509 -noout -serial | cut -d= -f2)

# 2. The profile, made fresh each time.
profile=$(python3 -I ci/asc-profile.py "$bundle" "$serial")
echo "Provisioning profile: $profile"

# The key as a file, for xcodebuild.
key="$work/AuthKey_$APPLE_ASC_KEY_ID.p8"
printf '%s\n' "$APPLE_ASC_KEY" > "$key"
auth=(-authenticationKeyPath "$key" -authenticationKeyID "$APPLE_ASC_KEY_ID" -authenticationKeyIssuerID "$APPLE_ASC_ISSUER_ID")

# 3. The archive, signed by hand.
xcodebuild -project app/GashoCanary.xcodeproj -scheme GashoCanary -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/GashoCanary.xcarchive" archive \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" \
  PROVISIONING_PROFILE_SPECIFIER="$profile" MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build_number" \
  OTHER_CODE_SIGN_FLAGS="--keychain $keychain"

# 4. Signed for App Store Connect and uploaded to TestFlight.
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$APPLE_TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key>
  <dict><key>$bundle</key><string>$profile</string></dict>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
  <key>testFlightInternalTestingOnly</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$work/GashoCanary.xcarchive" -exportOptionsPlist "$work/ExportOptions.plist" \
  -exportPath "$work/export" "${auth[@]}"

echo "Uploaded $version ($build_number) of $bundle to TestFlight."
