#!/usr/bin/env bash
# Checks that this Mac has what the action needs to build an iOS app. Run it on the build machine as
# the runner's user. Exits non-zero when something's missing.
set -uo pipefail

FAILED=0

ok() { printf '  ok    %s\n' "$*"; }
bad() { printf '  MISSING  %s\n' "$*"; FAILED=1; }

check_command() {
  if command -v "$1" >/dev/null 2>&1; then
    ok "$1 ($(command -v "$1"))"
  else
    bad "$1: $2"
  fi
}

echo "Tools"
check_command xcodebuild "install Xcode from the App Store or xcodes"
check_command pod "brew install cocoapods"
check_command fastlane "brew install fastlane"
check_command jq "brew install jq"
check_command git "xcode-select --install"
check_command node "optional: actions/setup-node installs it per job"

echo "Xcode"
if xcodebuild -version >/dev/null 2>&1; then
  ok "$(xcodebuild -version | head -1) at $(xcode-select -p)"
else
  bad "xcodebuild can't run: accept the license with sudo xcodebuild -license accept, or sudo xcode-select -s /Applications/Xcode.app"
fi
if xcodebuild -showsdks 2>/dev/null | grep -q -- '-sdk iphoneos'; then
  ok "iOS SDK"
else
  bad "iOS SDK: xcodebuild -downloadPlatform iOS"
fi

echo "Machine"
FREE_GB=$(df -g "$HOME" | awk 'NR == 2 {print $4}')
if [ "$FREE_GB" -ge 50 ]; then
  ok "${FREE_GB} GB free"
else
  bad "only ${FREE_GB} GB free; a build needs ~10 GB while it runs"
fi
if [ "$(pmset -g | awk '$1 == "sleep" {print $2}')" = 0 ]; then
  ok "never sleeps"
else
  bad "it sleeps, which takes runners offline: sudo pmset -a sleep 0"
fi
if defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser >/dev/null 2>&1; then
  ok "logs in automatically as $(defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser)"
else
  bad "no automatic login, so runners (LaunchAgents) stay down after a restart until someone logs in"
fi

exit "$FAILED"
