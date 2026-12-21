# shellcheck shell=bash
# Picks the Xcode a build uses. GitHub's macOS images install several, as
# /Applications/Xcode_<version>.app, and select one by default, which moves as images update. Setting
# DEVELOPER_DIR changes it for this action's commands only, unlike xcode-select, which would change
# it for the whole machine.

select_xcode() {
  if [ -n "$XCODE_VERSION" ]; then
    local candidate app="" installed=""
    for candidate in "$XCODE_VERSION" "/Applications/Xcode_$XCODE_VERSION.app" "/Applications/Xcode-$XCODE_VERSION.app"; do
      if [ -d "$candidate/Contents/Developer" ]; then
        app=$candidate
        break
      fi
    done
    if [ -z "$app" ]; then
      for candidate in /Applications/Xcode*.app; do
        installed="$installed ${candidate#/Applications/}"
      done
      die "There's no Xcode $XCODE_VERSION on this runner. It has:${installed:- none}"
    fi
    DEVELOPER_DIR="$app/Contents/Developer"
    export DEVELOPER_DIR
  fi
  require_command xcodebuild "Install Xcode."
  log "Xcode: $(xcodebuild -version 2>/dev/null | tr '\n' ' ')at ${DEVELOPER_DIR:-$(xcode-select -p)}"
}
