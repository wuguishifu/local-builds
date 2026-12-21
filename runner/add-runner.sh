#!/usr/bin/env bash
# Registers a GitHub Actions runner on this Mac for one repository and starts it as a launchd
# service. Run it on the build machine, as the user the runner should run as, once per repository:
#
#   runner/add-runner.sh wuguishifu/universe
#
# A personal account can't share one runner between its repositories (only an organization can), so
# each repository gets a runner of its own, in its own directory. They share the machine's build
# lock, its pnpm store and its CocoaPods cache.
#
# Needs gh, signed in with admin access to the repository. Settings, through the environment:
#   RUNNERS_DIR    where the runners live (default ~/actions-runners)
#   RUNNER_NAME    the name GitHub shows (default <this Mac's name>-<repository>)
#   RUNNER_LABELS  extra labels, comma-separated (default local-build)
set -euo pipefail

REPO=${1:-}
if [[ ! "$REPO" =~ ^[^/]+/[^/]+$ ]]; then
  echo "usage: $0 <owner>/<repository>" >&2
  exit 1
fi

RUNNERS_DIR=${RUNNERS_DIR:-$HOME/actions-runners}
RUNNER_NAME=${RUNNER_NAME:-$(scutil --get LocalHostName)-${REPO#*/}}
RUNNER_LABELS=${RUNNER_LABELS:-local-build}
DIR="$RUNNERS_DIR/${REPO%%/*}__${REPO#*/}"

if [ -e "$DIR/.runner" ]; then
  echo "$DIR already has a runner. To replace it: cd $DIR && ./svc.sh uninstall && ./config.sh remove" >&2
  exit 1
fi

# The latest release, checked against the SHA-256 its release notes list.
RELEASE=$(gh api repos/actions/runner/releases/latest)
VERSION=$(jq -r '.tag_name | ltrimstr("v")' <<<"$RELEASE")
SHA=$(jq -r '.body | capture("BEGIN SHA osx-arm64 -->(?<sha>[0-9a-f]{64})<!--").sha' <<<"$RELEASE")
ARCHIVE="actions-runner-osx-arm64-$VERSION.tar.gz"

mkdir -p "$DIR"
cd "$DIR"
echo "Downloading runner $VERSION into $DIR"
curl -fsSL -o "$ARCHIVE" "https://github.com/actions/runner/releases/download/v$VERSION/$ARCHIVE"
echo "$SHA  $ARCHIVE" | shasum -a 256 -c -
tar xzf "$ARCHIVE"
rm "$ARCHIVE"

TOKEN=$(gh api -X POST "repos/$REPO/actions/runners/registration-token" --jq .token)
./config.sh \
  --unattended \
  --url "https://github.com/$REPO" \
  --token "$TOKEN" \
  --name "$RUNNER_NAME" \
  --labels "$RUNNER_LABELS" \
  --work _work \
  --replace

# A LaunchAgent, so it runs in this user's login session: the session has to be logged in (turn on
# automatic login) for it to run after a restart.
./svc.sh install
./svc.sh start

cat <<EOF

$RUNNER_NAME is running for $REPO with labels: self-hosted, macOS, ARM64, $RUNNER_LABELS.

The runner took its PATH from this shell, in $DIR/.path. If you install tools it needs later, run
./env.sh in $DIR, then ./svc.sh stop and ./svc.sh start.
EOF
