#!/bin/zsh
# Builds PlusOne for Mac, signs it with Developer ID, notarizes it and
# installs it in /Applications. Safari loads the extension only from a
# Developer ID signed, notarized app.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/.appstoreconnect/asc.env
KEYFILE=$(ls ~/.appstoreconnect/private_keys/AuthKey_*.p8 | head -1)
KEYID=$(basename "$KEYFILE" .p8 | sed 's/AuthKey_//')

xcodegen generate >/dev/null
rm -rf build/PlusOneMac.xcarchive build/PlusOneMac-export
xcodebuild archive -project PlusOne.xcodeproj -scheme PlusOneMac -configuration Release \
  -destination 'generic/platform=macOS' -archivePath build/PlusOneMac.xcarchive -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet
cat > build/ExportOptions-DeveloperID.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>76DJ96729W</string>
</dict></plist>
PLIST
# Uses the Xcode account's cloud-managed Developer ID certificate.
xcodebuild -exportArchive -archivePath build/PlusOneMac.xcarchive -exportPath build/PlusOneMac-export \
  -exportOptionsPlist build/ExportOptions-DeveloperID.plist -allowProvisioningUpdates -quiet
ditto -c -k --keepParent build/PlusOneMac-export/PlusOne.app build/PlusOneMac-export/PlusOne.zip
xcrun notarytool submit build/PlusOneMac-export/PlusOne.zip \
  --key "$KEYFILE" --key-id "$KEYID" --issuer "$ASC_ISSUER_ID" --wait
xcrun stapler staple build/PlusOneMac-export/PlusOne.app

pkill -x PlusOne || true
rm -rf /Applications/PlusOne.app
ditto build/PlusOneMac-export/PlusOne.app /Applications/PlusOne.app
open /Applications/PlusOne.app
