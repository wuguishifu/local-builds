# shellcheck shell=bash
# Makes the binary with `eas build --local`: the same build EAS runs on its machines, including the
# app's eas-build-* package.json hooks, remote build numbers and remote signing credentials, but run
# here. It packs the repository the way a cloud build uploads it (uncommitted changes included), so
# each build starts from a fresh copy and a fresh install, with Xcode's derived data inside it. What
# carries over between builds is the compiler and pod caches (see lib/cache.sh).
#
# It ignores the profile's image, node and pnpm settings: it builds with whatever this runner has,
# and drives Xcode through fastlane (gym) and CocoaPods, which have to be installed.

engine_build() {
  require_command xcodebuild "Install Xcode."
  require_command pod "brew install cocoapods"
  require_command fastlane "brew install fastlane"

  # Always the same directory, so the paths in compile commands and debug info are the same from
  # one build to the next, which the compiler cache needs to match them. The lock keeps two builds
  # on one machine out of it at once.
  EAS_WORKDIR="$LOCAL_BUILD_HOME/work/eas-build"
  rm -rf "$EAS_WORKDIR"
  mkdir -p "$EAS_WORKDIR"
  # Kept after the build, which would otherwise delete it, to read its Podfile.lock.
  EAS_LOCAL_BUILD_WORKINGDIR="$EAS_WORKDIR" EAS_LOCAL_BUILD_SKIP_CLEANUP=1 \
    eas_cli build --platform "$PLATFORM" --profile "$PROFILE" --local --non-interactive --output "$ARTIFACT_PATH"

  # The repository is copied to build/, so the app is at the same path inside it as here.
  local lock
  lock="$EAS_WORKDIR/build/$(git rev-parse --show-prefix 2>/dev/null || true)ios/Podfile.lock"
  if [ -f "$lock" ]; then
    # shellcheck disable=SC2034 # read by cache.sh
    PODFILE_LOCK_HASH=$(shasum -a 256 "$lock" | cut -c1-16)
  fi
  rm -rf "$EAS_WORKDIR"
}
