#!/usr/bin/env bash
# The action's entry point, run from the app's root in two steps, with the fingerprint record's cache
# restore between them (see action.yml):
#
#   main.sh plan  works out the settings, sets up eas-cli and fingerprints the app, and writes all
#                 of that to a state file for ship
#   main.sh ship  decides between a build and an update, makes it, and reports what it made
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

# What plan hands to ship. The Expo token isn't among them: it comes to each step from the inputs,
# so it's never written to disk.
STATE_VARS="PLATFORM PROFILE MODE SUBMIT UPLOAD CHANNEL UPDATE_MESSAGE ENGINE DEVELOPER_DIR EAS_CLI_DIR
  FINGERPRINT FINGERPRINT_RECORD JOB_TMP"

FINGERPRINT=""
FINGERPRINT_RECORD=""
FINGERPRINT_RECORD_KEY=""
ARTIFACT_PATH=""
APP_VERSION=""
BUILD_NUMBER=""
BUILD_URL=""
UPDATE_GROUP_ID=""
EAS_WORKDIR=""
MATCHING_BUILD=""

plan() {
  resolve_settings
  select_xcode
  eas_cli_setup

  # The runner empties its temp directory between jobs, so the build artifact is only kept until
  # then. A directory of its own, so calling this action more than once in a job doesn't mix them.
  local temp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
  mkdir -p "$temp"
  JOB_TMP=$(mktemp -d "$temp/local-build.XXXXXX")

  # Build mode fingerprints too, so its builds are on record for later auto runs.
  if [ "$MODE" != update ]; then
    fingerprint_generate
    fingerprint_record_path
  fi

  local state="$JOB_TMP/state.sh" var
  : >"$state"
  for var in $STATE_VARS; do
    printf '%s=%q\n' "$var" "${!var:-}" >>"$state"
  done

  set_output state "$state"
  set_output mode "$MODE"
  set_output fingerprint "$FINGERPRINT"
  set_output record-path "$FINGERPRINT_RECORD"
  set_output record-key "$FINGERPRINT_RECORD_KEY"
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
  engine_build
  lock_release
  endgroup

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
  [ -f "${LOCAL_BUILD_STATE:-}" ] || die "The plan step's state file is missing. Did it fail?"
  # shellcheck disable=SC1090 # written by plan
  . "$LOCAL_BUILD_STATE"
  if [ -n "$DEVELOPER_DIR" ]; then
    export DEVELOPER_DIR
  else
    unset DEVELOPER_DIR
  fi

  trap cleanup EXIT
  # Cancelling a job interrupts it, and the EXIT trap only runs on the way out of a script that exits.
  trap 'exit 130' INT
  trap 'exit 143' TERM

  local result=build
  if [ "$MODE" = update ]; then
    result=update
  elif [ "$MODE" = auto ]; then
    if fingerprint_find_build; then
      notice "A build with this fingerprint already shipped ($MATCHING_BUILD), so this is an update."
      result=update
    else
      notice "No build has this fingerprint yet, so this is a new build."
    fi
  fi
  set_output result "$result"

  case "$result" in
    build) ship_build ;;
    update) ship_update ;;
  esac
}

case "${1:-}" in
  plan) plan ;;
  ship) ship ;;
  *) die "usage: $0 plan|ship" ;;
esac
