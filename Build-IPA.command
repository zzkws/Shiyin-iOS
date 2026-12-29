#!/bin/zsh
set -euo pipefail
cd "${0:a:h}"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
xcodebuild -project Shiyin.xcodeproj -scheme Shiyin -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$tmp/Build" -jobs 4 CODE_SIGNING_ALLOWED=NO SWIFT_OPTIMIZATION_LEVEL=-O "OTHER_SWIFT_FLAGS=\$(inherited) -file-prefix-map \"$PWD=/src\" -debug-prefix-map \"$PWD=/src\"" build
mkdir -p "$tmp/Payload" "$PWD/build"
cp -R "$tmp/Build/Build/Products/Release-iphoneos/Shiyin.app" "$tmp/Payload/"
app="$tmp/Payload/Shiyin.app"
value() { plutil -extract "$1" raw -o - "$app/Info.plist"; }
[[ "$(value CFBundleIdentifier)" == app.shiyin.vow.dev6b265acc && "$(value DTPlatformName)" == iphoneos ]]
[[ ! -e "$app/embedded.mobileprovision" && ! -e "$app/_CodeSignature" ]]
xcrun lipo -verify_arch arm64 "$app/Shiyin"
for file in sample.json LetterKit.html TraceKit.html PrivacyInfo.xcprivacy; do
  cmp "$app/$file" "Shiyin/Resources/$file"
done
artifact="$PWD/build/Shiyin-$(value CFBundleShortVersionString)-$(value CFBundleVersion)-ios.ipa"
(cd "$tmp" && /usr/bin/zip -qrX package.ipa Payload)
mv "$tmp/package.ipa" "$artifact"
shasum -a 256 "$artifact"
