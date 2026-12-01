#!/bin/zsh
# Builds "build/Encore Calendar.app" (Apple Silicon, macOS 14+). Signs with the first "Developer ID Application"
# identity in the keychain (hardened runtime), or ad hoc if there is none.
# DEBUG=1: no optimisation. INSTALL=1: copies the app to /Applications.
set -e
cd "${0:A:h}"
NAME="Encore Calendar"
EXE=EncoreCalendar
APP="build/$NAME.app"
VERSION=${VERSION:-0.1}
mkdir -p build && /bin/rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
OPT=(-O)
[[ -n $DEBUG ]] && OPT=(-Onone -g)
xcrun swiftc $OPT -swift-version 5 -target arm64-apple-macos14.0 -module-name EncoreCalendar \
  Sources/*.swift -o "$APP/Contents/MacOS/$EXE"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>fr</string>
<key>CFBundleExecutable</key><string>$EXE</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>com.emnety.calendrier</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>Encore Calendar affiche et modifie les agendas déjà synchronisés par macOS (Google, iCloud…). Rien ne quitte ce Mac.</string>
<key>NSCalendarsUsageDescription</key><string>Encore Calendar affiche et modifie les agendas déjà synchronisés par macOS (Google, iCloud…). Rien ne quitte ce Mac.</string>
<key>NSHumanReadableCopyright</key><string>Encore Calendar, open source (MIT)</string>
<key>NSSupportsAutomaticTermination</key><false/>
<key>NSUserNotificationAlertStyle</key><string>alert</string>
<key>NSAppleEventsUsageDescription</key><string>Pour créer un lien Google Meet tout seul : Encore Calendar ouvre meet.google.com/new dans ton navigateur, lit l'adresse de la réunion puis ferme l'onglet.</string>
</dict></plist>
PLIST
cat > build/entitlements.plist <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.personal-information.calendars</key><true/>
<key>com.apple.security.automation.apple-events</key><true/>
</dict></plist>
ENT
DEVID=$(security find-identity -v -p codesigning | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"')
codesign --force --sign "${DEVID:--}" --options runtime --timestamp --entitlements build/entitlements.plist "$APP"
echo "OK : $APP ($(du -sh "$APP" | cut -f1)) signé par ${DEVID:-ad hoc}"
if [[ -n $INSTALL ]]; then
  ditto "$APP" /Applications/"$NAME.app"
  echo "Installé : /Applications/$NAME.app"
fi
