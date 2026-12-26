# shellcheck shell=bash
# Works out the run's settings: an input wins, then the app's config file, then the default.

CONFIG_KEYS="platform profile mode submit upload channel xcode-version engine eas-cli-version cache"

config_check() {
  if [ ! -f "$CONFIG_PATH" ]; then
    return 0
  fi
  jq -e 'type == "object"' "$CONFIG_PATH" >/dev/null 2>&1 ||
    die "$CONFIG_PATH has to be a JSON object."

  local key
  for key in $(jq -r 'keys[]' "$CONFIG_PATH"); do
    case " $CONFIG_KEYS " in
      *" $key "*) ;;
      *) die "$CONFIG_PATH has a setting this doesn't know: $key. It knows: $CONFIG_KEYS." ;;
    esac
  done
}

# `.[$key] // empty` would drop false, so ask for null explicitly.
config_value() {
  if [ ! -f "$CONFIG_PATH" ]; then
    return 0
  fi
  jq -r --arg key "$1" 'if .[$key] == null then empty else .[$key] | tostring end' "$CONFIG_PATH"
}

# setting VAR INPUT KEY DEFAULT
setting() {
  local value=$2
  if [ -z "$value" ]; then
    value=$(config_value "$3")
  fi
  if [ -z "$value" ]; then
    value=$4
  fi
  printf -v "$1" '%s' "$value"
}

one_of() {
  local name=$1 value=$2
  shift 2
  local allowed
  for allowed in "$@"; do
    if [ "$value" = "$allowed" ]; then
      return 0
    fi
  done
  die "$name is \"$value\", but it has to be one of: $*."
}

resolve_settings() {
  CONFIG_PATH=${INPUT_CONFIG:-local-build.json}
  config_check

  setting PLATFORM "${INPUT_PLATFORM:-}" platform ios
  setting PROFILE "${INPUT_PROFILE:-}" profile production
  setting MODE "${INPUT_MODE:-}" mode build
  setting SUBMIT "${INPUT_SUBMIT:-}" submit false
  setting UPLOAD "${INPUT_UPLOAD:-}" upload false
  setting CHANNEL "${INPUT_CHANNEL:-}" channel ''
  setting XCODE_VERSION "${INPUT_XCODE_VERSION:-}" xcode-version ''
  setting ENGINE "${INPUT_ENGINE:-}" engine eas
  setting EAS_CLI_VERSION "${INPUT_EAS_CLI_VERSION:-}" eas-cli-version latest
  setting CACHE "${INPUT_CACHE:-}" cache true
  # shellcheck disable=SC2034 # read by eas.sh
  UPDATE_MESSAGE=${INPUT_UPDATE_MESSAGE:-}

  # Only iOS has been run through this so far. Android would mostly work through the same eas
  # engine, but the runner would need an Android SDK and the artifact handling would need .aab/.apk.
  one_of platform "$PLATFORM" ios
  one_of mode "$MODE" build update auto
  if [ "$MODE" = build ] && [ "$CAN_BUILD" != true ]; then
    die "mode is build, but iOS apps only build on macOS. Use a macOS runner, or auto or update here."
  fi
  one_of submit "$SUBMIT" true false
  one_of upload "$UPLOAD" true false
  one_of engine "$ENGINE" eas fastlane
  one_of cache "$CACHE" true false

  [ -n "${EXPO_TOKEN:-}" ] || die "expo-token is empty. Is the secret set for this repository?"
  [ -f eas.json ] || die "There's no eas.json in $PWD. working-directory should be the app's root."

  log "platform=$PLATFORM profile=$PROFILE mode=$MODE submit=$SUBMIT upload=$UPLOAD engine=$ENGINE eas-cli=$EAS_CLI_VERSION cache=$CACHE"
  if [ -f "$CONFIG_PATH" ]; then
    log "(with settings from $CONFIG_PATH)"
  fi
}

# A field of the build profile, after following its `extends` chain the way EAS does: each profile's
# fields over the one it extends, with objects merged.
profile_field() {
  jq -r --arg profile "$PROFILE" --arg field "$1" '
    def resolve($name; $seen):
      .build[$name] as $build
      | if $build == null then error("eas.json has no build profile named \($name)")
        elif ($seen | index([$name])) then error("eas.json build profiles extend each other in a loop")
        elif $build.extends then resolve($build.extends; $seen + [$name]) * $build
        else $build
        end;
    resolve($profile; []) | .[$field] // empty | tostring
  ' eas.json
}
