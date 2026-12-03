#!/bin/zsh
# One-time set-up of the demo VM, run inside it by `media/stage/stage.rb prepare`
# (as the admin user, passwordless sudo). Safe to run again.
#
#   guest-setup.sh IN_DIR
# IN_DIR is the folder stage.rb pushed through the shared folder: apps/ (Topkit
# Dev and its .csreq.hex), bin/take, webapps/ (the Safari web apps from
# ~/Applications), demo-apps/, black.png, seed-clipboard.sh, seed-assets/.

set -euo pipefail
SHARE="$1"
HOME_DIR=/Users/admin

# --- apps --------------------------------------------------------------------
sudo rm -rf "/Applications/Topkit Dev.app"
sudo ditto "$SHARE/apps/Topkit Dev.app" "/Applications/Topkit Dev.app"
mkdir -p "$HOME_DIR/bin"
cp "$SHARE/bin/take" "$SHARE/bin/display" "$HOME_DIR/bin/"
mkdir -p "$HOME_DIR/Applications"
for w in "$SHARE"/webapps/*.app; do
  rm -rf "$HOME_DIR/Applications/${w:t}"
  ditto "$w" "$HOME_DIR/Applications/${w:t}"
done

# --- permissions (SIP is off in this VM, so the system TCC database is writable)
DB="/Library/Application Support/com.apple.TCC/TCC.db"
grant() { # service bundle-id csreq-hex
  sudo sqlite3 "$DB" "INSERT OR REPLACE INTO access
    (service, client, client_type, auth_value, auth_reason, auth_version, csreq, indirect_object_identifier, flags)
    VALUES ('$1', '$2', 0, 2, 3, 1, X'$3', 'UNUSED', 0)"
}
TK=$(cat "$SHARE/apps/Topkit Dev.app.csreq.hex")
grant kTCCServiceScreenCapture com.topkit.app.dev "$TK"
grant kTCCServiceAccessibility com.topkit.app.dev "$TK"
grant kTCCServicePostEvent com.topkit.app.dev "$TK"
grant kTCCServiceListenEvent com.topkit.app.dev "$TK"
sudo killall tccd 2>/dev/null || true
# Microphone and speech (asked for on the first recording) live in the user database.
UDB="$HOME_DIR/Library/Application Support/com.apple.TCC/TCC.db"
for svc in kTCCServiceMicrophone kTCCServiceSpeechRecognition; do
  sudo sqlite3 "$UDB" "INSERT OR REPLACE INTO access
    (service, client, client_type, auth_value, auth_reason, auth_version, csreq, indirect_object_identifier, flags)
    VALUES ('$svc', 'com.topkit.app.dev', 0, 2, 3, 1, X'$TK', 'UNUSED', 0)"
done
# The guest agent (which runs `take` and these scripts) ships allowed to record
# the screen and post input, but denied System Events; allow it.
sudo sqlite3 "$HOME_DIR/Library/Application Support/com.apple.TCC/TCC.db" \
  "UPDATE access SET auth_value = 2 WHERE service = 'kTCCServiceAppleEvents' AND client LIKE '%tart-guest-agent%'"
killall tccd 2>/dev/null || true

# No monthly "still allow screen recording?" prompt (capture-approvals.py).
RD="$HOME_DIR/Library/Group Containers/group.com.apple.replayd"
mkdir -p "$RD"
/usr/bin/python3 "$1/capture-approvals.py" "$RD/ScreenCaptureApprovals.plist"

# --- look: dark, black desktop, no Dock, no widgets, UK clock ----------------
# Topkit hides its clipboard menu from every screen capture by default (TEC-356);
# the videos have to show it.
defaults write com.topkit.app.dev hideClipboardFromScreenSharing -bool false
# Picking a clipboard item pastes it into the app in front, as in Tommy's videos.
defaults write com.topkit.app.dev inputCmdV -bool true
# The VM has no microphone, and Topkit crashes starting dictation without one.
defaults write com.topkit.app.dev recordingDictationSubtitles -bool false
defaults write -g AppleInterfaceStyle Dark
# No keyboard-navigation focus rings on clicked controls, and scroll bars only
# while scrolling (the stage has a mouse; Tommy's trackpad Mac shows none).
defaults write -g AppleKeyboardUIMode -int 0
defaults write -g AppleShowScrollBars WhenScrolling
defaults write -g AppleLanguages -array en-GB
defaults write -g AppleLocale en_GB
defaults write -g AppleICUForce24HourTime -bool true
defaults write -g NSQuitAlwaysKeepsWindows -bool false
defaults write com.apple.menuextra.clock ShowDayOfWeek -bool false
defaults write com.apple.menuextra.clock ShowDate -int 1
defaults write com.apple.menuextra.clock ShowSeconds -bool false
defaults write com.apple.menuextra.clock IsAnalog -bool false
defaults write com.apple.dock autohide -bool true
defaults write com.apple.dock autohide-delay -float 1000
defaults write com.apple.dock show-recents -bool false
defaults write com.apple.WindowManager StandardHideWidgets -bool true
defaults write com.apple.WindowManager StageManagerHideWidgets -bool true
defaults write com.apple.WindowManager EnableStandardClickToShowDesktop -bool false
defaults write com.apple.WindowManager EnableTiledWindowMargins -bool false
defaults write com.apple.finder CreateDesktop -bool false # no icons (recordings save to the Desktop)
defaults write com.apple.finder ShowHardDrivesOnDesktop -bool false
defaults write com.apple.finder ShowExternalHardDrivesOnDesktop -bool false
defaults write com.apple.finder ShowRemovableMediaOnDesktop -bool false
defaults write com.apple.finder ShowMountedServersOnDesktop -bool false
defaults write com.apple.Terminal NSQuitAlwaysKeepsWindows -bool false
defaults -currentHost write com.apple.controlcenter Spotlight -int 8 2>/dev/null || true
defaults write com.apple.Spotlight "NSStatusItem Visible Item-0" -bool false 2>/dev/null || true
sudo softwareupdate --schedule off >/dev/null 2>&1 || true
sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false
cp "$SHARE/black.png" "$HOME_DIR/Pictures/black.png"
"$HOME_DIR/bin/take" wallpaper "$HOME_DIR/Pictures/black.png"

# Clock: London, no network time (stage.rb pins the date before each take).
sudo systemsetup -settimezone Europe/London >/dev/null
sudo systemsetup -setusingnetworktime off >/dev/null

# --- demo apps on 127.0.0.1:8935 ----------------------------------------------
rm -rf "$HOME_DIR/demo-apps"
ditto "$SHARE/demo-apps" "$HOME_DIR/demo-apps"
mkdir -p "$HOME_DIR/Library/LaunchAgents"
cat > "$HOME_DIR/Library/LaunchAgents/com.topkit.demo-apps.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.topkit.demo-apps</string>
  <key>ProgramArguments</key><array>
    <string>/usr/bin/python3</string><string>-m</string><string>http.server</string>
    <string>8935</string><string>--bind</string><string>127.0.0.1</string>
    <string>--directory</string><string>$HOME_DIR/demo-apps</string>
  </array>
  <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
</dict></plist>
PL
launchctl bootout gui/$(id -u)/com.topkit.demo-apps 2>/dev/null || true
launchctl bootstrap gui/$(id -u) "$HOME_DIR/Library/LaunchAgents/com.topkit.demo-apps.plist"

# --- clipboard seed -----------------------------------------------------------
rm -rf "$HOME_DIR/seed"
mkdir -p "$HOME_DIR/seed"
ditto "$SHARE/seed-clipboard.sh" "$HOME_DIR/seed/seed-clipboard.sh"
ditto "$SHARE/seed-assets" "$HOME_DIR/seed/seed-assets"

killall Terminal 2>/dev/null || true
echo "staged (reboot to apply appearance and locale)"
