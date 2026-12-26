# shellcheck shell=bash
# Whether a build with the app's current native fingerprint has already shipped, which is what auto
# mode decides between an update and a new build on.
#
# EAS workflows ask EAS for a finished build with the fingerprint, but local builds never reach EAS's
# build list, so this keeps its own record of each build it ships: a small JSON file per
# fingerprint, under LOCAL_BUILD_HOME. A hosted runner loses its disk after every job, so action.yml
# saves each new record to GitHub's Actions cache and restores it before the check. It still asks
# EAS too, so builds made on EAS's machines before switching to this count, and the switch doesn't
# cost a rebuild.
#
# A record is only written once a build has fully shipped (built, then submitted or uploaded if
# asked to). If one goes missing, because GitHub evicted it (caches nothing has read for 7 days, or
# the least recently used ones when a repository's caches pass 10 GB), the cost is one build that
# wasn't needed. An update never goes out to a runtime nobody has.

fingerprint_generate() {
  local json
  group "Fingerprint"
  json=$(eas_cli fingerprint:generate --platform "$PLATFORM" --build-profile "$PROFILE" --json --non-interactive)
  FINGERPRINT=$(printf '%s' "$json" | jq -r '.hash // empty')
  [ -n "$FINGERPRINT" ] || die "eas fingerprint:generate didn't give a hash."
  log "$PLATFORM fingerprint: $FINGERPRINT"
  endgroup
}

# Records are kept per EAS project rather than per repository or path, so moving or renaming either
# doesn't lose them. Sets PROJECT_ID, FINGERPRINT_RECORD, and, for the cache, FINGERPRINT_RECORD_KEY
# and FINGERPRINT_RECORD_CACHE_PATH.
#
# The cache gets the path with ~ for the home directory. GitHub only finds a cache under the exact
# path it was saved with, and home is /Users/runner on macOS but /home/runner on Linux, so this is
# what lets a Linux job find the record of a build made on macOS.
fingerprint_record_path() {
  PROJECT_ID=$(npx --no-install expo config --type public --json | jq -r '.extra.eas.projectId // empty')
  [ -n "$PROJECT_ID" ] || die "The app config has no extra.eas.projectId. Run eas init in $PWD."
  FINGERPRINT_RECORD="$LOCAL_BUILD_HOME/fingerprints/$PROJECT_ID/$PLATFORM/$PROFILE/$FINGERPRINT.json"
  # shellcheck disable=SC2034 # read by main.sh
  FINGERPRINT_RECORD_KEY="local-build-fingerprint-$PROJECT_ID-$PLATFORM-$PROFILE-$FINGERPRINT"
  FINGERPRINT_RECORD_CACHE_PATH=$FINGERPRINT_RECORD
  if [ "${FINGERPRINT_RECORD#"$HOME"/}" != "$FINGERPRINT_RECORD" ]; then
    # shellcheck disable=SC2034,SC2088 # read by main.sh; actions/cache expands the ~, not the shell
    FINGERPRINT_RECORD_CACHE_PATH="~/${FINGERPRINT_RECORD#"$HOME"/}"
  fi
}

# Sets MATCHING_BUILD to what was found, and returns whether anything was.
fingerprint_find_build() {
  MATCHING_BUILD=""
  if [ -f "$FINGERPRINT_RECORD" ]; then
    MATCHING_BUILD="built by this action: $(jq -r '"\(.appVersion) (\(.buildNumber)) from \(.commit[0:7]), \(.runUrl)"' "$FINGERPRINT_RECORD")"
    return 0
  fi

  local json
  json=$(eas_cli build:list --platform "$PLATFORM" --build-profile "$PROFILE" --fingerprint-hash "$FINGERPRINT" \
    --status finished --limit 1 --json --non-interactive)
  MATCHING_BUILD=$(printf '%s' "$json" | jq -r 'first | if . == null then empty else "built on EAS: \(.appVersion) (\(.appBuildVersion)), build \(.id)" end')
  [ -n "$MATCHING_BUILD" ]
}

fingerprint_record() {
  mkdir -p "$(dirname "$FINGERPRINT_RECORD")"
  jq -n \
    --arg fingerprint "$FINGERPRINT" \
    --arg profile "$PROFILE" \
    --arg platform "$PLATFORM" \
    --arg appVersion "$APP_VERSION" \
    --arg buildNumber "$BUILD_NUMBER" \
    --arg commit "${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || true)}" \
    --arg repository "${GITHUB_REPOSITORY:-}" \
    --arg runUrl "${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}" \
    --arg buildUrl "${BUILD_URL:-}" \
    --arg submitted "$SUBMIT" \
    --arg recordedAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '$ARGS.named | .submitted = (.submitted == "true")' \
    >"$FINGERPRINT_RECORD"
  log "Recorded fingerprint $FINGERPRINT as shipped."
}
