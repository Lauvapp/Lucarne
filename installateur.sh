#!/bin/bash
# Fabrique Lucarne.pkg : l'app, et deux cases à cocher (SponsorBlock, yt-dlp et ffmpeg).
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
version=1.4.2

# Sans les infos de débogage, qui contiennent les chemins de ce Mac.
xcodebuild -quiet -project Lucarne.xcodeproj -target Lucarne -configuration Release \
  SYMROOT="$tmp/build" OBJROOT="$tmp/obj" \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=debugging build

# L'extension sort de l'app pour être installée à part, donc l'app est signée de nouveau.
mkdir -p "$tmp/app" "$tmp/ext" "$tmp/pkg"
ditto "$tmp/build/Release/Lucarne.app" "$tmp/app/Lucarne.app"
mv "$tmp/app/Lucarne.app/Contents/Resources/SponsorBlockExtension.zip" "$tmp/ext/"
cp LICENSE-SponsorBlock.txt "$tmp/ext/"
# runtime : une autre app ne peut pas injecter de code dans Lucarne pour lire la session.
codesign --force --options runtime --sign - "$tmp/app/Lucarne.app"
codesign --verify --deep --strict "$tmp/app/Lucarne.app"

# Sans ça, macOS mettrait à jour une autre copie de Lucarne au lieu de celle d'Applications.
pkgbuild --quiet --analyze --root "$tmp/app" "$tmp/app.plist"
plutil -replace 0.BundleIsRelocatable -bool NO "$tmp/app.plist"

pkgbuild --quiet --root "$tmp/app" --component-plist "$tmp/app.plist" --scripts Installateur/app \
  --identifier fr.lucarne.app --version $version --install-location /Applications "$tmp/pkg/app.pkg"
pkgbuild --quiet --root "$tmp/ext" --identifier fr.lucarne.sponsorblock --version $version \
  --install-location "/Library/Application Support/Lucarne" "$tmp/pkg/sponsorblock.pkg"
pkgbuild --quiet --nopayload --scripts Installateur/outils --identifier fr.lucarne.outils --version $version "$tmp/pkg/outils.pkg"
productbuild --quiet --distribution Installateur/distribution.xml --package-path "$tmp/pkg" Lucarne.pkg
echo "Installateur prêt : $PWD/Lucarne.pkg"
