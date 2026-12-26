# shellcheck shell=bash
# Picks the Xcode a build uses. GitHub's macOS images install several, as
# /Applications/Xcode_<version>.app, and select one by default, which moves as images update. Setting
# DEVELOPER_DIR changes it for this action's commands only, unlike xcode-select, which would change
# it for the whole machine.
#
# An update doesn't touch Xcode, so on Linux there's none to pick, whatever xcode-version says.

select_xcode() {
  # shellcheck disable=SC2034 # read by cache.sh
  XCODE_BUILD=""
  if [ "$CAN_BUILD" != true ]; then
    return 0
  fi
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
  # Its build version (27C47, say) names the exact compiler, for the compiler cache.
  # shellcheck disable=SC2034 # read by cache.sh
  XCODE_BUILD=$(xcodebuild -version 2>/dev/null | awk '/^Build version/ { print $3 }')
  log "Xcode: $(xcodebuild -version 2>/dev/null | tr '\n' ' ')at ${DEVELOPER_DIR:-$(xcode-select -p)}"
}
