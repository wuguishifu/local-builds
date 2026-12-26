#!/usr/bin/env bash
# The action's entry point, run from the app's root in four steps, with cache restores between them
# (see action.yml):
#
#   main.sh setup   works out the settings, the Xcode and the eas-cli version, and writes them to a
#                   state file the other steps read and add to
#   main.sh plan    installs eas-cli unless the cache had it, and fingerprints the app
#   main.sh decide  decides between a build and an update, and gets the build caches ready
#   main.sh ship    makes the build or the update, and reports what it made
#
# On Linux, which can't build, decide's third answer is build-needed, and nothing ships.
set -euo pipefail

SCRIPTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/common.sh
. "$SCRIPTS_DIR/lib/common.sh"
# shellcheck source=scripts/lib/settings.sh
. "$SCRIPTS_DIR/lib/settings.sh"
# shellcheck source=scripts/lib/xcode.sh
. "$SCRIPTS_DIR/lib/xcode.sh"
# shellcheck source=scripts/lib/lock.sh
. "$SCRIPTS_DIR/lib/lock.sh"
# shellcheck source=scripts/lib/eas.sh
. "$SCRIPTS_DIR/lib/eas.sh"
# shellcheck source=scripts/lib/fingerprint.sh
. "$SCRIPTS_DIR/lib/fingerprint.sh"
# shellcheck source=scripts/lib/cache.sh
. "$SCRIPTS_DIR/lib/cache.sh"

# What each step hands to the next. The Expo token isn't among them: it comes to each step from the
# inputs, so it's never written to disk.
STATE_VARS="PLATFORM PROFILE MODE SUBMIT UPLOAD CHANNEL UPDATE_MESSAGE ENGINE CACHE DEVELOPER_DIR
  XCODE_BUILD EAS_CLI_RESOLVED EAS_CLI_DIR FINGERPRINT FINGERPRINT_RECORD PROJECT_ID JOB_TMP RESULT
  MATCHING_BUILD CCACHE_ON"

FINGERPRINT=""
FINGERPRINT_RECORD=""
FINGERPRINT_RECORD_KEY=""
FINGERPRINT_RECORD_CACHE_PATH=""
PROJECT_ID=""
RESULT=""
ARTIFACT_PATH=""
APP_VERSION=""
BUILD_NUMBER=""
BUILD_URL=""
UPDATE_GROUP_ID=""
EAS_WORKDIR=""
MATCHING_BUILD=""

write_state() {
  local var
  : >"$STATE_FILE"
  for var in $STATE_VARS; do
    printf '%s=%q\n' "$var" "${!var:-}" >>"$STATE_FILE"
  done
}

load_state() {
  STATE_FILE=${LOCAL_BUILD_STATE:-}
  [ -f "$STATE_FILE" ] || die "The setup step's state file is missing. Did it fail?"
  # shellcheck disable=SC1090 # written by write_state
  . "$STATE_FILE"
  if [ -n "$DEVELOPER_DIR" ]; then
    export DEVELOPER_DIR
  else
    unset DEVELOPER_DIR
  fi
}

setup() {
  resolve_settings
  select_xcode
  eas_cli_resolve

  # The runner empties its temp directory between jobs, so the build artifact is only kept until
  # then. A directory of its own, so calling this action more than once in a job doesn't mix them.
  local temp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
  mkdir -p "$temp"
  JOB_TMP=$(mktemp -d "$temp/local-build.XXXXXX")
  STATE_FILE="$JOB_TMP/state.sh"
  write_state

  set_output state "$STATE_FILE"
  set_output mode "$MODE"
  eas_cli_cache_outputs
}

plan() {
  load_state
  eas_cli_install
  if [ "$EAS_CLI_INSTALLED" = true ] && [ "$HOSTED" = true ]; then
    set_output eas-cli-installed true
  fi

  # Build mode fingerprints too, so its builds are on record for later auto runs.
  if [ "$MODE" != update ]; then
    fingerprint_generate
    fingerprint_record_path
  fi
  write_state

  set_output fingerprint "$FINGERPRINT"
  set_output record-path "$FINGERPRINT_RECORD_CACHE_PATH"
  set_output record-key "$FINGERPRINT_RECORD_KEY"
}

