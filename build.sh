#!/bin/zsh
# Compile le jeu et fabrique « Rallye du Col.app ». Xcode n'est pas nécessaire, seulement les outils en ligne de commande.
set -e
cd "${0:a:h}"
APP="Rallye du Col.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 Sources/*.swift -o "$APP/Contents/MacOS/Rallye"
rsync -a --delete Shaders/ "$APP/Contents/Resources/Shaders/"
[[ -f Icon.icns ]] && cp Icon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Rallye du Col</string>
<key>CFBundleExecutable</key><string>Rallye</string>
<key>CFBundleIdentifier</key><string>local.rallye-du-col</string>
<key>CFBundleIconFile</key><string>Icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleDevelopmentRegion</key><string>fr</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.racing-games</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Pour jouer à plusieurs avec les Mac de vos amis.</string>
<key>NSBonjourServices</key><array><string>_rallyecol._udp</string></array>
</dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null
echo "OK : $APP"
