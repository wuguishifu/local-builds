# shellcheck shell=bash
# Caches that make a run faster, on top of the fingerprint records:
#
# - eas-cli's install, per version, so a job doesn't spend half a minute in npm.
# - A compiler cache (ccache). React Native's core and Expo's modules come precompiled, but
#   libraries such as reanimated, screens, worklets and gesture-handler compile hundreds of C++ and
#   Objective-C++ files in every build, and they only change when they're upgraded. Expo's Podfile
#   turns on React Native's ccache support when USE_CCACHE=1, so this works for any Expo app without
#   a change to it. Swift isn't covered: ccache only caches C-family compiles.
# - CocoaPods' and React Native's download caches, which save pod install unpacking React Native's
#   prebuilt pods again.
#
# A runner that keeps its disk keeps these in LOCAL_BUILD_HOME and its home directory by itself.
# GitHub's hosted runners start every job with an empty disk, so on those action.yml restores them
# from the repository's Actions cache and saves new ones; the outputs set here are its keys and
# paths, and are left out on any other runner. The cache setting turns off the compiler and pod
# caches (eas-cli's install is always kept).
#
# A saved cache is never overwritten, only replaced by a newer key, and GitHub evicts what nothing
# reads for 7 days, or the least recently used once a repository's caches pass 10 GB. So each save
# keeps only what its build used, and the compiler cache is only saved again when it was missing a
# good part of the build.

HOSTED=false
if [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ]; then
  HOSTED=true
fi

# A cache is only restored on the kind of machine that made it.
CACHE_PLATFORM="${RUNNER_OS:-$(uname -s)}-${RUNNER_ARCH:-$(uname -m)}"
CCACHE_STORE="$LOCAL_BUILD_HOME/ccache"
POD_CACHES_KEY_BASE="local-build-pods-$CACHE_PLATFORM"

CCACHE_ON=false
CCACHE_STARTED=0
CCACHE_SUMMARY=""
PODFILE_LOCK_HASH=""

eas_cli_cache_outputs() {
  if [ "$HOSTED" = true ]; then
    set_output eas-cli-path "$EAS_CLI_DIR"
    set_output eas-cli-key "local-build-eas-cli-$CACHE_PLATFORM-$EAS_CLI_RESOLVED"
  fi
}

ccache_install() {
  if ! command -v ccache >/dev/null 2>&1 && command -v brew >/dev/null 2>&1; then
    group "Install ccache"
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 \
      brew install --quiet ccache || true
    endgroup
  fi
  if command -v ccache >/dev/null 2>&1; then
    CCACHE_ON=true
    log "Compiler cache: $(ccache --version | head -1)"
  else
    warn "ccache isn't installed and Homebrew couldn't install it, so this builds without a compiler cache."
  fi
}

# Run once a build is decided on. Sets the outputs action.yml restores the caches with.
build_cache_setup() {
  if [ "$CACHE" != true ]; then
    log "cache is false, so this builds without the compiler and pod caches."
    return 0
  fi
  ccache_install
  if [ "$HOSTED" != true ]; then
    return 0
  fi

  # Newest first: this app's profile, then the app, then any app, since most of what's compiled is
  # the same libraries. Xcode's build version is in all of them, as a new compiler makes every entry
  # miss.
  if [ "$CCACHE_ON" = true ]; then
    local base="local-build-ccache-$CACHE_PLATFORM-$XCODE_BUILD"
    set_output ccache-path "$CCACHE_STORE"
    set_output ccache-key "$base-$PROJECT_ID-$PLATFORM-$PROFILE-${GITHUB_RUN_ID:-0}-${GITHUB_RUN_ATTEMPT:-1}"
    set_output_lines ccache-restore-keys "$base-$PROJECT_ID-$PLATFORM-$PROFILE-" "$base-$PROJECT_ID-" "$base-"
  fi

  # Saved under the build's Podfile.lock, which isn't known until the build, so the restore key
  # never matches exactly and restore-keys finds the newest.
  set_output_lines pods-path "$HOME/Library/Caches/CocoaPods" "$HOME/Library/Caches/ReactNative"
  set_output pods-key "$POD_CACHES_KEY_BASE-$PROJECT_ID"
  set_output_lines pods-restore-keys "$POD_CACHES_KEY_BASE-$PROJECT_ID-" "$POD_CACHES_KEY_BASE-"
}

ccache_begin() {
  if [ "$CCACHE_ON" != true ]; then
    return 0
  fi
  export USE_CCACHE=1
  # React Native's wrapper runs `$CCACHE_BINARY clang`. Pod install sets CCACHE_BINARY as a build
  # setting, but Xcode doesn't pass build settings to the compiler's environment, so without this
  # the wrapper runs plain clang.
  CCACHE_BINARY=$(command -v ccache)
  export CCACHE_BINARY
  export CCACHE_DIR="$CCACHE_STORE"
  # The compiler only changes with Xcode, and its build version is the same on every runner, unlike
  # clang's mtime, which is what ccache checks by default.
  export CCACHE_COMPILERCHECK="string:$XCODE_BUILD"
  mkdir -p "$CCACHE_DIR"
  ccache --zero-stats >/dev/null
  CCACHE_STARTED=$(date +%s)
}

ccache_end() {
  if [ "$CCACHE_ON" != true ]; then
    return 0
  fi
  local stats hits misses total
  stats=$(ccache --print-stats 2>/dev/null || true)
  hits=$(printf '%s\n' "$stats" | awk -F'\t' '$1 == "direct_cache_hit" || $1 == "preprocessed_cache_hit" { n += $2 } END { print n + 0 }')
  misses=$(printf '%s\n' "$stats" | awk -F'\t' '$1 == "cache_miss" { n += $2 } END { print n + 0 }')
  total=$((hits + misses))
  if [ "$total" -eq 0 ]; then
    warn "No compiles went through the compiler cache. Does the app's Podfile call react_native_post_install with ccache_enabled?"
    return 0
  fi
  CCACHE_SUMMARY="$hits of $total compiles came from the compiler cache"
  log "$CCACHE_SUMMARY."

  if [ "$HOSTED" = true ]; then
    # A hit refreshes an entry's time, so this drops only what the restored cache had that this
    # build didn't use: libraries since upgraded, or another app's.
    ccache --evict-older-than "$(($(date +%s) - CCACHE_STARTED + 60))s" >/dev/null || true
    # A few files miss every time (the one with the app's version in it, for one), so only save
    # when the cache was missing more than that.
    if [ $((misses * 20)) -gt "$total" ]; then
      set_output ccache-save true
    else
      log "The compiler cache had nearly all of this build, so it isn't saved again."
    fi
  fi
  group "Compiler cache stats"
  ccache --show-stats || true
  endgroup
}

pod_caches_end() {
  if [ "$HOSTED" != true ] || [ "$CACHE" != true ] || [ -z "$PODFILE_LOCK_HASH" ]; then
    return 0
  fi
  local key="$POD_CACHES_KEY_BASE-$PROJECT_ID-$PODFILE_LOCK_HASH"
  if [ "$key" = "${LOCAL_BUILD_PODS_RESTORED:-}" ]; then
    log "The pods are the same as the cached ones', so the pod caches aren't saved again."
  else
    set_output pods-save-key "$key"
  fi
}