decide() {
  load_state
  RESULT=build
  if [ "$MODE" = update ]; then
    RESULT=update
  elif [ "$MODE" = auto ]; then
    if fingerprint_find_build; then
      notice "A build with this fingerprint already shipped ($MATCHING_BUILD), so this is an update."
      RESULT=update
    elif [ "$CAN_BUILD" != true ]; then
      notice "No build has this fingerprint yet, and this runner can't make one, so it needs a macOS runner."
      RESULT=build-needed
    else
      notice "No build has this fingerprint yet, so this is a new build."
    fi
  fi
  set_output result "$RESULT"

  if [ "$RESULT" = build ]; then
    build_cache_setup
  fi
  write_state
}

cleanup() {
  lock_release
  if [ -n "$EAS_WORKDIR" ]; then
    rm -rf "$EAS_WORKDIR"
  fi
}

read_ipa_info() {
  local plist="$JOB_TMP/Info.plist" entry
  # Picked from the listing because unzip's * matches across "/", so a pattern would also match the
  # Info.plist of an app bundled inside it (a watch app's, say).
  entry=$(unzip -Z1 "$ARTIFACT_PATH" | grep -E '^Payload/[^/]+\.app/Info\.plist$' | head -1)
  [ -n "$entry" ] || die "$ARTIFACT_PATH has no Payload/<app>.app/Info.plist. Is it an .ipa?"
  unzip -p "$ARTIFACT_PATH" "$entry" >"$plist"
  APP_VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$plist")
  BUILD_NUMBER=$(plutil -extract CFBundleVersion raw -o - "$plist")
}

ship_build() {
  # shellcheck source=scripts/engines/eas.sh
  . "$SCRIPTS_DIR/engines/$ENGINE.sh"

  ARTIFACT_PATH="$JOB_TMP/$PROFILE.ipa"
  group "Build ($ENGINE)"
  lock_acquire
  ccache_begin
  engine_build
  endgroup
  ccache_end
  pod_caches_end
  lock_release

  [ -f "$ARTIFACT_PATH" ] || die "The build finished without making $ARTIFACT_PATH."
  read_ipa_info
  log "Built $APP_VERSION ($BUILD_NUMBER): $ARTIFACT_PATH"
  set_output artifact-path "$ARTIFACT_PATH"
  set_output app-version "$APP_VERSION"
  set_output build-number "$BUILD_NUMBER"

  if [ "$SUBMIT" = true ]; then
    eas_submit
  fi
  if [ "$UPLOAD" = true ]; then
    eas_upload
    set_output build-url "$BUILD_URL"
  fi

  # Last, so the record only exists for a build that went all the way out.
  fingerprint_record
  set_output recorded true

  summary "### Built $APP_VERSION ($BUILD_NUMBER)"
  summary ""
  summary "- Profile: \`$PROFILE\`"
  summary "- Fingerprint: \`$FINGERPRINT\`"
  if [ -n "$CCACHE_SUMMARY" ]; then
    summary "- $CCACHE_SUMMARY"
  fi
  if [ "$SUBMIT" = true ]; then
    summary "- Submitted; it reaches TestFlight once App Store Connect has processed it."
  fi
  if [ -n "$BUILD_URL" ]; then
    summary "- Install: $BUILD_URL"
  fi
}

ship_update() {
  eas_update
  set_output update-group-id "$UPDATE_GROUP_ID"
  summary "### Published an update"
  summary ""
  summary "- Profile: \`$PROFILE\`"
  if [ -n "$FINGERPRINT" ]; then
    summary "- Fingerprint: \`$FINGERPRINT\` ($MATCHING_BUILD)"
  fi
  summary "- Update group: \`$UPDATE_GROUP_ID\`"
}

ship() {
  load_state
  trap cleanup EXIT
  # Cancelling a job interrupts it, and the EXIT trap only runs on the way out of a script that exits.
  trap 'exit 130' INT
  trap 'exit 143' TERM

  case "$RESULT" in
    build) ship_build ;;
    update) ship_update ;;
    *) die "The decide step didn't decide. Did it fail?" ;;
  esac
}

case "${1:-}" in
  setup) setup ;;
  plan) plan ;;
  decide) decide ;;
  ship) ship ;;
  *) die "usage: $0 setup|plan|decide|ship" ;;
esac
