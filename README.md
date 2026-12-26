# local-builds

A composite GitHub Action that releases an Expo app from the GitHub Actions runner it's on, rather
than through EAS Build or EAS Workflows, so a release costs no EAS build credits or workflow minutes.
It can:

- **build**: make a binary with `eas build --local`, then submit it to TestFlight (`eas submit`) or
  upload it for an install link (`eas upload`)
- **update**: publish an OTA update with `eas update`
- **auto**: publish an update when a build with the app's current native fingerprint has already
  shipped, and build otherwise. This replaces the `fingerprint` → `get-build` → `build` | `update`
  jobs of an EAS workflow.

EAS Submit, EAS Update and remote credentials and build numbers still come from EAS. Only the build
runs on the runner.

It's iOS only for now. Builds are meant for **GitHub's hosted macOS runners**, which cost nothing for
a public repository and come with Xcode, CocoaPods and fastlane already installed. Updates run on
Linux too (see [Updates on Linux](#updates-on-linux)). It also runs on a self-hosted Mac (see [Later: a self-hosted Mac](#later-a-self-hosted-mac)).

## Usage

A job that builds runs on macOS, checks the repository out and installs its packages, the same as
before the old `eas workflow:run` step. Then:

```yaml
jobs:
  release:
    runs-on: xcode-27
    timeout-minutes: 90
    steps:
      - uses: actions/checkout@v7
      # ...set up Node and pnpm, and install packages
      - uses: wuguishifu/local-builds@v2
        with:
          expo-token: ${{ secrets.EXPO_TOKEN }}
          working-directory: apps/mobile
          profile: production
          mode: build
          submit: true
```

| Input | Default | |
| --- | --- | --- |
| `expo-token` | (required) | Expo access token |
| `working-directory` | `.` | The app's root, where `eas.json` is |
| `config` | `local-build.json` | Settings file in `working-directory`, if it exists |
| `platform` | `ios` | Only `ios` so far |
| `profile` | `production` | The `eas.json` build profile |
| `mode` | `build` | `build`, `update` or `auto` |
| `submit` | `false` | Submit a new build with `eas submit` |
| `upload` | `false` | Upload a new build with `eas upload` for an install link |
| `channel` | profile's `channel` | Where updates go |
| `update-message` | commit subject | The update's message |
| `xcode-version` | the runner's | Xcode to build with: `27.2` or a path to an Xcode app |
| `engine` | `eas` | What makes the binary (`fastlane` is a stub for later) |
| `eas-cli-version` | `latest` | eas-cli version or dist-tag |
| `cache` | `true` | `false` to build without the compiler and pod caches (see [Caching](#caching)) |

Outputs: `result` (`build`, `update` or `build-needed`), `fingerprint`, `artifact-path`, `app-version`,
`build-number`, `build-url` and `update-group-id`. Each run also writes a job summary.

### Updates on Linux

Only a build needs macOS. On a Linux runner, auto mode publishes the update when it can. When the app
needs a new build, it makes nothing and gives the result `build-needed`, so a macOS job only starts
when there's something to build:

```yaml
jobs:
  update:
    runs-on: ubuntu-latest
    outputs:
      result: ${{ steps.release.outputs.result }}
    steps:
      # ...check out, set up Node and pnpm, and install packages
      - id: release
        uses: wuguishifu/local-builds@v2
        with:
          expo-token: ${{ secrets.EXPO_TOKEN }}
          working-directory: apps/mobile
          mode: auto
          submit: true

  build:
    needs: update
    if: needs.update.outputs.result == 'build-needed'
    runs-on: xcode-27
    timeout-minutes: 90
    steps: # the same steps
```

This needs the app's fingerprint to be the same on both systems. It is unless `fingerprint.config.js`
or a config plugin hashes something that only exists on one of them. `mode: build` fails on Linux, and
`xcode-version` is ignored there.

A matrix job only has one set of outputs for all of its apps, so to release several apps, put the two
jobs in a reusable workflow and call that from the matrix.

### Settings per app

Every input but `expo-token`, `working-directory`, `config` and `update-message` can also go in a
`local-build.json` in the app's root. An input given to the action wins over the file. A monorepo's
matrix can then call the action the same way for every app, and each app keeps its own release
settings next to its code, the way its `.eas/workflows/build.yml` used to:

```json
{ "profile": "production", "mode": "auto", "submit": true }
```

### universe

Each app has a `local-build.json`:

- `projects/memories/mobile/local-build.json`: `{ "profile": "production", "mode": "auto", "submit": true }`
- `projects/sapphire/mobile/local-build.json`: `{ "profile": "production-internal", "mode": "auto", "upload": true }`

`build-mobile-apps.yml` calls a reusable workflow, `release-mobile-app.yml`, for each affected app.
It has the two jobs in [Updates on Linux](#updates-on-linux), then one that sends the notification.
The jobs wait for the release, so a failed release fails the run. `nx-set-shas` then keeps the last
good run as the base, and the next merge releases the app again.

### local-photos-album

In `release-mobile.yml`, the job moves to `runs-on: xcode-27`, and the `Setup EAS` and
`Run EAS workflow` steps become:

```yaml
- uses: wuguishifu/local-builds@v2
  with:
    expo-token: ${{ secrets.EXPO_TOKEN }}
    working-directory: apps/mobile
    submit: true
```

Writing the version into `app.json` without committing it still works: local builds pack the
working tree, uncommitted changes included, the same way `eas workflow:run` uploads it.

## GitHub's macOS runners

- **Which image.** `xcode-27` is macOS 27 with every Xcode 27 release, so it matches what you build
  with locally. `macos-latest` is macOS 26 with Xcode 26. Each image keeps one Xcode as its default,
  and that default moves as the image is updated. Set `xcode-version` to stay on one.
- **Cost.** Standard runners are free for public repositories. A private repository pays for macOS
  minutes at 10× the Linux rate, which would cost more than EAS.
- **Speed.** A standard arm64 runner has 3 cores and 7 GB of memory, and every job starts from an
  empty disk. Expect 20–40 minutes for a build. Updates take a few minutes, since they don't touch
  Xcode. The `-xlarge` labels are faster, but they're paid even for public repositories.
- **Concurrency.** A free account runs up to 5 macOS jobs at once, so a matrix over a few apps builds
  them in parallel.

## How auto decides

`eas build --local` never shows up in EAS's build list, so EAS can't say whether a local build with
this fingerprint exists. The action keeps its own record instead. Once a build has been built, and
submitted or uploaded if asked to, it writes a small file for its fingerprint and saves it to the
repository's Actions cache under `local-build-fingerprint-<EAS project ID>-<platform>-<profile>-<fingerprint>`.
Auto mode restores that record first. It publishes an update when the record exists, *or* when EAS
has a finished cloud build of the profile with the fingerprint, so builds made on EAS before the
switch still count.

GitHub evicts caches that nothing has read for 7 days, and evicts the least recently used ones when a
repository's caches pass 10 GB. Every update reads the record, so an app you keep shipping keeps it.
If a record is evicted, the cost is one build you didn't need. You never get an update for a runtime
nobody has. If that happens too often, the records could move somewhere that doesn't expire, such as
refs in the app's repository, at the cost of the job needing `contents: write`.

## Caching

On top of the fingerprint records, the action keeps three caches between runs. On GitHub's hosted
runners it saves them to the repository's Actions cache and restores them in later jobs. A
self-hosted runner keeps them on its disk instead.

- **eas-cli**, per version, which saves about half a minute of `npm install`.
- **A compiler cache ([ccache](https://ccache.dev)).** React Native's core and Expo's modules come
  precompiled, but libraries like reanimated, screens, worklets and gesture-handler compile several
  hundred C++ and Objective-C++ files in every build, and those only change when the libraries are
  upgraded. The action installs ccache with Homebrew if the runner doesn't have it, and sets
  `USE_CCACHE=1`, which Expo's Podfile passes to React Native's ccache support, so apps need no
  change. It also sets `CCACHE_BINARY`, which React Native's compiler wrapper reads from its
  environment, where Xcode doesn't put it. Builds always run in the same directory,
  `$LOCAL_BUILD_HOME/work/eas-build` (`~/.local-build/work/eas-build` unless set), so that compile
  commands match from one build to the next. Swift files aren't cached; ccache only handles
  C-family compiles. The job summary reports how many compiles came from the cache.
- **CocoaPods' and React Native's download caches** (`~/Library/Caches/CocoaPods` and
  `~/Library/Caches/ReactNative`), saved under the build's `Podfile.lock`. With them, pod install
  doesn't download and unpack React Native's prebuilt pods again.

The compiler cache is keyed by Xcode's build version, since a new compiler makes every entry miss.
A build restores the newest cache for its app and profile, then for its app, then for any app, since
apps mostly compile the same libraries. After a build, the action drops entries the build didn't use
and saves a new cache only if more than 1 in 20 compiles missed, so upgrades don't leave a cache
growing in place and an unchanged app doesn't save a copy every run. The pod caches are saved again
only when `Podfile.lock` changes.

Set `cache: false` to build without the compiler and pod caches. GitHub's cache rules apply here too:
entries nothing has read for 7 days go first, then the least recently used once a repository passes
10 GB. Either way, the cost is a slower build.

## Differences from building on EAS

- **The toolchain is the runner's.** `image`, `node`, `pnpm` and the rest of a profile's environment
  settings are ignored. The build uses the runner's Xcode, CocoaPods and fastlane (EAS drives Xcode
  through `gym`), and the Node and pnpm the job set up.
- **Each build starts from a fresh copy.** EAS packs the repository into a working directory,
  installs packages, prebuilds and builds there, then deletes it. Packages install from the pnpm
  store that the job's own install just filled, so that install is mostly links. What carries over
  is the compiler and pod caches (see [Caching](#caching)). DerivedData doesn't: a fresh copy has
  new file times, so Xcode would rebuild most of it anyway.
- **Package hooks still run.** `eas-build-pre-install` and `eas-build-post-install` work the same way,
  and so do sapphire's Go download and the Nx symlink.
- **EAS environment variables** for the profile's `environment` are pulled as usual. Check on the first
  build that any variable with *secret* visibility the build needs actually arrives: secret
  variables aren't readable everywhere outside EAS's servers.

## Later: a self-hosted Mac

The action runs unchanged on a self-hosted Mac, such as a Mac mini. That's worth it for speed, or for
a private repository. Its caches (pnpm store, CocoaPods, ccache, eas-cli) stay warm, and the
fingerprint records are already on disk. What's different:

- **A runner per repository.** A personal account can only register a runner with a single
  repository. `runner/add-runner.sh <owner>/<repo>` sets one up as a LaunchAgent labelled
  `self-hosted, macOS, ARM64, local-build`, and you run it once per repository. Builds take a lock
  shared by every runner on the machine (`~/.local-build/build.lock`), so only one builds at a time.
  Fingerprinting, submitting and updates don't take the lock.
- **Setup.** Use a standard (non-admin) macOS user with automatic login, keep the Mac awake
  (`sudo pmset -a sleep 0`), and install Xcode plus `brew install cocoapods fastlane jq`.
  `runner/doctor.sh` checks all of this.
- **Security.** Both repositories are public, and a pull request can edit a workflow to run on any
  runner the repository has. Set **Settings → Actions → General → Require approval for all external
  contributors**, give the runner's user nothing worth taking (no SSH keys, `gh` login or keychain),
  and use an Expo robot token. GitHub's hosted runners don't have this problem, since each job gets a
  fresh machine that's thrown away afterwards.

## Versioning

`.github/workflows/release.yml` releases on two tracks. It doesn't run the checks,
which `ci.yml` runs on each pull request, so merge once they've passed:

- **Every merge to main** that changes `action.yml` or `scripts/` releases the next patch version as a
  prerelease (`v2.1.3`). Pin one with `@v2.1.3` to try a change before it's stable. Put
  `skip-release` or `no-deploy` in the merge commit message to skip it.
- **Running the workflow by hand** (Actions → Release → Run workflow, or
  `gh workflow run release.yml -f bump-type=minor`) releases a stable version, bumped by the amount
  chosen from the latest release of either kind. Its notes list the PRs since the last stable
  release, and it moves the major tag (`v2`) to it.

Consumers pin the major tag (`@v2`), which only moves on stable releases. A change that breaks
consumers, like a different engine default, is a `major` bump to `v3`, and each repository moves over
when it's ready.

Other repositories can only use the action if this repository is public, or, if it's private, if
**Settings → Actions → General → Access** allows repositories owned by you.

## Layout

```
action.yml                   setup → plan → decide → ship, with cache restores and saves between
scripts/main.sh              setup: settings, Xcode, eas-cli version; plan: eas-cli, fingerprint;
                             decide: build or update; ship: make it
scripts/lib/                 settings, Xcode, the lock, eas-cli, fingerprint records, caches
scripts/engines/eas.sh       engine_build with eas build --local
scripts/engines/fastlane.sh  stub for a build that keeps caches between runs
runner/                      setting up a self-hosted Mac
test/                        the app and eas/expo stubs CI runs the action against
```
