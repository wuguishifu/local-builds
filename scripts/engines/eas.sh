# shellcheck shell=bash
# Makes the binary with `eas build --local`: the same build EAS runs on its machines, including the
# app's eas-build-* package.json hooks, remote build numbers and remote signing credentials, but run
# here. It packs the repository the way a cloud build uploads it (uncommitted changes included), so
# each build starts from a fresh copy and a fresh install in its own working directory, with Xcode's
# derived data inside it, and nothing carries over between builds.
#
# It ignores the profile's image, node and pnpm settings: it builds with whatever this runner has,
# and drives Xcode through fastlane (gym) and CocoaPods, which have to be installed.

engine_build() {
  require_command xcodebuild "Install Xcode."
  require_command pod "brew install cocoapods"
  require_command fastlane "brew install fastlane"

  EAS_WORKDIR="$JOB_TMP/eas-build"
  mkdir -p "$EAS_WORKDIR"
  EAS_LOCAL_BUILD_WORKINGDIR="$EAS_WORKDIR" \
    eas_cli build --platform "$PLATFORM" --profile "$PROFILE" --local --non-interactive --output "$ARTIFACT_PATH"
  rm -rf "$EAS_WORKDIR"
}
