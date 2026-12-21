# shellcheck shell=bash
# The place for a build that drives fastlane itself instead of going through eas build --local, so it
# can keep CocoaPods, derived data and node_modules between builds instead of starting fresh.
#
# An engine only has to define engine_build, which makes $ARTIFACT_PATH from the app in $PWD for
# $PLATFORM and $PROFILE. Fingerprinting, submitting, uploading and updates stay with eas-cli, unless
# an engine redefines eas_submit (to upload with fastlane pilot, say).

engine_build() {
  die "The fastlane engine isn't written yet. Use engine: eas."
}
