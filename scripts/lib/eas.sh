# shellcheck shell=bash
# eas-cli, and the steps that go through it whatever engine makes the binary.

# Installed once per version into LOCAL_BUILD_HOME, so a warm runner doesn't download it every run,
# and so every command in a run uses the same version even if a new one is published midway. The
# version is worked out first, so that a hosted runner can restore its install from the cache
# before eas_cli_install looks for it.
eas_cli_resolve() {
  require_command npm "Set up Node before this action (actions/setup-node)."
  require_command jq "It ships with macOS 15 and later, or: brew install jq"

  local version
  version=$(npm view "eas-cli@$EAS_CLI_VERSION" version --json | jq -r 'if type == "array" then last else . end')
  [ -n "$version" ] && [ "$version" != null ] || die "npm has no eas-cli matching $EAS_CLI_VERSION."
  EAS_CLI_RESOLVED=$version
  EAS_CLI_DIR="$LOCAL_BUILD_HOME/tools/eas-cli-$version"
}

# Sets EAS_CLI_INSTALLED when it had to install it.
# shellcheck disable=SC2034 # EAS_CLI_INSTALLED is read by main.sh
eas_cli_install() {
  local tools tmp
  tools=$(dirname "$EAS_CLI_DIR")
  EAS_CLI_INSTALLED=false
  if [ ! -x "$EAS_CLI_DIR/node_modules/.bin/eas" ]; then
    log "Installing eas-cli $EAS_CLI_RESOLVED"
    mkdir -p "$tools"
    # Installed beside it and renamed into place, so a half-finished install is never used.
    tmp=$(mktemp -d "$tools/.eas-cli-$EAS_CLI_RESOLVED.XXXXXX")
    npm install --prefix "$tmp" --no-audit --no-fund --loglevel=error "eas-cli@$EAS_CLI_RESOLVED"
    if [ -e "$EAS_CLI_DIR" ]; then
      # Another job installed it in the meantime.
      rm -rf "$tmp"
    else
      mv "$tmp" "$EAS_CLI_DIR"
      EAS_CLI_INSTALLED=true
    fi
  fi

  # Marks it used, then clears out versions nothing has used for a couple of weeks.
  touch "$EAS_CLI_DIR"
  find "$tools" -mindepth 1 -maxdepth 1 -name 'eas-cli-*' -mtime +14 -exec rm -rf {} + 2>/dev/null || true

  log "Using eas-cli $EAS_CLI_RESOLVED"
}

eas_cli() {
  "$EAS_CLI_DIR/node_modules/.bin/eas" "$@"
}

eas_submit() {
  group "Submit build"
  eas_cli submit --platform "$PLATFORM" --profile "$PROFILE" --path "$ARTIFACT_PATH" --non-interactive
  endgroup
}

# For internal distribution builds, which testers install from the link rather than from TestFlight.
eas_upload() {
  local json
  group "Upload build to EAS"
  json=$(eas_cli upload --platform "$PLATFORM" --build-path "$ARTIFACT_PATH" --fingerprint "$FINGERPRINT" --json --non-interactive)
  BUILD_URL=$(printf '%s' "$json" | jq -r '.url // empty')
  [ -n "$BUILD_URL" ] || die "eas upload didn't give back a link: $json"
  log "Install link: $BUILD_URL"
  endgroup
}

eas_update() {
  local channel environment message json
  channel=${CHANNEL:-$(profile_field channel)}
  [ -n "$channel" ] || die "Updates need a channel, and the $PROFILE profile in eas.json has none. Set channel there or as an input."
  # SDK 55 and later need it, and the build profile's is the one its builds were made with.
  environment=$(profile_field environment)
  message=${UPDATE_MESSAGE:-$(git log -1 --format=%s 2>/dev/null || true)}
  message=${message:-Update from ${GITHUB_SHA:-a local build}}

  local args
  args=(update --channel "$channel" --platform "$PLATFORM" --message "$message" --json --non-interactive)
  if [ -n "$environment" ]; then
    args+=(--environment "$environment")
  fi

  group "Publish update to $channel"
  json=$(eas_cli "${args[@]}")
  UPDATE_GROUP_ID=$(printf '%s' "$json" | jq -r 'map(.group) | first // empty')
  [ -n "$UPDATE_GROUP_ID" ] || die "eas update didn't report an update group: $json"
  log "Published update group $UPDATE_GROUP_ID"
  endgroup
}
