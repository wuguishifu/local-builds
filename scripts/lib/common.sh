# shellcheck shell=bash
# Helpers every other script uses.
#
# Everything here has to run on bash 3.2, since that's macOS's /bin/bash and it's what runs these
# when nothing newer is first on the runner's PATH: no associative arrays, no ${var,,}, no mapfile,
# and no "${array[@]}" of an empty array under set -u.

# Where state that outlives a job lives: the build lock, fingerprint records, cached eas-cli
# installs, the compiler cache and the directory builds happen in. Every runner on a machine has to
# agree on it for the lock to work, so when they run as different users, set it in each runner's
# .env file.
LOCAL_BUILD_HOME=${LOCAL_BUILD_HOME:-$HOME/.local-build}

# iOS apps only build on macOS. A Linux runner can still fingerprint and publish updates.
CAN_BUILD=false
if [ "$(uname -s)" = Darwin ]; then
  # shellcheck disable=SC2034 # read by the other scripts
  CAN_BUILD=true
fi

# Workflow commands (::group:: and the rest) are read from stdout, so logs go there. Functions that
# hand back a value set a global instead of printing it, so nothing they log ends up in the value.
log() {
  printf '%s\n' "$*"
}

die() {
  printf '::error::%s\n' "$*"
  exit 1
}

group() {
  printf '::group::%s\n' "$*"
}

endgroup() {
  printf '::endgroup::\n'
}

notice() {
  printf '::notice::%s\n' "$*"
}

warn() {
  printf '::warning::%s\n' "$*"
}

# Values are single lines, so the plain key=value form is enough.
set_output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
  fi
}

# set_output_lines NAME LINE...: an output with a line per argument, such as a cache's paths.
set_output_lines() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    local name=$1 delimiter="LOCAL_BUILD_${RANDOM}${RANDOM}"
    shift
    {
      printf '%s<<%s\n' "$name" "$delimiter"
      printf '%s\n' "$@"
      printf '%s\n' "$delimiter"
    } >>"$GITHUB_OUTPUT"
  fi
}

summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '%s\n' "$*" >>"$GITHUB_STEP_SUMMARY"
  fi
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "$1 isn't installed on this runner. $2"
}
